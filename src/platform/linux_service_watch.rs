use std::time::{Duration, Instant};

pub(super) const EMPTY_SEAT_GRACE: Duration = Duration::from_secs(3);
pub(super) const POST_WAKE_SETTLE: Duration = Duration::from_secs(2);
pub(super) const SLEEP_RECHECK_INTERVAL: Duration = Duration::from_secs(10);

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(super) struct WaylandEnvSnapshot {
    pub display: String,
    pub xauth: String,
    pub wl_display: String,
    pub dbus: String,
}

pub(super) fn wayland_session_needs_probe(
    env: &WaylandEnvSnapshot,
    xwayland_running: bool,
) -> bool {
    if env.wl_display.is_empty() || env.dbus.is_empty() {
        return true;
    }
    xwayland_running && env.display.is_empty()
}

pub(super) fn restore_missing_wayland_env(
    prev: &WaylandEnvSnapshot,
    current: &mut WaylandEnvSnapshot,
) {
    if current.display.is_empty() && !prev.display.is_empty() {
        current.display.clone_from(&prev.display);
    }
    if current.xauth.is_empty() && !prev.xauth.is_empty() {
        current.xauth.clone_from(&prev.xauth);
    }
    if current.wl_display.is_empty() && !prev.wl_display.is_empty() {
        current.wl_display.clone_from(&prev.wl_display);
    }
    if current.dbus.is_empty() && !prev.dbus.is_empty() {
        current.dbus.clone_from(&prev.dbus);
    }
}

pub(super) fn is_hwcodec_check_cmdline(cmdline: &[u8]) -> bool {
    let mut args = cmdline.split(|&b| b == 0).filter(|part| !part.is_empty());
    let Some(_exe) = args.next() else {
        return false;
    };
    args.next() == Some(&b"--check-hwcodec-config"[..]) && args.next().is_none()
}

pub(super) fn is_zombie_proc_stat(stat: &str) -> bool {
    let Some(close_paren) = stat.rfind(')') else {
        return false;
    };
    stat[close_paren + 1..]
        .trim_start()
        .starts_with('Z')
}

#[derive(Debug, Clone, Default)]
pub(super) struct EmptySeatDebounce {
    empty_since: Option<Instant>,
}

impl EmptySeatDebounce {
    pub(super) fn on_active_session(&mut self) {
        self.empty_since = None;
    }

    /// Returns `true` when an existing cached session should be preserved during a
    /// transient empty-seat0 window rather than cleared immediately.
    pub(super) fn keep_cached_session(&mut self, has_cached_session: bool, now: Instant) -> bool {
        if !has_cached_session {
            self.empty_since = None;
            return false;
        }
        let since = *self.empty_since.get_or_insert(now);
        now.saturating_duration_since(since) < EMPTY_SEAT_GRACE
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum SleepTransition {
    Unchanged,
    EnteredSleep,
    WokeUp,
}

#[derive(Debug, Default)]
pub(super) struct SleepState {
    sleeping: bool,
    last_recheck_at: Option<Instant>,
    wake_settle_until: Option<Instant>,
}

impl SleepState {
    pub(super) fn is_sleeping(&self) -> bool {
        self.sleeping
    }

    pub(super) fn on_prepare_for_sleep(
        &mut self,
        going_to_sleep: bool,
        now: Instant,
    ) -> SleepTransition {
        if going_to_sleep {
            if self.sleeping {
                return SleepTransition::Unchanged;
            }
            self.sleeping = true;
            self.last_recheck_at = Some(now);
            self.wake_settle_until = None;
            SleepTransition::EnteredSleep
        } else {
            if !self.sleeping {
                return SleepTransition::Unchanged;
            }
            self.sleeping = false;
            self.last_recheck_at = None;
            self.wake_settle_until = Some(now + POST_WAKE_SETTLE);
            SleepTransition::WokeUp
        }
    }

    pub(super) fn on_bus_error(&mut self) {
        self.sleeping = false;
        self.last_recheck_at = None;
        self.wake_settle_until = None;
    }

    pub(super) fn needs_property_recheck(&mut self, now: Instant) -> bool {
        if !self.sleeping {
            return false;
        }
        let last = *self.last_recheck_at.get_or_insert(now);
        if now.saturating_duration_since(last) >= SLEEP_RECHECK_INTERVAL {
            self.last_recheck_at = Some(now);
            true
        } else {
            false
        }
    }

    pub(super) fn should_pause_service_loop(&mut self, now: Instant) -> bool {
        if self.sleeping {
            return true;
        }
        if let Some(until) = self.wake_settle_until {
            if now < until {
                return true;
            }
            self.wake_settle_until = None;
        }
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wayland_session_env_stops_rescanning_once_ready_and_never_clobbers_fields_with_empty() {
        let empty = WaylandEnvSnapshot::default();
        assert!(wayland_session_needs_probe(&empty, false));

        let pure_wayland = WaylandEnvSnapshot {
            display: String::new(),
            xauth: String::new(),
            wl_display: "wayland-1".to_owned(),
            dbus: "unix:path=/run/user/1000/bus".to_owned(),
        };
        assert!(!wayland_session_needs_probe(&pure_wayland, false));
        // On-demand Xwayland starting later still triggers late DISPLAY discovery once.
        assert!(wayland_session_needs_probe(&pure_wayland, true));

        // Hyprland/wlroots exports DISPLAY without XAUTHORITY: once DISPLAY is found, stop scanning.
        let hyprland_ready = WaylandEnvSnapshot {
            display: ":0".to_owned(),
            ..pure_wayland.clone()
        };
        assert!(!wayland_session_needs_probe(&hyprland_ready, true));

        // A retry where a newer portal helper lacks DISPLAY must not wipe known values to empty.
        let mut transient_partial = WaylandEnvSnapshot {
            display: String::new(),
            xauth: String::new(),
            wl_display: "wayland-1".to_owned(),
            dbus: String::new(),
        };
        restore_missing_wayland_env(&hyprland_ready, &mut transient_partial);
        assert_eq!(transient_partial, hyprland_ready);
    }

    #[test]
    fn empty_seat_grace_absorbs_transient_vt_blip_and_resets_after_recovery() {
        let t0 = Instant::now();
        let mut debounce = EmptySeatDebounce::default();

        assert!(!debounce.keep_cached_session(false, t0));

        // First transient VT blip (< 3s) preserves the session.
        assert!(debounce.keep_cached_session(true, t0));
        assert!(debounce.keep_cached_session(true, t0 + Duration::from_millis(2500)));

        // Session becomes active again, clearing the timer so a later blip gets a fresh grace.
        debounce.on_active_session();
        let t1 = t0 + Duration::from_secs(10);
        assert!(debounce.keep_cached_session(true, t1));
        assert!(debounce.keep_cached_session(true, t1 + Duration::from_secs(2)));

        // Sustained empty seat (>= 3s) expires and allows tearing down the server.
        assert!(!debounce.keep_cached_session(true, t1 + EMPTY_SEAT_GRACE));
    }

    #[test]
    fn sleep_state_freezes_across_sleep_and_wake_settle_and_recovers_on_missed_wake_or_bus_error() {
        let t0 = Instant::now();
        let mut state = SleepState::default();

        assert!(!state.should_pause_service_loop(t0));
        assert_eq!(
            state.on_prepare_for_sleep(true, t0),
            SleepTransition::EnteredSleep
        );
        assert_eq!(
            state.on_prepare_for_sleep(true, t0 + Duration::from_millis(100)),
            SleepTransition::Unchanged
        );
        assert!(state.is_sleeping());
        assert!(state.should_pause_service_loop(t0 + Duration::from_secs(5)));
        assert!(!state.needs_property_recheck(t0 + Duration::from_secs(9)));
        assert!(state.needs_property_recheck(t0 + SLEEP_RECHECK_INTERVAL));

        // Normal wake holds the loop during POST_WAKE_SETTLE, then resumes.
        let wake_at = t0 + Duration::from_secs(12);
        assert_eq!(
            state.on_prepare_for_sleep(false, wake_at),
            SleepTransition::WokeUp
        );
        assert!(!state.is_sleeping());
        assert!(state.should_pause_service_loop(wake_at + Duration::from_millis(1500)));
        assert!(!state.should_pause_service_loop(wake_at + POST_WAKE_SETTLE));

        // Bus disconnect while sleeping must unstick the service loop immediately.
        let t2 = wake_at + Duration::from_secs(5);
        assert_eq!(
            state.on_prepare_for_sleep(true, t2),
            SleepTransition::EnteredSleep
        );
        state.on_bus_error();
        assert!(!state.is_sleeping());
        assert!(!state.should_pause_service_loop(t2));
    }

    #[test]
    fn hwcodec_check_proc_filter_matches_only_live_probe_children() {
        assert!(is_hwcodec_check_cmdline(
            b"/usr/lib/rustdesk/rustdesk\0--check-hwcodec-config\0"
        ));
        assert!(!is_hwcodec_check_cmdline(b"/usr/lib/rustdesk/rustdesk\0--server\0"));
        assert!(!is_hwcodec_check_cmdline(
            b"grep\0--color\0--check-hwcodec-config\0"
        ));
        assert!(is_zombie_proc_stat("944563 (rustdesk (old)) Z 944417 944417 0"));
        assert!(!is_zombie_proc_stat("944563 (rustdesk) R 944417 944417 0"));
    }
}
