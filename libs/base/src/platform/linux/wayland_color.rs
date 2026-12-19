//! Per-output SDR diffuse white (`reference_lum`) watcher via Wayland
//! `wp_color_manager_v1` for DRM HDR -> SDR tone-mapping.

use sctk::{
    delegate_output, delegate_registry,
    output::{OutputHandler, OutputState},
    reexports::{
        client::{
            globals::registry_queue_init, protocol::wl_output::WlOutput, Connection, Dispatch,
            QueueHandle,
        },
        protocols::wp::color_management::v1::client::{
            wp_color_management_output_v1::{self, WpColorManagementOutputV1},
            wp_color_manager_v1::{self, WpColorManagerV1},
            wp_image_description_info_v1::{self, WpImageDescriptionInfoV1},
            wp_image_description_v1::{self, WpImageDescriptionV1},
        },
    },
    registry::{ProvidesRegistryState, RegistryState},
    registry_handlers,
};
use std::{
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc, Condvar, Mutex,
    },
    time::Duration,
};

const POLL_INTERVAL: Duration = Duration::from_secs(2);
const BUSY_RETRY_INTERVAL: Duration = Duration::from_millis(50);
const MIN_SDR_WHITE_NITS: u32 = 10;
const MAX_SDR_WHITE_NITS: u32 = 10_000;

/// Cap active one-shot Wayland probes to one process-wide so a wedged compositor
/// can leave at most one blocked thread rather than accumulating one per session.
static PROBE_BUSY: AtomicBool = AtomicBool::new(false);

struct ProbeBusyGuard;
impl Drop for ProbeBusyGuard {
    fn drop(&mut self) {
        PROBE_BUSY.store(false, Ordering::Release);
    }
}

/// Normalize `reference_lum` for `drmtap_set_sdr_white()`: `0` stays `0` (203-nit
/// default), while non-zero values clamp to `10..=10_000` (KWin sends `5..=9` nits
/// at low brightness/dimming, which must clamp to 10 rather than resetting to 203).
pub fn sanitize_sdr_white_nits(reference_lum: u32) -> u32 {
    if reference_lum == 0 {
        0
    } else {
        reference_lum.clamp(MIN_SDR_WHITE_NITS, MAX_SDR_WHITE_NITS)
    }
}

struct ProbeState {
    registry_state: RegistryState,
    output_state: OutputState,
    ready: bool,
    failed: bool,
    done: bool,
    ref_lum: Option<u32>,
}

impl OutputHandler for ProbeState {
    fn output_state(&mut self) -> &mut OutputState { &mut self.output_state }
    fn new_output(&mut self, _: &Connection, _: &QueueHandle<Self>, _: WlOutput) {}
    fn update_output(&mut self, _: &Connection, _: &QueueHandle<Self>, _: WlOutput) {}
    fn output_destroyed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: WlOutput) {}
}

impl ProvidesRegistryState for ProbeState {
    fn registry(&mut self) -> &mut RegistryState { &mut self.registry_state }
    registry_handlers![OutputState];
}

delegate_output!(ProbeState);
delegate_registry!(ProbeState);

impl Dispatch<WpColorManagerV1, ()> for ProbeState {
    fn event(_: &mut Self, _: &WpColorManagerV1, _: wp_color_manager_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
}

impl Dispatch<WpColorManagementOutputV1, ()> for ProbeState {
    fn event(_: &mut Self, _: &WpColorManagementOutputV1, _: wp_color_management_output_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
}

impl Dispatch<WpImageDescriptionV1, ()> for ProbeState {
    fn event(s: &mut Self, _: &WpImageDescriptionV1, e: wp_image_description_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        match e {
            wp_image_description_v1::Event::Failed { .. } => s.failed = true,
            _ => s.ready = true,
        }
    }
}

impl Dispatch<WpImageDescriptionInfoV1, ()> for ProbeState {
    fn event(s: &mut Self, _: &WpImageDescriptionInfoV1, e: wp_image_description_info_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        match e {
            wp_image_description_info_v1::Event::Luminances { reference_lum, .. } => s.ref_lum = Some(reference_lum),
            wp_image_description_info_v1::Event::Done => s.done = true,
            wp_image_description_info_v1::Event::IccFile { icc, .. } => drop(icc),
            _ => {}
        }
    }
}

enum ProbeResult {
    Outputs(Vec<(String, Option<u32>)>),
    Unsupported,
    Busy,
    Error,
}

fn probe_once() -> ProbeResult {
    if PROBE_BUSY
        .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
        .is_err()
    {
        return ProbeResult::Busy;
    }
    let _busy = ProbeBusyGuard;
    let Ok(conn) = Connection::connect_to_env() else {
        return ProbeResult::Error;
    };
    let Ok((globals, mut queue)) = registry_queue_init::<ProbeState>(&conn) else {
        return ProbeResult::Error;
    };
    let qh = queue.handle();
    let mut st = ProbeState {
        registry_state: RegistryState::new(&globals),
        output_state: OutputState::new(&globals, &qh),
        ready: false,
        failed: false,
        done: false,
        ref_lum: None,
    };
    if queue.roundtrip(&mut st).is_err() {
        return ProbeResult::Error;
    }
    let Ok(cm) = globals.bind::<WpColorManagerV1, _, _>(&qh, 1..=1, ()) else {
        return ProbeResult::Unsupported;
    };
    let outs: Vec<WlOutput> = st.output_state.outputs().collect();
    let mut res = Vec::with_capacity(outs.len());
    for o in outs {
        let name = st.output_state.info(&o).and_then(|i| i.name).unwrap_or_default();
        let cmo = cm.get_output(&o, &qh, ());
        let desc = cmo.get_image_description(&qh, ());
        st.ready = false;
        st.failed = false;
        st.done = false;
        st.ref_lum = None;
        while !st.ready && !st.failed {
            if queue.blocking_dispatch(&mut st).is_err() {
                desc.destroy();
                cmo.destroy();
                cm.destroy();
                return ProbeResult::Error;
            }
        }
        let mut lum = None;
        if st.ready {
            let _info = desc.get_information(&qh, ());
            while !st.done {
                if queue.blocking_dispatch(&mut st).is_err() {
                    desc.destroy();
                    cmo.destroy();
                    cm.destroy();
                    return ProbeResult::Error;
                }
            }
            lum = st.ref_lum;
        }
        desc.destroy();
        cmo.destroy();
        res.push((name, lum));
    }
    cm.destroy();
    if let Err(err) = conn.flush() {
        log::trace!("drm: Wayland probe flush failed: {err}");
    }
    ProbeResult::Outputs(res)
}

pub struct WaylandSdrWhiteWatcher {
    stop: Arc<(Mutex<bool>, Condvar)>,
    rx: mpsc::Receiver<Vec<(String, Option<u32>)>>,
}

impl WaylandSdrWhiteWatcher {
    /// Start a non-blocking side-thread watcher that polls all Wayland outputs'
    /// `reference_lum`. Returns `None` as root or without `WAYLAND_DISPLAY`.
    pub fn start() -> Option<Self> {
        if unsafe { libc::geteuid() } == 0 {
            return None;
        }
        if std::env::var_os("WAYLAND_DISPLAY").is_none_or(|v| v.is_empty()) {
            return None;
        }
        let stop = Arc::new((Mutex::new(false), Condvar::new()));
        let (tx, rx) = mpsc::channel();
        let worker_stop = stop.clone();
        std::thread::Builder::new()
            .name("drm-sdr-white".into())
            .spawn(move || {
                let mut last_sent: Option<Vec<(String, Option<u32>)>> = None;
                let mut retried_busy = false;
                loop {
                    let wait = match probe_once() {
                        ProbeResult::Unsupported => {
                            if last_sent.as_ref().is_some_and(|v| !v.is_empty()) {
                                let _ = tx.send(Vec::new());
                            }
                            break;
                        }
                        ProbeResult::Outputs(outs) => {
                            retried_busy = false;
                            if last_sent.as_ref() != Some(&outs) {
                                last_sent = Some(outs.clone());
                                if tx.send(outs).is_err() {
                                    break;
                                }
                            }
                            POLL_INTERVAL
                        }
                        ProbeResult::Busy if !retried_busy => {
                            // Two displays starting together race on PROBE_BUSY; retry quickly once.
                            retried_busy = true;
                            BUSY_RETRY_INTERVAL
                        }
                        // Keep the last value on transient error (e.g. compositor restart).
                        ProbeResult::Busy | ProbeResult::Error => POLL_INTERVAL,
                    };
                    let guard = worker_stop.0.lock().unwrap_or_else(|p| p.into_inner());
                    let (guard, _) = worker_stop
                        .1
                        .wait_timeout_while(guard, wait, |stopped| !*stopped)
                        .unwrap_or_else(|p| p.into_inner());
                    if *guard {
                        break;
                    }
                }
            })
            .ok()?;
        Some(Self { stop, rx })
    }

    /// Non-blocking drain returning the newest output luminance list when it changed.
    pub fn poll_outputs(&self) -> Option<Vec<(String, Option<u32>)>> {
        let mut latest = None;
        while let Ok(outs) = self.rx.try_recv() {
            latest = Some(outs);
        }
        latest
    }
}

impl Drop for WaylandSdrWhiteWatcher {
    fn drop(&mut self) {
        *self.stop.0.lock().unwrap_or_else(|p| p.into_inner()) = true;
        self.stop.1.notify_one();
    }
}

#[cfg(test)]
mod tests {
    use super::sanitize_sdr_white_nits;

    #[test]
    fn sanitize_sdr_white_clamps_low_and_high_non_zero_values() {
        assert_eq!(sanitize_sdr_white_nits(0), 0);
        assert_eq!(sanitize_sdr_white_nits(1), 10);
        assert_eq!(sanitize_sdr_white_nits(5), 10);
        assert_eq!(sanitize_sdr_white_nits(9), 10);
        assert_eq!(sanitize_sdr_white_nits(10), 10);
        assert_eq!(sanitize_sdr_white_nits(177), 177);
        assert_eq!(sanitize_sdr_white_nits(10_000), 10_000);
        assert_eq!(sanitize_sdr_white_nits(10_001), 10_000);
    }
}
