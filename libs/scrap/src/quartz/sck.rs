use std::panic::{catch_unwind, AssertUnwindSafe};

use hbb_common::libc::c_void;
use hbb_common::log;

use super::config::Config;
use super::frame::Frame;

type SckFrameCallback = unsafe extern "C" fn(
    base_address: *const u8,
    width: usize,
    height: usize,
    bytes_per_row: usize,
    user_data: *mut c_void,
);

extern "C" {
    fn scrap_sck_create(
        display_id: u32,
        width: usize,
        height: usize,
        queue_depth: i32,
        show_cursor: bool,
        scales_to_fit: bool,
        min_frame_interval_sec: f64,
        callback: SckFrameCallback,
        user_data: *mut c_void,
        out_error_code: *mut i32,
    ) -> *mut c_void;

    fn scrap_sck_has_errored(handle: *mut c_void) -> bool;

    fn scrap_sck_stop_and_destroy(handle: *mut c_void);
}

struct CallbackContext<F: Fn(Frame) + 'static> {
    handler: F,
    width: usize,
    height: usize,
}

unsafe extern "C" fn frame_trampoline<F: Fn(Frame) + 'static>(
    base_address: *const u8,
    width: usize,
    height: usize,
    bytes_per_row: usize,
    user_data: *mut c_void,
) {
    if base_address.is_null() || user_data.is_null() {
        return;
    }
    let ctx = &*(user_data as *const CallbackContext<F>);
    // Guard against unwinding across `extern "C"` in dev/unwind builds
    // (release builds use `panic = "abort"` so panics abort there directly).
    if catch_unwind(AssertUnwindSafe(|| {
        if let Some(frame) = Frame::from_sck_bgra(
            base_address,
            width,
            height,
            bytes_per_row,
            ctx.width,
            ctx.height,
        ) {
            (ctx.handler)(frame);
        }
    }))
    .is_err()
    {
        log::error!("ScreenCaptureKit frame handler panicked");
    }
}

pub fn is_disabled_by_env() -> bool {
    std::env::var("RUSTDESK_DISABLE_SCK_CAPTURE")
        .map(|v| {
            let v = v.trim();
            v == "1" || v.eq_ignore_ascii_case("true")
        })
        .unwrap_or(false)
}

pub struct SckCapturer {
    handle: *mut c_void,
    ctx_ptr: *mut c_void,
    drop_ctx: unsafe fn(*mut c_void),
}

unsafe fn drop_typed_ctx<F: Fn(Frame) + 'static>(ptr: *mut c_void) {
    if !ptr.is_null() {
        drop(Box::from_raw(ptr as *mut CallbackContext<F>));
    }
}

impl SckCapturer {
    pub fn new<F: Fn(Frame) + 'static>(
        display_id: u32,
        width: usize,
        height: usize,
        config: &Config,
        handler: F,
    ) -> Result<Self, (i32, F)> {
        let ctx = Box::new(CallbackContext {
            handler,
            width,
            height,
        });
        let ctx_raw = Box::into_raw(ctx);
        let mut err_code: i32 = 0;

        let handle = unsafe {
            scrap_sck_create(
                display_id,
                width,
                height,
                config.queue_length as i32,
                config.cursor,
                // SCStreamConfiguration.scalesToFit scales the captured display
                // to the configured output width/height; Config.letterbox has no
                // direct equivalent on ScreenCaptureKit.
                true,
                config.throttle,
                frame_trampoline::<F>,
                ctx_raw as *mut c_void,
                &mut err_code,
            )
        };

        if handle.is_null() {
            let ctx = unsafe { Box::from_raw(ctx_raw) };
            return Err((err_code, ctx.handler));
        }

        Ok(SckCapturer {
            handle,
            ctx_ptr: ctx_raw as *mut c_void,
            drop_ctx: drop_typed_ctx::<F>,
        })
    }

    pub fn has_errored(&self) -> bool {
        unsafe { scrap_sck_has_errored(self.handle) }
    }
}

impl Drop for SckCapturer {
    fn drop(&mut self) {
        unsafe {
            // Stop SCStream and drain sampleQueue before freeing CallbackContext.
            scrap_sck_stop_and_destroy(self.handle);
            (self.drop_ctx)(self.ctx_ptr);
        }
    }
}
