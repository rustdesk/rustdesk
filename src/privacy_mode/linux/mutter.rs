//! GNOME Wayland: a black LUT on every monitor through Mutter. GNOME 49 and later have colour
//! calibration sessions, which Mutter keeps applied and ends when this process goes away. Older
//! versions only have `SetCrtcGamma`, which Night Light and profile changes overwrite, so each
//! tick puts it back. Screen casts are taken before the LUT.

use super::{identity, is_black, zeros, Blackout};
use dbus::{
    arg::PropMap,
    blocking::{stdintf::org_freedesktop_dbus::Properties, Connection},
    Path,
};
use hbb_common::{bail, log, ResultType};
use std::{collections::HashMap, time::Duration};

pub(super) const BUS_NAME: &str = "org.gnome.Mutter.DisplayConfig";
const DISPLAY_CONFIG_PATH: &str = "/org/gnome/Mutter/DisplayConfig";
const COLOR_MANAGER: &str = "org.gnome.Mutter.ColorManager";
const COLOR_MANAGER_PATH: &str = "/org/gnome/Mutter/ColorManager";
const CALIBRATION: &str = "org.gnome.Mutter.ColorManager.Calibration";
const TIMEOUT: Duration = Duration::from_secs(2);

type Crtc = (u32, i64, i32, i32, i32, i32, i32, u32, Vec<u32>, PropMap);
type Output = (u32, i64, i32, Vec<u32>, String, Vec<u32>, Vec<u32>, PropMap);
type Mode = (u32, i64, u32, u32, f64, u32);
type Resources = (u32, Vec<Crtc>, Vec<Output>, Vec<Mode>, i32, i32);
type Ramp = (Vec<u16>, Vec<u16>, Vec<u16>);

pub(super) fn start() -> ResultType<Box<dyn Blackout>> {
    let bus = Connection::new_session()?;
    let (xml,): (String,) = bus
        .with_proxy(COLOR_MANAGER, COLOR_MANAGER_PATH, TIMEOUT)
        .method_call("org.freedesktop.DBus.Introspectable", "Introspect", ())
        .unwrap_or_else(|err| {
            hbb_common::throttled_log!(
                super::LOG_INTERVAL,
                info,
                "Privacy mode: no Mutter color manager ({}), using SetCrtcGamma",
                err
            );
            Default::default()
        });
    Ok(if xml.contains("CalibrateMonitor") {
        let mut calibration = Calibration {
            bus,
            sessions: HashMap::new(),
        };
        calibration.tick()?;
        Box::new(calibration)
    } else {
        let mut legacy = Legacy {
            bus,
            saved: HashMap::new(),
        };
        legacy.tick()?;
        Box::new(legacy)
    })
}

/// Resets LUTs this privacy mode left black: the older API is never undone by Mutter, and
/// GNOME 50 does not undo a calibration session on a monitor without a colour profile.
pub(super) fn repair() -> ResultType<()> {
    let bus = Connection::new_session()?;
    let (serial, crtcs, ..) = resources(&bus)?;
    for crtc in crtcs.iter().filter(|crtc| crtc.6 != -1) {
        let repaired = || -> ResultType<bool> {
            let (red, green, blue) = get_gamma(&bus, serial, crtc.0)?;
            if !(is_black(&red) && is_black(&green) && is_black(&blue)) {
                return Ok(false);
            }
            let id = identity(red.len());
            set_gamma(&bus, serial, crtc.0, (&id, &id, &id))?;
            Ok(true)
        };
        match repaired() {
            Ok(true) => log::info!("Privacy mode: restored the gamma of CRTC {}", crtc.1),
            Ok(false) => {}
            Err(err) => log::warn!("Privacy mode: failed to repair CRTC {}: {}", crtc.1, err),
        }
    }
    Ok(())
}

fn resources(bus: &Connection) -> ResultType<Resources> {
    Ok(bus
        .with_proxy(BUS_NAME, DISPLAY_CONFIG_PATH, TIMEOUT)
        .method_call(BUS_NAME, "GetResources", ())?)
}

fn get_gamma(bus: &Connection, serial: u32, crtc: u32) -> ResultType<Ramp> {
    Ok(bus
        .with_proxy(BUS_NAME, DISPLAY_CONFIG_PATH, TIMEOUT)
        .method_call(BUS_NAME, "GetCrtcGamma", (serial, crtc))?)
}

fn set_gamma(
    bus: &Connection,
    serial: u32,
    crtc: u32,
    (red, green, blue): (&[u16], &[u16], &[u16]),
) -> ResultType<()> {
    bus.with_proxy(BUS_NAME, DISPLAY_CONFIG_PATH, TIMEOUT)
        .method_call::<(), _, _, _>(BUS_NAME, "SetCrtcGamma", (serial, crtc, red, green, blue))?;
    Ok(())
}

struct Calibration {
    bus: Connection,
    /// Connector name to session object and LUT size.
    sessions: HashMap<String, (Path<'static>, u32)>,
}

impl Calibration {
    fn set_lut(&self, path: &Path<'static>, lut: &[u16]) -> ResultType<()> {
        self.bus
            .with_proxy(COLOR_MANAGER, path, TIMEOUT)
            .method_call::<(), _, _, _>(CALIBRATION, "SetCrtcGammaLut", (lut, lut, lut))?;
        Ok(())
    }
}

impl Blackout for Calibration {
    /// Mutter ends a session silently when it disposes the monitor (hotplug, mode change), so
    /// every tick checks each session and starts one for any monitor without.
    fn tick(&mut self) -> ResultType<()> {
        let (_, _, outputs, ..) = resources(&self.bus)?;
        for output in outputs.iter().filter(|output| output.2 != -1) {
            let connector = &output.4;
            if let Some((path, _)) = self.sessions.get(connector) {
                let alive: Result<u32, dbus::Error> = self
                    .bus
                    .with_proxy(COLOR_MANAGER, path, TIMEOUT)
                    .get(CALIBRATION, "GammaLutSize");
                match alive {
                    Ok(_) => continue,
                    // Gone with its monitor. Any other error keeps the session, so that the
                    // restore still resets and stops it.
                    Err(err)
                        if matches!(
                            err.name(),
                            Some(
                                "org.freedesktop.DBus.Error.UnknownObject"
                                    | "org.freedesktop.DBus.Error.UnknownMethod"
                                    | "org.freedesktop.DBus.Error.UnknownInterface"
                            )
                        ) => {}
                    Err(err) => return Err(err.into()),
                }
                self.sessions.remove(connector);
            }
            let (path,): (Path<'static>,) = self
                .bus
                .with_proxy(COLOR_MANAGER, COLOR_MANAGER_PATH, TIMEOUT)
                .method_call(COLOR_MANAGER, "CalibrateMonitor", (connector.as_str(),))?;
            let size: u32 = self
                .bus
                .with_proxy(COLOR_MANAGER, &path, TIMEOUT)
                .get(CALIBRATION, "GammaLutSize")?;
            // Inserted first so that the session is stopped even if the LUT write fails.
            self.sessions
                .insert(connector.clone(), (path.clone(), size));
            if size == 0 {
                bail!("{} has no gamma", connector);
            }
            self.set_lut(&path, &zeros(size as usize))?;
        }
        Ok(())
    }
}

impl Drop for Calibration {
    /// `Stop` alone leaves the black LUT on a monitor without a colour profile (GNOME 50), and
    /// writing identity first is harmless where Mutter does restore the profile.
    fn drop(&mut self) {
        for (connector, (path, size)) in &self.sessions {
            if *size > 0 {
                if let Err(err) = self.set_lut(path, &identity(*size as usize)) {
                    hbb_common::throttled_log!(
                        super::LOG_INTERVAL,
                        warn,
                        "Privacy mode: failed to reset {}: {}",
                        connector,
                        err
                    );
                }
            }
            let stopped = self
                .bus
                .with_proxy(COLOR_MANAGER, path, TIMEOUT)
                .method_call::<(), _, _, _>(CALIBRATION, "Stop", ());
            if let Err(err) = stopped {
                hbb_common::throttled_log!(
                    super::LOG_INTERVAL,
                    warn,
                    "Privacy mode: failed to end calibration of {}: {}",
                    connector,
                    err
                );
            }
        }
    }
}

struct Legacy {
    bus: Connection,
    /// The last ramp seen before blacking, by CRTC winsys id.
    saved: HashMap<i64, Ramp>,
}

impl Blackout for Legacy {
    fn tick(&mut self) -> ResultType<()> {
        let (serial, crtcs, ..) = resources(&self.bus)?;
        for crtc in crtcs.iter().filter(|crtc| crtc.6 != -1) {
            let (red, green, blue) = get_gamma(&self.bus, serial, crtc.0)?;
            if red.is_empty() {
                bail!("CRTC {} has no gamma", crtc.1);
            }
            if is_black(&red) && is_black(&green) && is_black(&blue) {
                continue;
            }
            let black = zeros(red.len());
            self.saved.insert(crtc.1, (red, green, blue));
            set_gamma(&self.bus, serial, crtc.0, (&black, &black, &black))?;
        }
        Ok(())
    }
}

impl Drop for Legacy {
    fn drop(&mut self) {
        let (serial, crtcs, ..) = match resources(&self.bus) {
            Ok(resources) => resources,
            Err(err) => {
                hbb_common::throttled_log!(
                    super::LOG_INTERVAL,
                    error,
                    "Privacy mode: failed to restore the gamma: {}",
                    err
                );
                return;
            }
        };
        for crtc in crtcs.iter().filter(|crtc| crtc.6 != -1) {
            if let Some((red, green, blue)) = self.saved.get(&crtc.1) {
                if let Err(err) = set_gamma(&self.bus, serial, crtc.0, (red, green, blue)) {
                    hbb_common::throttled_log!(
                        super::LOG_INTERVAL,
                        error,
                        "Privacy mode: failed to restore CRTC {}: {}",
                        crtc.1,
                        err
                    );
                }
            }
        }
    }
}
