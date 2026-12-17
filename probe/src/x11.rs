use crate::{all_zero, identity, log, zeros, Backend, Res};
use std::collections::HashMap;
use x11rb::{
    connection::{Connection, RequestConnection},
    protocol::randr::ConnectionExt as _,
    rust_connection::RustConnection,
};

type Ramp = (Vec<u16>, Vec<u16>, Vec<u16>);

pub struct X11 {
    conn: RustConnection,
    root: u32,
    saved: HashMap<u32, Ramp>,
}

impl X11 {
    pub fn new() -> Res<Self> {
        let (conn, screen) = RustConnection::connect(None)?;
        let root = conn.setup().roots[screen].root;
        let v = conn.randr_query_version(1, 5)?.reply()?;
        log(&format!("randr {}.{}", v.major_version, v.minor_version));
        let xwayland = conn.extension_information("XWAYLAND").ok().flatten().is_some();
        log(&format!(
            "vendor={} xwayland={}",
            String::from_utf8_lossy(&conn.setup().vendor),
            xwayland
        ));
        Ok(Self {
            conn,
            root,
            saved: HashMap::new(),
        })
    }

    fn active_crtcs(&self) -> Res<Vec<u32>> {
        let res = self.conn.randr_get_screen_resources_current(self.root)?.reply()?;
        let mut v = Vec::new();
        for crtc in res.crtcs {
            let info = self.conn.randr_get_crtc_info(crtc, res.config_timestamp)?.reply()?;
            if info.mode != 0 {
                v.push(crtc);
            }
        }
        Ok(v)
    }

    fn get(&self, crtc: u32) -> Res<Ramp> {
        let g = self.conn.randr_get_crtc_gamma(crtc)?.reply()?;
        Ok((g.red, g.green, g.blue))
    }

    fn set(&self, crtc: u32, r: &[u16], g: &[u16], b: &[u16]) -> Res<()> {
        self.conn.randr_set_crtc_gamma(crtc, r, g, b)?.check()?;
        Ok(())
    }

    pub fn dump(&self) -> Res<()> {
        for crtc in self.active_crtcs()? {
            let size = self.conn.randr_get_crtc_gamma_size(crtc)?.reply()?.size;
            let (r, _, _) = self.get(crtc)?;
            log(&format!(
                "crtc {} size {} len {} all_zero {} r[last]={:?}",
                crtc,
                size,
                r.len(),
                all_zero(&r),
                r.last()
            ));
        }
        Ok(())
    }

    pub fn repair(&self) -> Res<()> {
        for crtc in self.active_crtcs()? {
            let (r, g, b) = self.get(crtc)?;
            if all_zero(&r) && all_zero(&g) && all_zero(&b) {
                let id = identity(r.len());
                self.set(crtc, &id, &id, &id)?;
                log(&format!("repaired crtc {}", crtc));
            }
        }
        Ok(())
    }
}

impl Backend for X11 {
    fn blackout(&mut self) -> Res<()> {
        for crtc in self.active_crtcs()? {
            let size = self.conn.randr_get_crtc_gamma_size(crtc)?.reply()?.size as usize;
            if size == 0 {
                return Err(format!("crtc {} has no gamma", crtc).into());
            }
            let (r, g, b) = self.get(crtc)?;
            if !all_zero(&r) {
                if !self.saved.contains_key(&crtc) {
                    log(&format!("crtc {} saved (size {}), now blacking", crtc, size));
                } else {
                    log(&format!("crtc {} was rewritten by someone, re-saving", crtc));
                }
                self.saved.insert(crtc, (r, g, b));
                let z = zeros(size);
                self.set(crtc, &z, &z, &z)?;
            }
        }
        Ok(())
    }

    fn restore(&mut self) -> Res<()> {
        let active = self.active_crtcs()?;
        for crtc in active {
            if let Some((r, g, b)) = self.saved.get(&crtc) {
                self.set(crtc, r, g, b)?;
            } else {
                let (r, _, _) = self.get(crtc)?;
                if all_zero(&r) {
                    let id = identity(r.len());
                    self.set(crtc, &id, &id, &id)?;
                }
            }
        }
        Ok(())
    }
}
