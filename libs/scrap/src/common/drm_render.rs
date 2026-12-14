// Unprivileged half of the split DRM/KMS capture path: the root `--service` exports a scanout
// dma-buf fd + descriptor, this side imports it and EGL-detiles. libEGL/libGLESv2 are dlopen'd
// in the UNPRIVILEGED process on this path; the root service loads them only if it falls back to
// its own CPU-mapped grab (`drmtap_grab_mapped`).

use super::drmtap_dl::{self, drmtap_ctx, drmtap_dmabuf_desc, drmtap_frame_info, DrmtapLib};
use super::Pixfmt;
use hbb_common::log;
use std::ffi::CString;
use std::io;
use std::os::fd::RawFd;

use super::drm_reader::{
    DRM_FORMAT_ABGR8888, DRM_FORMAT_ARGB8888, DRM_FORMAT_XBGR8888, DRM_FORMAT_XRGB8888,
    MAX_DIM, MAX_FRAME_BYTES,
};

/// Unprivileged DRM render-node convert context. !Send/!Sync via the raw ctx pointer: the context
/// and libdrmtap's thread-local EGL state must be created, used (`convert`) and closed on ONE thread.
pub struct RenderConverter {
    lib: &'static DrmtapLib,
    ctx: *mut drmtap_ctx,
    sdr_white_err_logged: bool,
}

impl RenderConverter {
    /// `node` is the render node of the GPU that exports the scanout; `None`/invalid path falls back to libdrmtap auto-selection.
    pub fn open_render(node: Option<&str>) -> Option<RenderConverter> {
        let lib = drmtap_dl::get()?;
        let open_render = lib.open_render;
        let node_cstr = match node.filter(|n| !n.is_empty()) {
            None => None,
            // Open the CANONICAL path the gate resolved: opening the IPC string would re-walk its symlinks after the check.
            Some(n) => match super::drm_reader::device_under_dev_dri(n) {
                None => {
                    log::warn!("drm: render node {n:?} is not under /dev/dri; auto-selecting");
                    None
                }
                Some(canonical) => canonical.to_str().and_then(|s| CString::new(s).ok()),
            },
        };
        // SAFETY: resolved C entry point; `node_cstr` outlives the call, NULL requests auto-selection.
        let ctx = unsafe {
            open_render(node_cstr.as_ref().map_or(std::ptr::null(), |c| c.as_ptr()))
        };
        if ctx.is_null() {
            log::info!(
                "drmtap_open_render({}) failed; no usable DRM render node",
                node_cstr.as_ref().map_or("NULL".to_owned(), |c| format!("{c:?}"))
            );
            return None;
        }
        match node_cstr {
            Some(c) => log::info!(
                "drm: opened unprivileged convert context on the exporting GPU ({c:?})"
            ),
            None => log::info!(
                "drm: opened unprivileged render-node convert context (auto-selected)"
            ),
        }
        Some(RenderConverter {
            lib,
            ctx,
            sdr_white_err_logged: false,
        })
    }

    /// Returns context-owned linear pixels valid ONLY until the next `convert()`; row stride is `len / height`.
    pub fn convert(
        &mut self,
        desc: &mut drmtap_dmabuf_desc,
        received_fd: RawFd,
    ) -> io::Result<(&[u8], u32, u32, Pixfmt)> {
        {
            let (w, h) = (desc.width, desc.height);
            if w == 0 || h == 0 || w > MAX_DIM || h > MAX_DIM {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    format!("drm: refusing a dma-buf descriptor with geometry {w}x{h}"),
                ));
            }
            // Reject, do not clamp, and write the normalized count back so the C reads the count bounded here.
            let planes = if desc.num_planes == 0 { 1 } else { desc.num_planes };
            if planes > 4 {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    format!(
                        "drm: refusing a dma-buf descriptor with num_planes {} (1..=4)",
                        desc.num_planes
                    ),
                ));
            }
            desc.num_planes = planes;
            let planes = planes as usize;
            for p in 0..planes {
                let extent = (desc.pitches[p] as usize)
                    .checked_mul(h as usize)
                    .and_then(|rows| rows.checked_add(desc.offsets[p] as usize));
                match extent {
                    Some(end) if end <= MAX_FRAME_BYTES => {}
                    other => {
                        return Err(io::Error::new(
                            io::ErrorKind::InvalidData,
                            format!(
                                "drm: refusing dma-buf plane {p} (offset {} pitch {} over {h} rows -> {other:?}, cap {MAX_FRAME_BYTES})",
                                desc.offsets[p], desc.pitches[p]
                            ),
                        ));
                    }
                }
            }
        }
        let convert_dmabuf = self.lib.convert_dmabuf;
        // LOAD-BEARING: the fd the exporter serialized was process-local; -1 means reuse the cached import for `fb_id`.
        desc.dma_buf_fd = received_fd;
        // SAFETY: self.ctx is a valid render context; `desc` is fully initialized; `frame` is zeroed
        // before the call. libdrmtap OWNS `frame.data`: no release/free from this side (drmtap.h).
        unsafe {
            let mut frame: drmtap_frame_info = std::mem::zeroed();
            let ret = convert_dmabuf(self.ctx, &*desc as *const drmtap_dmabuf_desc, &mut frame);
            if ret < 0 {
                let errno = -ret;
                if errno == hbb_common::libc::EAGAIN
                    || errno == hbb_common::libc::EBUSY
                    || errno == hbb_common::libc::EINTR
                {
                    return Err(io::ErrorKind::WouldBlock.into());
                }
                return Err(io::Error::new(
                    io::ErrorKind::Other,
                    format!("drmtap_convert_dmabuf failed: errno {errno}"),
                ));
            }
            if frame.data.is_null() || frame.width == 0 || frame.height == 0 || frame.stride == 0 {
                return Err(io::Error::new(
                    io::ErrorKind::Other,
                    "drmtap_convert_dmabuf produced an empty frame",
                ));
            }
            let w = frame.width;
            let h = frame.height;
            let stride = frame.stride as usize;
            // A stride below 32bpp under-sizes the row and, read as BGRA downstream, discloses adjacent memory.
            if w > MAX_DIM || h > MAX_DIM || stride < (w as usize) * 4 {
                return Err(io::Error::new(
                    io::ErrorKind::Other,
                    format!(
                        "drmtap_convert_dmabuf bad geometry {w}x{h} stride {stride} fourcc {:#010x}",
                        frame.format
                    ),
                ));
            }
            let len = match stride.checked_mul(h as usize) {
                Some(sz) if sz > 0 && sz <= MAX_FRAME_BYTES => sz,
                other => {
                    return Err(io::Error::new(
                        io::ErrorKind::Other,
                        format!("drmtap_convert_dmabuf frame size out of range ({other:?} bytes)"),
                    ));
                }
            };
            let pixfmt = match frame.format {
                DRM_FORMAT_XRGB8888 | DRM_FORMAT_ARGB8888 => Pixfmt::BGRA,
                DRM_FORMAT_XBGR8888 | DRM_FORMAT_ABGR8888 => Pixfmt::RGBA,
                // Unset by an older convert -> libdrmtap's normalized BGRA.
                0 => Pixfmt::BGRA,
                other => {
                    return Err(io::Error::new(
                        io::ErrorKind::Other,
                        format!("drmtap_convert_dmabuf produced an unsupported output fourcc {other:#010x}"),
                    ));
                }
            };
            let data = std::slice::from_raw_parts(frame.data as *const u8, len);
            Ok((data, w, h, pixfmt))
        }
    }

    /// Composes a packet from `DrmReader::grab_packet` into one CRTC-sized frame; libdrmtap checks
    /// the bytes and every fd before it uses them. Same output contract and checks as `convert()`.
    pub fn convert_packet(
        &mut self,
        bytes: &[u8],
        fds: &[RawFd],
    ) -> io::Result<(&[u8], u32, u32, Pixfmt)> {
        let Some((_, _, convert_packet)) = self.lib.packet else {
            return Err(io::Error::new(
                io::ErrorKind::Other,
                "drm: libdrmtap has no packet API",
            ));
        };
        // SAFETY: self.ctx is a valid render context; `bytes` and `fds` are only read during the
        // call; `frame` is zeroed and libdrmtap owns its pixels, as in `convert()`.
        unsafe {
            let mut frame: drmtap_frame_info = std::mem::zeroed();
            let ret = convert_packet(
                self.ctx,
                bytes.as_ptr(),
                bytes.len(),
                fds.as_ptr(),
                fds.len(),
                &mut frame,
            );
            if ret < 0 {
                let errno = -ret;
                if errno == hbb_common::libc::EAGAIN
                    || errno == hbb_common::libc::EBUSY
                    || errno == hbb_common::libc::EINTR
                {
                    return Err(io::ErrorKind::WouldBlock.into());
                }
                return Err(io::Error::new(
                    io::ErrorKind::Other,
                    format!("drmtap_convert_packet failed: errno {errno}"),
                ));
            }
            if frame.data.is_null() || frame.width == 0 || frame.height == 0 || frame.stride == 0 {
                return Err(io::Error::new(
                    io::ErrorKind::Other,
                    "drmtap_convert_packet produced an empty frame",
                ));
            }
            let w = frame.width;
            let h = frame.height;
            let stride = frame.stride as usize;
            if w > MAX_DIM || h > MAX_DIM || stride < (w as usize) * 4 {
                return Err(io::Error::new(
                    io::ErrorKind::Other,
                    format!(
                        "drmtap_convert_packet bad geometry {w}x{h} stride {stride} fourcc {:#010x}",
                        frame.format
                    ),
                ));
            }
            let len = match stride.checked_mul(h as usize) {
                Some(sz) if sz > 0 && sz <= MAX_FRAME_BYTES => sz,
                other => {
                    return Err(io::Error::new(
                        io::ErrorKind::Other,
                        format!("drmtap_convert_packet frame size out of range ({other:?} bytes)"),
                    ));
                }
            };
            let pixfmt = match frame.format {
                DRM_FORMAT_XRGB8888 | DRM_FORMAT_ARGB8888 => Pixfmt::BGRA,
                DRM_FORMAT_XBGR8888 | DRM_FORMAT_ABGR8888 => Pixfmt::RGBA,
                other => {
                    return Err(io::Error::new(
                        io::ErrorKind::Other,
                        format!("drmtap_convert_packet produced an unsupported output fourcc {other:#010x}"),
                    ));
                }
            };
            let data = std::slice::from_raw_parts(frame.data as *const u8, len);
            Ok((data, w, h, pixfmt))
        }
    }

    /// The DRM `rotation` of the frame the last `convert_packet` produced: rotate-0 for a composed
    /// frame, the plane's own for one layer converted as its buffer. Same answers as
    /// `DrmReader::plane_rotation`.
    pub fn plane_rotation(&mut self) -> Option<u32> {
        let f = self.lib.plane_rotation?;
        let mut rotation: u32 = 0;
        // SAFETY: self.ctx is a live context and `rotation` outlives the call.
        let rc = unsafe { f(self.ctx, &mut rotation) };
        super::drm_reader::plane_rotation_answer(rc, rotation)
    }

    /// Whether the loaded libdrmtap exports `drmtap_set_sdr_white` (>= 0.6.2, ABI level 3).
    pub fn supports_sdr_white(&self) -> bool {
        self.lib.set_sdr_white.is_some()
    }

    /// Set the SDR diffuse white reference in nits (`0` = default 203, or `10..=10000`) for
    /// HDR -> SDR tone-mapping on this render context. Persists across frames; ignored on SDR
    /// scanouts. Returns `false` when the loaded libdrmtap predates 0.6.2 or rejects `nits`.
    pub fn set_sdr_white(&mut self, nits: u32) -> bool {
        let Some(f) = self.lib.set_sdr_white else {
            return false;
        };
        // SAFETY: self.ctx is a live render context owned by this converter.
        let rc = unsafe { f(self.ctx, nits) };
        if rc < 0 {
            if !self.sdr_white_err_logged {
                self.sdr_white_err_logged = true;
                log::warn!("drmtap_set_sdr_white({nits}) failed: errno {}", -rc);
            } else {
                log::debug!("drmtap_set_sdr_white({nits}) failed: errno {}", -rc);
            }
            return false;
        }
        self.sdr_white_err_logged = false;
        true
    }
}

impl Drop for RenderConverter {
    fn drop(&mut self) {
        if !self.ctx.is_null() {
            // SAFETY: ctx came from drmtap_open_render and is non-null; the !Send ctx pointer keeps
            // this drop on the thread that created and used it (thread-local EGL + cached imports).
            unsafe { (self.lib.close)(self.ctx) };
            self.ctx = std::ptr::null_mut();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::RenderConverter;
    use crate::drmtap_dl::{drmtap_ctx, drmtap_dmabuf_desc, drmtap_frame_info, DrmtapLib};
    use std::os::raw::c_int;
    use std::sync::atomic::{AtomicU32, Ordering};

    static LAST_NITS: AtomicU32 = AtomicU32::new(u32::MAX);

    unsafe extern "C" fn dummy_grab_mapped(_: *mut drmtap_ctx, _: *mut drmtap_frame_info) -> c_int {
        -1
    }
    unsafe extern "C" fn dummy_frame_release(_: *mut drmtap_ctx, _: *mut drmtap_frame_info) {}
    unsafe extern "C" fn dummy_grab_desc(
        _: *mut drmtap_ctx,
        _: *mut drmtap_dmabuf_desc,
        _: *mut drmtap_frame_info,
    ) -> c_int {
        -1
    }
    unsafe extern "C" fn dummy_plane_rot(_: *mut drmtap_ctx, _: *mut u32) -> c_int {
        -1
    }
    unsafe extern "C" fn fake_set_sdr_white(_: *mut drmtap_ctx, nits: u32) -> c_int {
        if nits != 0 && !(10..=10_000).contains(&nits) {
            return -hbb_common::libc::EINVAL;
        }
        LAST_NITS.store(nits, Ordering::SeqCst);
        0
    }

    #[test]
    fn set_sdr_white_handles_absent_valid_and_invalid_values() {
        let absent = Box::leak(Box::new(DrmtapLib::fake(
            dummy_grab_mapped,
            dummy_frame_release,
            dummy_grab_desc,
            dummy_plane_rot,
        )));
        let mut conv_old = RenderConverter {
            lib: absent,
            ctx: std::ptr::null_mut(),
            sdr_white_err_logged: false,
        };
        assert!(!conv_old.supports_sdr_white());
        assert!(!conv_old.set_sdr_white(177));

        let mut with_setter = DrmtapLib::fake(
            dummy_grab_mapped,
            dummy_frame_release,
            dummy_grab_desc,
            dummy_plane_rot,
        );
        with_setter.set_sdr_white = Some(fake_set_sdr_white);
        let with_setter = Box::leak(Box::new(with_setter));
        let mut conv = RenderConverter {
            lib: with_setter,
            ctx: std::ptr::null_mut(),
            sdr_white_err_logged: false,
        };
        assert!(conv.supports_sdr_white());
        assert!(conv.set_sdr_white(177));
        assert_eq!(LAST_NITS.load(Ordering::SeqCst), 177);
        assert!(!conv.set_sdr_white(5));
        assert_eq!(LAST_NITS.load(Ordering::SeqCst), 177);
        assert!(conv.set_sdr_white(0));
        assert_eq!(LAST_NITS.load(Ordering::SeqCst), 0);
    }
}
