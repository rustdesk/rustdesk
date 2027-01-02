// Runtime loader for libdrmtap.so (the DRM/KMS capture engine), dlopen'd so the binary carries no hard libdrm/libEGL/libGLESv2 dependency.

use hbb_common::{libloading::Library, log};
use std::os::raw::{c_char, c_int, c_void};
use std::sync::OnceLock;

// C ABI structs: must match libdrmtap include/drmtap.h.

#[repr(C)]
pub struct drmtap_ctx {
    _private: [u8; 0],
}

#[repr(C)]
pub struct drmtap_config {
    pub device_path: *const c_char, // NULL = auto-detect /dev/dri/card*
    pub crtc_id: u32,               // 0 = auto-select first active CRTC
    pub helper_path: *const c_char, // only consulted if the direct DRM export is denied (no CAP_SYS_ADMIN)
    pub debug: c_int,
}

impl Default for drmtap_config {
    fn default() -> Self {
        Self {
            device_path: std::ptr::null(),
            crtc_id: 0,
            helper_path: std::ptr::null(),
            debug: 0,
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct drmtap_display {
    pub crtc_id: u32,
    pub connector_id: u32,
    pub name: [c_char; 32],
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
    pub refresh_hz: u32,
    pub active: c_int,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct drmtap_device {
    pub path: [c_char; 64],
    pub render_node: [c_char; 64],
    pub driver: [c_char; 32],
    pub display_count: u32,
}

#[repr(C)]
pub struct drmtap_frame_info {
    pub data: *mut c_void,
    pub dma_buf_fd: c_int,
    pub width: u32,
    pub height: u32,
    pub stride: u32,
    pub format: u32,
    pub modifier: u64,
    pub fb_id: u32,
    pub _priv: *mut c_void,
}

// Descriptor of an externally-supplied scanout DMA-BUF: the privileged exporter fills it via
// `drmtap_grab_desc`; the converter overwrites `dma_buf_fd` with the fd it got via SCM_RIGHTS.
// Mirrors `drmtap_dmabuf_desc` EXACTLY (field order + widths); a mismatch mis-reads CCS/HDR scanouts.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct drmtap_dmabuf_desc {
    pub dma_buf_fd: c_int, // scanout DMA-BUF; -1 for an already-imported fb_id
    pub width: u32,
    pub height: u32,
    pub format: u32,           // DRM fourcc of the scanout
    pub modifier: u64,         // DRM format modifier (tiling/compression)
    pub fb_id: u32,            // import-once cache key; 0 disables caching
    pub num_planes: u32,       // used entries in offsets/pitches (1..4); 0 => 1
    pub offsets: [u32; 4],     // per-plane byte offsets (CCS main+aux+clear-color)
    pub pitches: [u32; 4],     // per-plane strides; pitches[0] = main stride
    pub hdr_eotf: u32,         // DRMTAP_EOTF_* (SDR=0, PQ=2, HLG=3)
    pub hdr_max_nits: u32,     // mastering/content peak luminance cd/m2; 0=unknown
}

impl Default for drmtap_dmabuf_desc {
    fn default() -> Self {
        Self {
            dma_buf_fd: -1,
            width: 0,
            height: 0,
            format: 0,
            modifier: 0,
            fb_id: 0,
            num_planes: 0,
            offsets: [0; 4],
            pitches: [0; 4],
            hdr_eotf: 0,
            hdr_max_nits: 0,
        }
    }
}

#[repr(C)]
pub struct drmtap_cursor_info {
    pub x: i32,
    pub y: i32,
    pub hot_x: i32,
    pub hot_y: i32,
    pub width: u32,
    pub height: u32,
    pub pixels: *mut u32,
    pub visible: c_int,
    pub _priv: *mut c_void,
}

/// `drmtap_packet` (libdrmtap 0.6.0): every lit plane of the CRTC as opaque bytes plus their
/// dma-buf fds, filled by `drmtap_grab_packet` and handed as is to `drmtap_convert_packet`.
#[repr(C)]
pub struct drmtap_packet {
    pub bytes: [u8; 1024],
    pub len: u32,
    pub nfds: u32,
    pub fds: [c_int; 16],
}

// Resolved symbol typedefs.

type FnVersion = unsafe extern "C" fn() -> c_int;
type FnOpen = unsafe extern "C" fn(*const drmtap_config) -> *mut drmtap_ctx;
type FnClose = unsafe extern "C" fn(*mut drmtap_ctx);
type FnListDisplays = unsafe extern "C" fn(*mut drmtap_ctx, *mut drmtap_display, c_int) -> c_int;
type FnListDevices = unsafe extern "C" fn(*mut drmtap_device, c_int) -> c_int;
type FnGrabMapped = unsafe extern "C" fn(*mut drmtap_ctx, *mut drmtap_frame_info) -> c_int;
type FnFrameRelease = unsafe extern "C" fn(*mut drmtap_ctx, *mut drmtap_frame_info);
type FnGetCursor = unsafe extern "C" fn(*mut drmtap_ctx, *mut drmtap_cursor_info) -> c_int;
type FnCursorRelease = unsafe extern "C" fn(*mut drmtap_ctx, *mut drmtap_cursor_info);
/// `drmtap_cursor_hotspot_valid`, added in libdrmtap 0.5.6. Answers, for the sample in hand,
/// whether `hot_x`/`hot_y` were read from the driver's HOTSPOT_X/Y plane properties: 0 with
/// `*valid` set, `-EINVAL` on a null argument, and `-ENOTSUP` when nothing recorded an answer,
/// which is what a cursor read through an older privileged helper produces.
type FnCursorHotspotValid =
    unsafe extern "C" fn(*const drmtap_cursor_info, *mut c_int) -> c_int;
// Split-capture entry points (libdrmtap >= 0.4.10), required: `grab_desc` runs on the privileged
// export side, `open_render`/`convert_dmabuf` on the unprivileged converter side.
type FnGrabDesc =
    unsafe extern "C" fn(*mut drmtap_ctx, *mut drmtap_dmabuf_desc, *mut drmtap_frame_info) -> c_int;
type FnOpenRender = unsafe extern "C" fn(*const c_char) -> *mut drmtap_ctx;
// libdrmtap >= 0.4.15; returns a ctx-owned string, or NULL if it has none.
type FnRenderNode = unsafe extern "C" fn(*mut drmtap_ctx) -> *const c_char;
/// `drmtap_plane_rotation`, added in libdrmtap 0.5.8: the DRM `rotation` bitmask the primary
/// plane scans out with, read now (0x1 = 0, 0x2 = 90, 0x4 = 180, 0x8 = 270, plus 0x10/0x20 for
/// a reflection). 0 with `*rotation` set; `-ENOTSUP` when the plane has no such property, which
/// means the compositor can only have rotated in software; `-ENOENT` with no plane bound;
/// `-EINVAL` on a null argument.
type FnPlaneRotation = unsafe extern "C" fn(*mut drmtap_ctx, *mut u32) -> c_int;
/// `drmtap_crtc_refresh`, added in libdrmtap 0.5.9: the refresh of the captured CRTC in hertz as
/// the reduced fraction `*num / *den` of its current mode. 0 on success; `-ENODATA` for a CRTC
/// with no mode; `-ENOENT` with none to pick; `-EINVAL` on a null argument.
type FnCrtcRefresh = unsafe extern "C" fn(*mut drmtap_ctx, *mut u64, *mut u64) -> c_int;
/// `drmtap_set_sdr_white`, added in libdrmtap 0.6.2 (ABI level 3): override the SDR diffuse white
/// reference in nits (`0` = default 203, or `10..=10000`) used by HDR -> SDR tone-mapping on this
/// context. Persists across frames; ignored on SDR scanouts.
type FnSetSdrWhite = unsafe extern "C" fn(*mut drmtap_ctx, u32) -> c_int;
type FnConvertDmabuf =
    unsafe extern "C" fn(*mut drmtap_ctx, *const drmtap_dmabuf_desc, *mut drmtap_frame_info) -> c_int;
type FnGrabPacket = unsafe extern "C" fn(*mut drmtap_ctx, *mut drmtap_packet) -> c_int;
type FnPacketRelease = unsafe extern "C" fn(*mut drmtap_packet);
type FnConvertPacket = unsafe extern "C" fn(
    *mut drmtap_ctx,
    *const u8,
    usize,
    *const c_int,
    usize,
    *mut drmtap_frame_info,
) -> c_int;
type FnAbi = unsafe extern "C" fn(*mut u32, *mut u32);

/// The dlopen'd libdrmtap; the `Library` is kept alive for the process lifetime, so the raw fn pointers stay valid.
pub struct DrmtapLib {
    _lib: Library,
    pub open: FnOpen,
    pub close: FnClose,
    pub list_displays: FnListDisplays,
    pub list_devices: Option<FnListDevices>,
    pub grab_mapped: FnGrabMapped,
    pub frame_release: FnFrameRelease,
    pub get_cursor: FnGetCursor,
    pub cursor_release: FnCursorRelease,
    /// Optional: it only exists from libdrmtap 0.5.6. Absent means the library cannot say where a
    /// hotspot came from, NOT that it was a guess; `drm_reader` keeps the old heuristic for that
    /// case and nothing else changes.
    pub cursor_hotspot_valid: Option<FnCursorHotspotValid>,
    pub grab_desc: FnGrabDesc,
    pub open_render: FnOpenRender,
    pub convert_dmabuf: FnConvertDmabuf,
    pub render_node: Option<FnRenderNode>,
    /// Optional: it only exists from libdrmtap 0.5.8. Absent means the library cannot say whether
    /// the plane rotated the scanout, and the consumer keeps the pre-0.5.8 rule for that case.
    pub plane_rotation: Option<FnPlaneRotation>,
    /// Optional: it only exists from libdrmtap 0.5.9. Absent means the producer takes the
    /// whole-hertz refresh of the enumeration as its pacing floor.
    pub crtc_refresh: Option<FnCrtcRefresh>,
    /// Optional: grab, release and convert of libdrmtap 0.6.0, all three or none. Absent means
    /// frames travel as one `drmtap_dmabuf_desc`, as before.
    pub packet: Option<(FnGrabPacket, FnPacketRelease, FnConvertPacket)>,
    /// Optional: it only exists from libdrmtap 0.6.2 (ABI level 3). Absent means HDR -> SDR
    /// tone-mapping keeps its 203-nit default.
    pub set_sdr_white: Option<FnSetSdrWhite>,
    pub version: (c_int, c_int, c_int),
}

/// A library whose capture entry points are the given fakes and whose others do nothing, for the
/// tests of the reader.
#[cfg(test)]
impl DrmtapLib {
    pub(crate) fn fake(
        grab_mapped: FnGrabMapped,
        frame_release: FnFrameRelease,
        grab_desc: FnGrabDesc,
        plane_rotation: FnPlaneRotation,
    ) -> Self {
        unsafe extern "C" fn open(_: *const drmtap_config) -> *mut drmtap_ctx {
            std::ptr::null_mut()
        }
        unsafe extern "C" fn close(_: *mut drmtap_ctx) {}
        unsafe extern "C" fn list_displays(_: *mut drmtap_ctx, _: *mut drmtap_display, _: c_int) -> c_int {
            0
        }
        unsafe extern "C" fn get_cursor(_: *mut drmtap_ctx, _: *mut drmtap_cursor_info) -> c_int {
            -1
        }
        unsafe extern "C" fn cursor_release(_: *mut drmtap_ctx, _: *mut drmtap_cursor_info) {}
        unsafe extern "C" fn open_render(_: *const c_char) -> *mut drmtap_ctx {
            std::ptr::null_mut()
        }
        unsafe extern "C" fn convert_dmabuf(
            _: *mut drmtap_ctx,
            _: *const drmtap_dmabuf_desc,
            _: *mut drmtap_frame_info,
        ) -> c_int {
            -1
        }
        DrmtapLib {
            _lib: hbb_common::libloading::os::unix::Library::this().into(),
            open,
            close,
            list_displays,
            list_devices: None,
            grab_mapped,
            frame_release,
            get_cursor,
            cursor_release,
            cursor_hotspot_valid: None,
            grab_desc,
            open_render,
            convert_dmabuf,
            render_node: None,
            plane_rotation: Some(plane_rotation),
            crtc_refresh: None,
            packet: None,
            set_sdr_white: None,
            version: (0, 5, 8),
        }
    }
}

// SAFETY: the resolved fn pointers are plain C entry points with no interior mutability;
// libdrmtap contexts are used single-threaded by the caller. The Library handle is never moved out.
unsafe impl Send for DrmtapLib {}
unsafe impl Sync for DrmtapLib {}

const DRMTAP_ABI_MAJOR: c_int = 0;

// Lowest (minor, patch) accepted. 0.5.0 is the floor because it fixes the padded-framebuffer read
// (a scanout whose pitch exceeds width*bpp was decoded at the wrong stride); the whole split API
// has been present since 0.4.10.
const DRMTAP_MIN_MINOR_PATCH: (c_int, c_int) = (5, 0);

// The newest MINOR series this build's mirrored structs were verified against: libdrmtap's header
// freezes only `drmtap_device`, `drmtap_dmabuf_desc` and `drmtap_packet`, so an unverified minor
// could be read at wrong offsets. 0.6 changed none of the structs 0.5 mirrors.
const DRMTAP_ABI_MINOR: c_int = 6;
// `DRMTAP_ABI_LEVEL` of the header this build mirrors (0.6.0). Level 2 adds the packet API; a
// library without `drmtap_abi` (0.5.x) is level 1.
const DRMTAP_ABI_LEVEL: u32 = 2;

/// Whether a library reporting `major.minor.patch` may be loaded (major exact, minor not newer than the verified one, at or above the floor).
fn abi_accepted(major: c_int, minor: c_int, patch: c_int) -> bool {
    major == DRMTAP_ABI_MAJOR
        && minor <= DRMTAP_ABI_MINOR
        && (minor, patch) >= DRMTAP_MIN_MINOR_PATCH
}

impl DrmtapLib {
    fn load() -> Option<Self> {
        // Absolute path FIRST: the deb bundles the .so privately under /usr/lib/rustdesk and does NOT register that dir with ld.so.
        const INSTALLED: &str = "/usr/lib/rustdesk/libdrmtap.so.0";
        // Bare sonames exist so an unpackaged development build can load a locally built .so from
        // the normal ld.so search path. They are NOT offered when running as root: this is the one
        // place where which file happens to be on the load path decides what gets mapped into the
        // CAP_SYS_ADMIN process, and the packaged service always finds the absolute path first
        // anyway. A root process that reaches the fallback has no bundled library, which is the
        // PipeWire-fallback case, not a reason to search.
        const DEV_ONLY: [&str; 2] = ["libdrmtap.so.0", "libdrmtap.so"];
        let is_root = unsafe { hbb_common::libc::geteuid() } == 0;
        let candidates: Vec<&str> = if is_root {
            vec![INSTALLED]
        } else {
            std::iter::once(INSTALLED).chain(DEV_ONLY).collect()
        };
        unsafe {
            let mut errs = Vec::new();
            let found = candidates.iter().find_map(|n| match Library::new(*n) {
                Ok(l) => Some((l, *n)),
                Err(e) => {
                    errs.push(format!("{n}: {e}"));
                    None
                }
            });
            let Some((lib, name)) = found else {
                // The dlerror names the real cause (a missing soname, a glibc too old for the
                // bundled build); the caller only reports that DRM capture is off.
                log::warn!("libdrmtap dlopen failed: {}", errs.join("; "));
                return None;
            };
            // Canonicalize the absolute candidate only: `dlopen` does not search the CWD for a bare
            // soname, while `canonicalize` resolves a relative name against it.
            let real = std::path::Path::new(name)
                .is_absolute()
                .then(|| std::fs::canonicalize(name).ok())
                .flatten();
            let version: FnVersion = *lib.get(b"drmtap_version").ok()?;
            let v = version();
            let (major, minor, patch) = ((v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff);
            if !abi_accepted(major, minor, patch) {
                let why = if major != DRMTAP_ABI_MAJOR {
                    "the struct layouts this build mirrors track the ABI major, so reading a \
                     frame descriptor through a mismatched one would mis-decode it"
                } else if minor > DRMTAP_ABI_MINOR {
                    "this build mirrors the struct layouts of the minors it was verified against; \
                     under 0.x semver the minor is the breaking axis, so an unverified minor \
                     could be read at the wrong offsets. Widening it is a deliberate act, done \
                     with the layouts re-checked field by field"
                } else {
                    "it predates the split-capture API, so its only capture path converts \
                     in-process, which in the root service means loading the GL stack there"
                };
                let (min_minor, min_patch) = DRMTAP_MIN_MINOR_PATCH;
                log::warn!(
                    "libdrmtap {name} reports v{major}.{minor}.{patch}, which this build cannot \
                     use (needs ABI major {DRMTAP_ABI_MAJOR}, minor at most {DRMTAP_ABI_MINOR}, at least \
                     v{DRMTAP_ABI_MAJOR}.{min_minor}.{min_patch}): {why}. Refusing to load; \
                     falling back to PipeWire/portal."
                );
                return None;
            }
            // The level range the library serves; it must include the level this build was written for.
            let abi_level = match lib.get::<FnAbi>(b"drmtap_abi") {
                Ok(abi) => {
                    let (mut current, mut oldest) = (0u32, 0u32);
                    abi(&mut current, &mut oldest);
                    if !(oldest..=current).contains(&DRMTAP_ABI_LEVEL) {
                        log::warn!(
                            "libdrmtap {name} v{major}.{minor}.{patch} serves ABI levels \
                             {oldest}..={current}, not {DRMTAP_ABI_LEVEL}. Refusing to load; \
                             falling back to PipeWire/portal."
                        );
                        return None;
                    }
                    current
                }
                Err(_) => 1,
            };
            let open: FnOpen = *lib.get(b"drmtap_open").ok()?;
            let close: FnClose = *lib.get(b"drmtap_close").ok()?;
            let list_displays: FnListDisplays = *lib.get(b"drmtap_list_displays").ok()?;
            let list_devices: Option<FnListDevices> =
                lib.get(b"drmtap_list_devices").ok().map(|s| *s);
            let grab_mapped: FnGrabMapped = *lib.get(b"drmtap_grab_mapped").ok()?;
            let frame_release: FnFrameRelease = *lib.get(b"drmtap_frame_release").ok()?;
            let get_cursor: FnGetCursor = *lib.get(b"drmtap_get_cursor").ok()?;
            let cursor_release: FnCursorRelease = *lib.get(b"drmtap_cursor_release").ok()?;
            let grab: Option<FnGrabDesc> = lib.get(b"drmtap_grab_desc").ok().map(|s| *s);
            let open_r: Option<FnOpenRender> = lib.get(b"drmtap_open_render").ok().map(|s| *s);
            let conv: Option<FnConvertDmabuf> =
                lib.get(b"drmtap_convert_dmabuf").ok().map(|s| *s);
            let (grab_desc, open_render, convert_dmabuf) = match (grab, open_r, conv) {
                (Some(g), Some(o), Some(c)) => (g, o, c),
                (grab, open_r, conv) => {
                    let mut missing = Vec::new();
                    if grab.is_none() {
                        missing.push("drmtap_grab_desc");
                    }
                    if open_r.is_none() {
                        missing.push("drmtap_open_render");
                    }
                    if conv.is_none() {
                        missing.push("drmtap_convert_dmabuf");
                    }
                    log::warn!(
                        "libdrmtap {name} reports v{major}.{minor}.{patch} but does not export \
                         {}: it is a stale or pre-release build, not the version it claims. \
                         Refusing to load; falling back to PipeWire/portal.",
                        missing.join(", ")
                    );
                    return None;
                }
            };
            let render_node: Option<FnRenderNode> =
                lib.get(b"drmtap_render_node").ok().map(|s| *s);
            let cursor_hotspot_valid: Option<FnCursorHotspotValid> =
                lib.get(b"drmtap_cursor_hotspot_valid").ok().map(|s| *s);
            let plane_rotation: Option<FnPlaneRotation> =
                lib.get(b"drmtap_plane_rotation").ok().map(|s| *s);
            let crtc_refresh: Option<FnCrtcRefresh> =
                lib.get(b"drmtap_crtc_refresh").ok().map(|s| *s);
            let packet = (|| {
                if abi_level < 2 {
                    return None;
                }
                Some((
                    *lib.get::<FnGrabPacket>(b"drmtap_grab_packet").ok()?,
                    *lib.get::<FnPacketRelease>(b"drmtap_packet_release").ok()?,
                    *lib.get::<FnConvertPacket>(b"drmtap_convert_packet").ok()?,
                ))
            })();
            let set_sdr_white: Option<FnSetSdrWhite> = if abi_level >= 3 {
                lib.get(b"drmtap_set_sdr_white").ok().map(|s| *s)
            } else {
                None
            };
            // Log the load only now that every required symbol resolved: this fn still returns None on a missing one.
            let loaded_from = real
                .as_ref()
                .map_or_else(|| name.to_owned(), |p| p.display().to_string());
            if loaded_from == name {
                log::info!("libdrmtap loaded: {name} (v{major}.{minor}.{patch})");
            } else {
                log::info!("libdrmtap loaded: {name} -> {loaded_from} (v{major}.{minor}.{patch})");
            }
            let (no_node, no_devices) = (render_node.is_none(), list_devices.is_none());
            if (minor, patch) >= (4, 15) && (no_node || no_devices) {
                let missing = if no_node && no_devices {
                    "drmtap_render_node and drmtap_list_devices"
                } else if no_node {
                    "drmtap_render_node"
                } else {
                    "drmtap_list_devices"
                };
                let effect = if no_node && no_devices {
                    "Multi-GPU display enumeration and exporting-GPU selection stay disabled."
                } else if no_node {
                    "Exporting-GPU selection stays disabled."
                } else {
                    "Multi-GPU display enumeration stays disabled."
                };
                log::warn!(
                    "libdrmtap at {loaded_from} reports v{major}.{minor}.{patch} but is missing \
                     {missing}: it is a stale or pre-release build. Check what the soname symlink \
                     points at and remove any leftover libdrmtap.so.0* beside it. {effect}"
                );
            }
            // Same shape as the check above, and for the same reason: a library that REPORTS a
            // version which exports the symbol and then does not have it is a stale or
            // hand-substituted object, and saying so beats silently taking the legacy path.
            if (minor, patch) >= (5, 6) && cursor_hotspot_valid.is_none() {
                log::warn!(
                    "libdrmtap at {loaded_from} reports v{major}.{minor}.{patch} but is missing \
                     drmtap_cursor_hotspot_valid: it is a stale or pre-release build. Check what \
                     the soname symlink points at. Cursor hotspot provenance falls back to \
                     guessing from the coordinates, which cannot tell an absent HOTSPOT_X/Y from \
                     a driver that really puts the hotspot at (0, 0)."
                );
            }
            if (minor, patch) >= (5, 8) && plane_rotation.is_none() {
                log::warn!(
                    "libdrmtap at {loaded_from} reports v{major}.{minor}.{patch} but is missing \
                     drmtap_plane_rotation: it is a stale or pre-release build. Check what the \
                     soname symlink points at. A 180-degree output rotated by the compositor in \
                     software will be captured upside down."
                );
            }
            if (minor, patch) >= (5, 9) && crtc_refresh.is_none() {
                log::warn!(
                    "libdrmtap at {loaded_from} reports v{major}.{minor}.{patch} but is missing \
                     drmtap_crtc_refresh: it is a stale or pre-release build. Check what the \
                     soname symlink points at. Capture paces to the whole-hertz refresh, so a \
                     59.94 Hz panel is sampled as if it were 60."
                );
            }
            if (minor, patch) >= (6, 2) && set_sdr_white.is_none() {
                log::warn!(
                    "libdrmtap at {loaded_from} reports v{major}.{minor}.{patch} but is missing \
                     drmtap_set_sdr_white: it is a stale or pre-release build. Check what the \
                     soname symlink points at. HDR -> SDR tone-mapping stays at the 203-nit default."
                );
            }
            Some(DrmtapLib {
                _lib: lib,
                open,
                close,
                list_displays,
                list_devices,
                grab_mapped,
                frame_release,
                get_cursor,
                cursor_release,
                cursor_hotspot_valid,
                grab_desc,
                open_render,
                convert_dmabuf,
                render_node,
                plane_rotation,
                crtc_refresh,
                packet,
                set_sdr_white,
                version: (major, minor, patch),
            })
        }
    }

    /// Apply SDR diffuse white (`0` = default 203, `10..=10000`) on a live context.
    /// SAFETY: `ctx` must be a live `drmtap_ctx` owned by the caller on its owning thread.
    pub(super) unsafe fn set_sdr_white(&self, ctx: *mut drmtap_ctx, nits: u32) -> bool {
        let Some(f) = self.set_sdr_white else {
            return false;
        };
        let rc = f(ctx, nits);
        if rc < 0 {
            hbb_common::throttled_log!(
                std::time::Duration::from_secs(30),
                warn,
                "drmtap_set_sdr_white({nits}) failed: errno {}",
                -rc
            );
            return false;
        }
        true
    }
}

static DRMTAP_LIB: OnceLock<Option<DrmtapLib>> = OnceLock::new();

/// The loaded libdrmtap, or None if the .so (or a runtime dep) is absent or its version/exports fall outside the ABI gate. Loaded once; a failure is remembered.
pub fn get() -> Option<&'static DrmtapLib> {
    DRMTAP_LIB
        .get_or_init(|| {
            let lib = DrmtapLib::load();
            if lib.is_none() {
                log::info!("libdrmtap not available or not usable; DRM capture disabled");
            }
            lib
        })
        .as_ref()
}

#[cfg(test)]
mod tests {
    use super::{
        abi_accepted, drmtap_packet, DRMTAP_ABI_MAJOR, DRMTAP_ABI_MINOR, DRMTAP_MIN_MINOR_PATCH,
    };

    #[test]
    fn abi_gate_accepts_the_floor_and_later_patches_of_the_same_minor() {
        let (min_minor, min_patch) = DRMTAP_MIN_MINOR_PATCH;
        assert!(abi_accepted(DRMTAP_ABI_MAJOR, min_minor, min_patch));
        for (minor, patch) in [(DRMTAP_ABI_MINOR, min_patch + 15), (DRMTAP_ABI_MINOR, 200)] {
            assert!(
                abi_accepted(DRMTAP_ABI_MAJOR, minor, patch),
                "v0.{minor}.{patch} is a patch of the verified minor and must be accepted"
            );
        }
        // Accepting 0.6 relies on its frozen `drmtap_packet`: bytes[1024], len, nfds, fds[16].
        assert_eq!(std::mem::size_of::<drmtap_packet>(), 1024 + 4 + 4 + 16 * 4);
    }

    #[test]
    fn abi_gate_rejects_an_unknown_newer_minor() {
        // Relative to DRMTAP_ABI_MINOR, so the next bump cannot leave this test asserting that the
        // NEW verified minor must be refused -- which is what a hardcoded list did before.
        let verified = DRMTAP_ABI_MINOR;
        for (minor, patch) in [(verified + 1, 0), (verified + 1, 99), (verified + 4, 9)] {
            assert!(
                !abi_accepted(DRMTAP_ABI_MAJOR, minor, patch),
                "v0.{minor}.{patch} is an unverified minor and must be refused"
            );
        }
        // Below the floor (0.4.x) is refused too.
        let below = DRMTAP_MIN_MINOR_PATCH.0 - 1;
        assert!(
            !abi_accepted(DRMTAP_ABI_MAJOR, below, 99),
            "v0.{below}.99 is below the floor"
        );
    }
}
