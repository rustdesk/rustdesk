use crate::platform::display_scale::{
    token, validate, Display, SnapshotChanged, State, STALE, UNSUPPORTED,
};
use dbus::blocking::Connection;
use hbb_common::{bail, libc, ResultType};
use std::{
    sync::{Mutex, MutexGuard},
    time::Duration,
};

mod gnome;
mod kde;
mod layout;

pub use gnome::x11_connector_matches;

const TIMEOUT: Duration = Duration::from_secs(2);

pub struct Target {
    pub identity: String,
    pub resolution: (u32, u32),
    pub percent: f64,
}

#[derive(Debug, Default)]
pub struct RestoreOutcome {
    pub restored: Vec<State>,
    pub unsupported: Vec<String>,
}

#[derive(Debug)]
struct UnavailableMode(String);

impl std::fmt::Display for UnavailableMode {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Saved display mode is unavailable on {}", self.0)
    }
}

fn unavailable_mode(identity: String) -> hbb_common::anyhow::Error {
    hbb_common::anyhow::Error::msg(UnavailableMode(identity)).context(UNSUPPORTED)
}

pub fn settings_lock() -> MutexGuard<'static, ()> {
    static SETTINGS: Mutex<()> = Mutex::new(());
    SETTINGS.lock().unwrap()
}

pub fn restore(targets: Vec<Target>) -> ResultType<RestoreOutcome> {
    if targets.is_empty() {
        return Ok(RestoreOutcome::default());
    }
    if targets.iter().any(|t| {
        t.identity.is_empty()
            || !valid_resolution(t.resolution)
            || !t.percent.is_finite()
            || !(50.0..=500.0).contains(&t.percent)
    }) {
        bail!(UNSUPPORTED);
    }
    let connection = connection()?;
    if has_owner(&connection, "org.gnome.Mutter.DisplayConfig")? {
        gnome::restore(&connection, targets)
    } else if has_owner(&connection, "org.kde.KWin")? && crate::platform::current_is_wayland() {
        kde::restore(targets)
    } else {
        bail!(UNSUPPORTED)
    }
}

fn restore_connected<S>(
    targets: Vec<Target>,
    snapshot: impl Fn() -> ResultType<S>,
    connected: impl Fn(&S, Vec<Target>) -> ResultType<Vec<Target>>,
    commit: impl Fn(&S, &[Target]) -> ResultType<Vec<State>>,
) -> ResultType<RestoreOutcome> {
    let mut before = snapshot()?;
    let mut targets = connected(&before, targets)?;
    let mut unsupported = Vec::<Target>::new();
    while !targets.is_empty() {
        match commit(&before, &targets) {
            Ok(restored) => {
                return Ok(RestoreOutcome {
                    restored,
                    unsupported: unsupported.into_iter().map(|t| t.identity).collect(),
                });
            }
            Err(error) => {
                // A mode lookup fails while planning, before either backend applies anything.
                if let Some(mode) = error.downcast_ref::<UnavailableMode>() {
                    if targets.len() > 1 {
                        if let Some(index) = targets.iter().position(|t| t.identity == mode.0) {
                            unsupported.push(targets.remove(index));
                            continue;
                        }
                    }
                }
                // Hotplug can also invalidate a batch between the snapshot and commit.
                targets.append(&mut unsupported);
                let count = targets.len();
                before = snapshot()?;
                targets = connected(&before, targets)?;
                if targets.len() == count {
                    return Err(error);
                }
            }
        }
    }
    Ok(RestoreOutcome::default())
}

fn valid_resolution((w, h): (u32, u32)) -> bool {
    w > 0 && h > 0 && w <= i32::MAX as u32 && h <= i32::MAX as u32
}

pub fn set_resolution(display: &Display, resolution: (u32, u32)) -> ResultType<State> {
    if !valid_resolution(resolution) {
        bail!(UNSUPPORTED);
    }
    let connection = connection()?;
    let captured = resolve_capture(display)?;
    let display = captured.as_ref().unwrap_or(display);
    if has_owner(&connection, "org.gnome.Mutter.DisplayConfig")? {
        gnome::set_resolution(&connection, display, resolution)
    } else if has_owner(&connection, "org.kde.KWin")? && crate::platform::current_is_wayland() {
        kde::set_resolution(display, resolution)
    } else {
        bail!(UNSUPPORTED)
    }
}

fn connection() -> ResultType<Connection> {
    // Never address a greeter, root's bus, or another logged-in user's compositor.
    let uid = unsafe { libc::geteuid() };
    let greeter = matches!(
        hbb_common::whoami::username().as_str(),
        "gdm" | "_gdm" | "sddm" | "lightdm"
    );
    if uid == 0
        || greeter
        || crate::platform::linux::get_active_userid_fresh()
            .parse::<u32>()
            .ok()
            != Some(uid)
    {
        bail!(UNSUPPORTED);
    }
    Ok(Connection::new_session()?)
}

fn has_owner(connection: &Connection, name: &str) -> ResultType<bool> {
    let proxy = connection.with_proxy("org.freedesktop.DBus", "/org/freedesktop/DBus", TIMEOUT);
    let (owner,): (bool,) = proxy.method_call("org.freedesktop.DBus", "NameHasOwner", (name,))?;
    Ok(owner)
}

pub fn read(display: &Display) -> ResultType<State> {
    let connection = connection()?;
    let captured = resolve_capture(display)?;
    let display = captured.as_ref().unwrap_or(display);
    if has_owner(&connection, "org.gnome.Mutter.DisplayConfig")? {
        gnome::read(&connection, display)
    } else if has_owner(&connection, "org.kde.KWin")? && crate::platform::current_is_wayland() {
        kde::read(display)
    } else {
        bail!(UNSUPPORTED)
    }
}

pub fn read_confirmed(display: Option<&Display>, identity: &str) -> ResultType<State> {
    let connection = connection()?;
    let captured = display.map(resolve_capture).transpose()?.flatten();
    let display = captured.as_ref().or(display);
    if has_owner(&connection, "org.gnome.Mutter.DisplayConfig")? {
        gnome::read_confirmed(&connection, display, identity)
    } else if has_owner(&connection, "org.kde.KWin")? && crate::platform::current_is_wayland() {
        kde::read_confirmed(display, identity)
    } else {
        bail!(UNSUPPORTED)
    }
}

pub fn apply(display: &Display, percent: f64, expected: &str) -> ResultType<State> {
    let connection = connection()?;
    let captured = resolve_capture(display)?;
    let display = captured.as_ref().unwrap_or(display);
    if has_owner(&connection, "org.gnome.Mutter.DisplayConfig")? {
        gnome::apply(&connection, display, percent, expected)
    } else if has_owner(&connection, "org.kde.KWin")? && crate::platform::current_is_wayland() {
        kde::apply(display, percent, expected)
    } else {
        bail!(UNSUPPORTED)
    }
}

fn resolve_capture(display: &Display) -> ResultType<Option<Display>> {
    if !display.name.is_empty() || !crate::platform::current_is_wayland() {
        return Ok(None);
    }
    // PipeWire keeps its initial stream positions when scaling moves another
    // monitor. Resolve against the same cached layout used to position capture.
    captured_display(display, &scrap::wayland::display::get_displays().displays)
}

fn captured_display(
    display: &Display,
    captured: &[base::platform::linux::WaylandDisplayInfo],
) -> ResultType<Option<Display>> {
    let mut matches = captured.iter().filter(|output| {
        let size = if matches!(output.transform, 90 | 270) {
            (output.height, output.width)
        } else {
            (output.width, output.height)
        };
        display.origin == (output.x, output.y)
            && size.0 > 0
            && size.1 > 0
            && display.size == (size.0 as usize, size.1 as usize)
    });
    let Some(output) = matches.next() else {
        return Ok(None);
    };
    if matches.next().is_some() {
        bail!(UNSUPPORTED);
    }
    Ok((!output.name.is_empty()).then(|| Display {
        name: output.name.clone(),
        origin: display.origin,
        size: display.size,
    }))
}

fn percent(scale: f64) -> Option<f64> {
    (scale.is_finite() && (0.5..=5.0).contains(&scale)).then(|| scale * 100.0)
}

fn same_connector(a: &str, b: &str) -> bool {
    fn normalize(name: &str) -> String {
        let parts: Vec<_> = name.split('-').collect();
        if parts.len() == 3
            && parts[1].len() == 1
            && parts[1].bytes().all(|c| c.is_ascii_alphabetic())
        {
            format!("{}-{}", parts[0], parts[2])
        } else {
            name.into()
        }
    }
    // DRM may report HDMI-A-1 where Mutter reports HDMI-1. Keep MST port numbers.
    !a.is_empty() && normalize(a) == normalize(b)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn captured_connector_requires_unique_oriented_geometry() {
        let display = Display {
            name: String::new(),
            origin: (1920, 0),
            size: (2160, 3840),
        };
        let mut captured = base::platform::linux::WaylandDisplayInfo {
            name: "DP-1".into(),
            x: 1920,
            y: 0,
            width: 3840,
            height: 2160,
            logical_size: Some((1080, 1920)),
            refresh_rate: 60,
            transform: 90,
        };
        assert_eq!(
            captured_display(&display, &[captured.clone()])
                .unwrap()
                .unwrap()
                .name,
            "DP-1"
        );
        assert!(captured_display(&display, &[captured.clone(), captured.clone()]).is_err());
        captured.transform = 0;
        assert!(captured_display(&display, &[captured.clone()])
            .unwrap()
            .is_none());
        captured.transform = 270;
        captured.name.clear();
        assert!(captured_display(&display, &[captured]).unwrap().is_none());
    }

    #[test]
    fn connector_matching_preserves_mst_ports() {
        assert!(same_connector("HDMI-A-1", "HDMI-1"));
        assert!(same_connector("DP-1-2", "DP-1-2"));
        assert!(!same_connector("DP-1-2", "DP-2"));
        assert!(!same_connector("", ""));
    }
}
