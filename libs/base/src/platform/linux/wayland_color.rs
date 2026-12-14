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

fn strip_hdmi_type(name: &str) -> Option<&str> {
    let rest = name.strip_prefix("HDMI-")?;
    let (kind, idx) = rest.split_once('-')?;
    (kind.len() == 1 && kind.as_bytes()[0].is_ascii_alphabetic() && !idx.is_empty()).then_some(idx)
}

fn hdmi_alias_index(name: &str) -> Option<&str> {
    strip_hdmi_type(name).or_else(|| {
        let rest = name.strip_prefix("HDMI-")?;
        (!rest.is_empty() && !rest.contains('-')).then_some(rest)
    })
}

/// Whether two DRM connector names can collide on the same Wayland output name
/// (identical names across cards, or `HDMI-A-1`/`HDMI-B-1` sharing `HDMI-1`).
pub fn connectors_may_collide(a: &str, b: &str) -> bool {
    !a.is_empty()
        && !b.is_empty()
        && (a == b || hdmi_alias_index(a).is_some_and(|idx| hdmi_alias_index(b) == Some(idx)))
}

/// Match rank between a Wayland `wl_output.name` and a DRM connector name:
/// `Some(2)` = exact, `Some(1)` = shortened `HDMI-<n>` <-> `HDMI-<letter>-<n>`.
pub fn connector_match_rank(wl_name: &str, drm_name: &str) -> Option<u8> {
    if wl_name.is_empty() || drm_name.is_empty() {
        return None;
    }
    if wl_name == drm_name {
        return Some(2);
    }
    let alias = wl_name
        .strip_prefix("HDMI-")
        .is_some_and(|idx| strip_hdmi_type(drm_name) == Some(idx))
        || drm_name
            .strip_prefix("HDMI-")
            .is_some_and(|idx| strip_hdmi_type(wl_name) == Some(idx));
    alias.then_some(1)
}

/// Select the unique highest-priority output matching `target`; ties return `None`.
pub fn select_matching_output<'a>(
    target: &str,
    outputs: impl IntoIterator<Item = (usize, &'a str)>,
) -> Option<usize> {
    let mut best_rank = 0u8;
    let mut winner = None;
    let mut tied = false;
    for (idx, name) in outputs {
        let Some(rank) = connector_match_rank(name, target) else {
            continue;
        };
        if rank > best_rank {
            best_rank = rank;
            winner = Some(idx);
            tied = false;
        } else if rank == best_rank {
            tied = true;
        }
    }
    if tied { None } else { winner }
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
    Value(u32),
    Unsupported,
    Error,
}

fn probe_once(target_connector: &str) -> ProbeResult {
    if PROBE_BUSY
        .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
        .is_err()
    {
        return ProbeResult::Error;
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
    let outs: Vec<(WlOutput, String)> = st
        .output_state
        .outputs()
        .map(|o| {
            let name = st.output_state.info(&o).and_then(|i| i.name).unwrap_or_default();
            (o, name)
        })
        .collect();
    let mut nits = 0;
    if let Some(idx) = select_matching_output(
        target_connector,
        outs.iter().enumerate().map(|(i, (_, n))| (i, n.as_str())),
    ) {
        let cmo = cm.get_output(&outs[idx].0, &qh, ());
        let desc = cmo.get_image_description(&qh, ());
        while !st.ready && !st.failed {
            if queue.blocking_dispatch(&mut st).is_err() {
                desc.destroy();
                cmo.destroy();
                cm.destroy();
                return ProbeResult::Error;
            }
        }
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
            nits = st.ref_lum.map(sanitize_sdr_white_nits).unwrap_or(0);
        }
        desc.destroy();
        cmo.destroy();
    }
    cm.destroy();
    if let Err(err) = conn.flush() {
        log::trace!("drm: Wayland probe flush failed: {err}");
    }
    ProbeResult::Value(nits)
}

pub struct WaylandSdrWhiteWatcher {
    stop: Arc<(Mutex<bool>, Condvar)>,
    rx: mpsc::Receiver<u32>,
    last_reported: u32,
}

impl WaylandSdrWhiteWatcher {
    /// Start a non-blocking side-thread watcher for `connector_name`.
    /// Returns `None` as root or when no Wayland display environment is set.
    pub fn connect(connector_name: &str) -> Option<Self> {
        if connector_name.is_empty() || unsafe { libc::geteuid() } == 0 {
            return None;
        }
        if std::env::var_os("WAYLAND_DISPLAY").is_none_or(|v| v.is_empty()) {
            return None;
        }
        let stop = Arc::new((Mutex::new(false), Condvar::new()));
        let (tx, rx) = mpsc::channel::<u32>();
        let worker_stop = stop.clone();
        let target = connector_name.to_string();
        std::thread::Builder::new()
            .name("drm-sdr-white".into())
            .spawn(move || {
                let mut last_sent: Option<u32> = None;
                loop {
                    match probe_once(&target) {
                        ProbeResult::Unsupported => {
                            if last_sent != Some(0) {
                                let _ = tx.send(0);
                            }
                            break;
                        }
                        ProbeResult::Value(nits) if last_sent != Some(nits) => {
                            last_sent = Some(nits);
                            if tx.send(nits).is_err() {
                                break;
                            }
                        }
                        // Keep the last value on transient error (e.g. compositor restart).
                        ProbeResult::Value(_) | ProbeResult::Error => {}
                    }
                    let guard = worker_stop.0.lock().unwrap_or_else(|p| p.into_inner());
                    let (guard, _) = worker_stop
                        .1
                        .wait_timeout_while(guard, POLL_INTERVAL, |stopped| !*stopped)
                        .unwrap_or_else(|p| p.into_inner());
                    if *guard {
                        break;
                    }
                }
            })
            .ok()?;
        Some(Self {
            stop,
            rx,
            last_reported: 0,
        })
    }

    /// Non-blocking check for updated `reference_lum`; returns `Some(nits)` only on change.
    pub fn poll_update(&mut self) -> Option<u32> {
        let mut latest = None;
        while let Ok(nits) = self.rx.try_recv() {
            latest = Some(nits);
        }
        let next = latest?;
        if next != self.last_reported {
            self.last_reported = next;
            Some(next)
        } else {
            None
        }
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
    use super::{
        connector_match_rank, connectors_may_collide, sanitize_sdr_white_nits,
        select_matching_output,
    };

    #[test]
    fn connector_matching_prefers_exact_and_rejects_ambiguous_ties() {
        assert_eq!(connector_match_rank("HDMI-A-1", "HDMI-A-1"), Some(2));
        assert_eq!(connector_match_rank("HDMI-1", "HDMI-A-1"), Some(1));
        assert_eq!(connector_match_rank("HDMI-A-1", "HDMI-1"), Some(1));
        assert_eq!(connector_match_rank("HDMI-A-1", "HDMI-B-1"), None);
        assert_eq!(connector_match_rank("DP-2", "DP-1-2"), None);
        assert_eq!(connector_match_rank("DVI-I-1", "DVI-D-1"), None);
        assert!(connectors_may_collide("HDMI-A-1", "HDMI-B-1"));
        assert!(connectors_may_collide("HDMI-A-1", "HDMI-1"));
        assert!(!connectors_may_collide("HDMI-A-1", "HDMI-A-2"));

        assert_eq!(select_matching_output("HDMI-A-1", [(0, "HDMI-1"), (1, "HDMI-A-1")]), Some(1));
        assert_eq!(select_matching_output("DP-1", [(0, "DP-1"), (1, "DP-1")]), None);
        assert_eq!(select_matching_output("HDMI-1", [(0, "HDMI-A-1"), (1, "HDMI-B-1")]), None);
        assert_eq!(select_matching_output("HDMI-A-1", [(0, "HDMI-1"), (1, "HDMI-1")]), None);
        assert_eq!(select_matching_output("HDMI-A-1", [(0, "DP-1"), (1, "HDMI-1")]), Some(1));
    }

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
