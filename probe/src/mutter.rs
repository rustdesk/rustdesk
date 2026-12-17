use crate::{all_zero, identity, log, zeros, Backend, Res};
use dbus::{
    arg::PropMap,
    blocking::{stdintf::org_freedesktop_dbus::Properties, Connection},
    Path,
};
use std::{collections::HashMap, time::Duration};

const DC: &str = "org.gnome.Mutter.DisplayConfig";
const DC_PATH: &str = "/org/gnome/Mutter/DisplayConfig";
const CM: &str = "org.gnome.Mutter.ColorManager";
const CM_PATH: &str = "/org/gnome/Mutter/ColorManager";
const CAL: &str = "org.gnome.Mutter.ColorManager.Calibration";
const T: Duration = Duration::from_secs(3);

type Crtc = (u32, i64, i32, i32, i32, i32, i32, u32, Vec<u32>, PropMap);
type Output = (u32, i64, i32, Vec<u32>, String, Vec<u32>, Vec<u32>, PropMap);
type Mode = (u32, i64, u32, u32, f64, u32);
type Resources = (u32, Vec<Crtc>, Vec<Output>, Vec<Mode>, i32, i32);
type Ramp = (Vec<u16>, Vec<u16>, Vec<u16>);

fn resources(c: &Connection) -> Res<Resources> {
    Ok(c.with_proxy(DC, DC_PATH, T).method_call(DC, "GetResources", ())?)
}

fn get_gamma(c: &Connection, serial: u32, crtc: u32) -> Res<Ramp> {
    Ok(c.with_proxy(DC, DC_PATH, T)
        .method_call(DC, "GetCrtcGamma", (serial, crtc))?)
}

fn set_gamma(c: &Connection, serial: u32, crtc: u32, r: &[u16], g: &[u16], b: &[u16]) -> Res<()> {
    c.with_proxy(DC, DC_PATH, T)
        .method_call::<(), _, _, _>(DC, "SetCrtcGamma", (serial, crtc, r.to_vec(), g.to_vec(), b.to_vec()))?;
    Ok(())
}

pub fn dump() -> Res<()> {
    let c = Connection::new_session()?;
    let (serial, crtcs, outputs, ..) = resources(&c)?;
    for o in &outputs {
        log(&format!("output id {} winsys {} crtc {} name {}", o.0, o.1, o.2, o.4));
    }
    for crtc in &crtcs {
        let (r, _, _) = get_gamma(&c, serial, crtc.0)?;
        log(&format!(
            "crtc id {} winsys {} mode {} gamma len {} all_zero {} last {:?}",
            crtc.0,
            crtc.1,
            crtc.6,
            r.len(),
            all_zero(&r),
            r.last()
        ));
    }
    let has_cm = c
        .with_proxy(CM, CM_PATH, T)
        .method_call::<(String,), _, _, _>("org.freedesktop.DBus.Introspectable", "Introspect", ())
        .map(|(x,)| x.contains("CalibrateMonitor"))
        .unwrap_or(false);
    log(&format!("color manager calibration api: {}", has_cm));
    Ok(())
}

pub fn repair() -> Res<()> {
    let c = Connection::new_session()?;
    let (serial, crtcs, ..) = resources(&c)?;
    for crtc in crtcs.iter().filter(|c| c.6 != -1) {
        let (r, g, b) = get_gamma(&c, serial, crtc.0)?;
        if all_zero(&r) && all_zero(&g) && all_zero(&b) {
            let id = identity(r.len());
            set_gamma(&c, serial, crtc.0, &id, &id, &id)?;
            log(&format!("repaired crtc {}", crtc.1));
        }
    }
    Ok(())
}

pub struct Legacy {
    c: Connection,
    saved: HashMap<i64, Ramp>,
}

impl Legacy {
    pub fn new() -> Res<Self> {
        Ok(Self {
            c: Connection::new_session()?,
            saved: HashMap::new(),
        })
    }
}

impl Backend for Legacy {
    fn blackout(&mut self) -> Res<()> {
        let (serial, crtcs, ..) = resources(&self.c)?;
        for crtc in crtcs.iter().filter(|c| c.6 != -1) {
            let (r, g, b) = get_gamma(&self.c, serial, crtc.0)?;
            if r.is_empty() {
                return Err(format!("crtc {} reports no gamma", crtc.1).into());
            }
            if !all_zero(&r) {
                log(&format!("crtc {} (size {}) non-black, saving and blacking", crtc.1, r.len()));
                let z = zeros(r.len());
                self.saved.insert(crtc.1, (r, g, b));
                set_gamma(&self.c, serial, crtc.0, &z, &z, &z)?;
            }
        }
        Ok(())
    }

    fn restore(&mut self) -> Res<()> {
        let (serial, crtcs, ..) = resources(&self.c)?;
        for crtc in crtcs.iter().filter(|c| c.6 != -1) {
            if let Some((r, g, b)) = self.saved.get(&crtc.1) {
                set_gamma(&self.c, serial, crtc.0, r, g, b)?;
            }
        }
        Ok(())
    }
}

pub struct Cal {
    c: Connection,
    stop_only: bool,
    sessions: HashMap<String, (Path<'static>, usize)>,
}

impl Cal {
    pub fn new(stop_only: bool) -> Res<Self> {
        Ok(Self {
            c: Connection::new_session()?,
            stop_only,
            sessions: HashMap::new(),
        })
    }

    fn set_lut(&self, path: &Path<'static>, lut: &[u16]) -> Res<()> {
        self.c
            .with_proxy(CM, path.clone(), T)
            .method_call::<(), _, _, _>(CAL, "SetCrtcGammaLut", (lut.to_vec(), lut.to_vec(), lut.to_vec()))?;
        Ok(())
    }
}

impl Backend for Cal {
    fn blackout(&mut self) -> Res<()> {
        let (_, _, outputs, ..) = resources(&self.c)?;
        for o in outputs.iter().filter(|o| o.2 != -1) {
            let name = o.4.clone();
            if !self.sessions.contains_key(&name) {
                let (path,): (Path<'static>,) = self
                    .c
                    .with_proxy(CM, CM_PATH, T)
                    .method_call(CM, "CalibrateMonitor", (name.clone(),))?;
                let size: u32 = self.c.with_proxy(CM, path.clone(), T).get(CAL, "GammaLutSize")?;
                log(&format!("calibration session for {} at {} size {}", name, path, size));
                self.sessions.insert(name.clone(), (path, size as usize));
            }
            if let Some((path, size)) = self.sessions.get(&name).cloned() {
                if let Err(e) = self.set_lut(&path, &zeros(size)) {
                    log(&format!("session for {} lost ({}), will recreate", name, e));
                    self.sessions.remove(&name);
                }
            }
        }
        Ok(())
    }

    fn restore(&mut self) -> Res<()> {
        for (name, (path, size)) in self.sessions.drain().collect::<Vec<_>>() {
            if !self.stop_only {
                if let Err(e) = self.set_lut(&path, &identity(size)) {
                    log(&format!("identity for {} failed: {}", name, e));
                }
            }
            let r = self
                .c
                .with_proxy(CM, path.clone(), T)
                .method_call::<(), _, _, _>(CAL, "Stop", ());
            log(&format!("stop {}: {:?}", name, r.err()));
        }
        Ok(())
    }
}
