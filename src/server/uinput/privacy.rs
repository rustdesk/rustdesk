//! Local input blocking for Linux privacy mode. `--server` asks the root service on the control
//! channel; the service grabs every local keyboard and pointer until that connection closes.

use super::{session::Connection, IPC_CONN_TIMEOUT, IPC_POSTFIX_CONTROL};
use crate::ipc::{self, Data};
use evdev::{Device, EventType, InputEvent, Key};
use hbb_common::{bail, log, throttled_log, tokio, ResultType};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    time::Duration,
};

const GRAB_TIMEOUT_MS: u64 = 3_000;
const RESCAN_INTERVAL: Duration = Duration::from_secs(1);
/// A toggle at a time: the peer sets the pace.
const LOG_INTERVAL: Duration = Duration::from_secs(60);
/// Handled by logind.
const SYSTEM_KEYS: &[Key] = &[
    Key::KEY_POWER,
    Key::KEY_SLEEP,
    Key::KEY_WAKEUP,
    Key::KEY_SUSPEND,
];
/// The devices RustDesk creates to inject remote input.
const OWN_DEVICES: &[&str] = &[
    "RustDesk UInput Keyboard",
    "mouce-library-fake-mouse",
    "RustDesk DRM display wake",
];

/// Returns the connection that keeps local input blocked; dropping it releases the devices.
pub(crate) async fn block_local_input(
) -> ResultType<ipc::ConnectionTmpl<parity_tokio_ipc::ConnectionClient>> {
    let mut conn = ipc::connect(IPC_CONN_TIMEOUT, IPC_POSTFIX_CONTROL).await?;
    conn.send(&Data::Control(ipc::DataControl::BlockLocalInput))
        .await?;
    match conn.next_timeout(GRAB_TIMEOUT_MS).await? {
        Some(Data::Empty) => Ok(conn),
        _ => bail!("The RustDesk service could not block local input"),
    }
}

/// Exists while local input is blocked. A stopped service ends without removing it, which tells
/// the unit's `ExecStopPost` that a blackout may be left.
pub(crate) fn marker_path() -> String {
    hbb_common::config::Config::ipc_path("_uinput_privacy")
}

/// Serves one `BlockLocalInput` request: blocks until the peer closes the connection or sends
/// anything else, or the desktop session changes (the caller's future is then dropped).
pub(super) async fn hold(stream: &mut Connection) {
    let mut grab = Grab::default();
    if let Err(err) = grab.scan() {
        throttled_log!(
            LOG_INTERVAL,
            error,
            "Privacy mode: failed to block local input: {}",
            err
        );
        return;
    }
    if let Err(err) = std::fs::File::create(marker_path()) {
        throttled_log!(
            LOG_INTERVAL,
            error,
            "Privacy mode: failed to create the stop marker: {}",
            err
        );
        return;
    }
    if let Err(err) = stream.send(&Data::Empty).await {
        throttled_log!(
            LOG_INTERVAL,
            error,
            "Privacy mode: failed to confirm blocked input: {}",
            err
        );
        return;
    }
    throttled_log!(
        LOG_INTERVAL,
        info,
        "Privacy mode: blocked {} local input devices",
        grab.devices.len()
    );
    let mut rescan = tokio::time::interval(RESCAN_INTERVAL);
    loop {
        tokio::select! {
            _ = stream.next() => break,
            _ = rescan.tick() => {
                if let Err(err) = grab.scan() {
                    throttled_log!(LOG_INTERVAL, error, "Privacy mode: stopped blocking local input: {}", err);
                    break;
                }
            }
        }
    }
    throttled_log!(LOG_INTERVAL, info, "Privacy mode: released local input");
}

#[derive(Default)]
struct Grab {
    devices: HashMap<PathBuf, Device>,
}

impl Grab {
    /// Grabs every local keyboard and pointer not yet held. A device another program holds
    /// (`EBUSY`, e.g. a key remapper) is accepted only next to a grabbed foreign virtual device,
    /// which is where such a program sends its events.
    fn scan(&mut self) -> ResultType<()> {
        // A grabbed device that was unplugged fails here; its node name may come back as another.
        self.devices
            .retain(|_, device| device.get_key_state().is_ok());
        let mut busy = None;
        let mut foreign_virtual = false;
        // Not `evdev::enumerate`, which skips a device it fails to open.
        for entry in std::fs::read_dir("/dev/input")? {
            let path = entry?.path();
            if !path
                .file_name()
                .map_or(false, |name| name.to_string_lossy().starts_with("event"))
            {
                continue;
            }
            let mut device = match Device::open(&path) {
                Ok(device) => device,
                Err(err)
                    if matches!(
                        err.raw_os_error(),
                        Some(hbb_common::libc::ENOENT | hbb_common::libc::ENODEV)
                    ) =>
                {
                    continue
                }
                Err(err) => bail!("{:?}: {}", path, err),
            };
            if self.devices.contains_key(&path) {
                foreign_virtual |= is_virtual(&path);
                continue;
            }
            if !is_local_input(&device) || is_own(&path, &device) {
                continue;
            }
            release_pressed(&mut device);
            match device.grab() {
                Ok(()) => {
                    log::trace!("Privacy mode: grabbed {:?} {:?}", path, device.name());
                    foreign_virtual |= is_virtual(&path);
                    self.devices.insert(path, device);
                }
                Err(err) if err.raw_os_error() == Some(hbb_common::libc::EBUSY) => {
                    busy = Some(path);
                }
                Err(err) if err.raw_os_error() == Some(hbb_common::libc::ENODEV) => {}
                Err(err) => bail!("{:?}: {}", path, err),
            }
        }
        if let Some(path) = busy {
            if !foreign_virtual {
                bail!("{:?} is held by another program", path);
            }
        }
        Ok(())
    }
}

impl Drop for Grab {
    fn drop(&mut self) {
        for device in self.devices.values_mut() {
            device.ungrab().ok();
        }
        std::fs::remove_file(marker_path()).ok();
    }
}

/// Anything with a key, button or axis: keyboards and pointers, but also keypads, media keys and
/// laptop hotkeys, which can type or change the display. A device with only power, sleep or wake
/// keys stays with logind; a power key on a device with other keys is grabbed with it.
fn is_local_input(device: &Device) -> bool {
    device.supported_keys().map_or(false, |keys| {
        keys.iter().any(|key| !SYSTEM_KEYS.contains(&key))
    }) || device
        .supported_relative_axes()
        .map_or(false, |axes| axes.iter().next().is_some())
        || device
            .supported_absolute_axes()
            .map_or(false, |axes| axes.iter().next().is_some())
}

fn is_own(path: &Path, device: &Device) -> bool {
    is_virtual(path)
        && device
            .name()
            .map_or(false, |name| OWN_DEVICES.contains(&name))
}

fn is_virtual(path: &Path) -> bool {
    let Some(node) = path.file_name() else {
        return false;
    };
    std::fs::canonicalize(Path::new("/sys/class/input").join(node).join("device"))
        .map_or(false, |sys| sys.starts_with("/sys/devices/virtual"))
}

/// A key or button held at grab time would stay pressed for the desktop: release it first.
fn release_pressed(device: &mut Device) {
    let Ok(pressed) = device.get_key_state() else {
        return;
    };
    let mut events: Vec<InputEvent> = pressed
        .iter()
        .map(|key| InputEvent::new(EventType::KEY, key.code(), 0))
        .collect();
    if events.is_empty() {
        return;
    }
    events.push(InputEvent::new(EventType::SYNCHRONIZATION, 0, 0));
    if let Err(err) = device.send_events(&events) {
        hbb_common::throttled_log!(
            LOG_INTERVAL,
            warn,
            "Privacy mode: failed to release pressed keys: {}",
            err
        );
    }
}
