//! Xorg: a black gamma ramp on every active CRTC of every screen. Capture reads the framebuffer,
//! before the ramp.

use super::{identity, is_black, zeros, Blackout};
use hbb_common::{bail, log, ResultType};
use std::{collections::HashMap, os::fd::AsFd};
use x11rb_randr::{
    connection::{Connection, RequestConnection},
    protocol::randr::{self, ConnectionExt as _},
    rust_connection::RustConnection,
};

type Ramp = (Vec<u16>, Vec<u16>, Vec<u16>);

pub(super) struct X11 {
    conn: RustConnection,
    roots: Vec<u32>,
    saved: HashMap<randr::Crtc, Ramp>,
}

/// XWayland only pretends to support gamma, so it is never driven.
pub(super) fn is_supported() -> bool {
    match connect() {
        Ok(_) => true,
        Err(err) => {
            log::info!("Privacy mode: X11 gamma unavailable: {}", err);
            false
        }
    }
}

/// Resets ramps this privacy mode left black when `--server` died with it on.
pub(super) fn repair() -> ResultType<()> {
    let (conn, roots) = connect()?;
    for crtc in active_crtcs(&conn, &roots)? {
        let repaired = || -> ResultType<bool> {
            let ramp = conn.randr_get_crtc_gamma(crtc)?.reply()?;
            if !(is_black(&ramp.red) && is_black(&ramp.green) && is_black(&ramp.blue)) {
                return Ok(false);
            }
            let id = identity(ramp.red.len());
            conn.randr_set_crtc_gamma(crtc, &id, &id, &id)?.check()?;
            Ok(true)
        };
        match repaired() {
            Ok(true) => log::info!("Privacy mode: restored the gamma ramp of CRTC {}", crtc),
            Ok(false) => {}
            Err(err) => log::warn!("Privacy mode: failed to repair CRTC {}: {}", crtc, err),
        }
    }
    Ok(())
}

/// Every screen of the display: capture can show any of them.
fn connect() -> ResultType<(RustConnection, Vec<u32>)> {
    let (conn, _) = x11rb_randr::connect(None)?;
    if conn.extension_information("XWAYLAND")?.is_some() {
        bail!("XWayland has no gamma");
    }
    // 1.3 for GetScreenResourcesCurrent.
    let version = conn.randr_query_version(1, 3)?.reply()?;
    if (version.major_version, version.minor_version) < (1, 3) {
        bail!(
            "RandR {}.{} is older than 1.3",
            version.major_version,
            version.minor_version
        );
    }
    let roots = conn
        .setup()
        .roots
        .iter()
        .map(|screen| screen.root)
        .collect();
    Ok((conn, roots))
}

fn active_crtcs(conn: &RustConnection, roots: &[u32]) -> ResultType<Vec<randr::Crtc>> {
    let mut active = Vec::new();
    for root in roots {
        let resources = conn.randr_get_screen_resources_current(*root)?.reply()?;
        for crtc in resources.crtcs {
            let info = conn
                .randr_get_crtc_info(crtc, resources.config_timestamp)?
                .reply()?;
            if info.mode != 0 {
                active.push(crtc);
            }
        }
    }
    Ok(active)
}

impl X11 {
    pub(super) fn start() -> ResultType<Self> {
        let (conn, roots) = connect()?;
        let mut x11 = Self {
            conn,
            roots,
            saved: HashMap::new(),
        };
        x11.tick()?;
        Ok(x11)
    }
}

impl Blackout for X11 {
    /// Also blacks out CRTCs turned on since the last tick and ramps other programs rewrote.
    fn tick(&mut self) -> ResultType<()> {
        let mut kms_checked = false;
        for crtc in active_crtcs(&self.conn, &self.roots)? {
            let size = self.conn.randr_get_crtc_gamma_size(crtc)?.reply()?.size as usize;
            if size == 0 {
                bail!("CRTC {} has no gamma", crtc);
            }
            let ramp = self.conn.randr_get_crtc_gamma(crtc)?.reply()?;
            if is_black(&ramp.red) && is_black(&ramp.green) && is_black(&ramp.blue) {
                continue;
            }
            // Only when a ramp has to be written: opening a card that has no DRM master (during
            // a VT switch) would make this process its master for a moment.
            if !kms_checked {
                if let Some(card) = kms_crtc_without_gamma() {
                    bail!("an output on {} has no gamma", card);
                }
                kms_checked = true;
            }
            self.saved.insert(crtc, (ramp.red, ramp.green, ramp.blue));
            let black = zeros(size);
            self.conn
                .randr_set_crtc_gamma(crtc, &black, &black, &black)?
                .check()?;
        }
        Ok(())
    }
}

impl Drop for X11 {
    fn drop(&mut self) {
        for (crtc, (red, green, blue)) in &self.saved {
            let restored = self
                .conn
                .randr_set_crtc_gamma(*crtc, red, green, blue)
                .map_err(|err| err.to_string())
                .and_then(|cookie| cookie.check().map_err(|err| err.to_string()));
            if let Err(err) = restored {
                hbb_common::throttled_log!(
                    super::LOG_INTERVAL,
                    error,
                    "Privacy mode: failed to restore CRTC {}: {}",
                    crtc,
                    err
                );
            }
        }
    }
}

/// The modesetting driver accepts a RandR ramp even when the kernel driver has no gamma
/// (virtual GPUs, DisplayLink), so ask the kernel. A card this user cannot open is skipped.
fn kms_crtc_without_gamma() -> Option<String> {
    use drm::control::Device as _;
    struct Card(std::fs::File);
    impl AsFd for Card {
        fn as_fd(&self) -> std::os::fd::BorrowedFd<'_> {
            self.0.as_fd()
        }
    }
    impl drm::Device for Card {}
    impl drm::control::Device for Card {}

    let entries = std::fs::read_dir("/sys/class/drm").ok()?;
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if !name.starts_with("card") || name.contains('-') {
            continue;
        }
        let Ok(file) = std::fs::File::open(format!("/dev/dri/{}", name)) else {
            continue;
        };
        let card = Card(file);
        let Ok(resources) = card.resource_handles() else {
            continue;
        };
        for crtc in resources.crtcs() {
            if let Ok(info) = card.get_crtc(*crtc) {
                if info.mode().is_some() && info.gamma_length() == 0 {
                    return Some(name);
                }
            }
        }
    }
    None
}
