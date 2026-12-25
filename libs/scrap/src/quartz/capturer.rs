use std::ptr;

use block::{Block, ConcreteBlock};
use hbb_common::libc::c_void;
use hbb_common::log;
use std::sync::{Arc, Mutex};

use super::config::Config;
use super::display::Display;
use super::ffi::*;
use super::frame::Frame;
use super::sck::{self, SckCapturer};

enum CaptureBackend {
    Sck(SckCapturer),
    CgDisplayStream {
        stream: CGDisplayStreamRef,
        queue: DispatchQueue,
        stopped: Arc<Mutex<bool>>,
    },
}

pub struct Capturer {
    backend: CaptureBackend,

    width: usize,
    height: usize,
    format: PixelFormat,
    display: Display,
}

impl Capturer {
    pub fn new<F: Fn(Frame) + 'static>(
        display: Display,
        width: usize,
        height: usize,
        format: PixelFormat,
        config: Config,
        mut handler: F,
    ) -> Result<Capturer, CGError> {
        if format == PixelFormat::Argb8888 && !sck::is_disabled_by_env() && sck::is_available() {
            match SckCapturer::new(display.id(), width, height, &config, handler) {
                Ok(sck_capturer) => {
                    log::info!(
                        "Using ScreenCaptureKit backend for display {} ({}x{})",
                        display.id(),
                        width,
                        height
                    );
                    return Ok(Capturer {
                        backend: CaptureBackend::Sck(sck_capturer),
                        width,
                        height,
                        format,
                        display,
                    });
                }
                Err((err_code, returned_handler)) => {
                    log::warn!(
                        "ScreenCaptureKit init failed for display {} (code={}), falling back to CGDisplayStream",
                        display.id(),
                        err_code
                    );
                    handler = returned_handler;
                }
            }
        }

        let stopped = Arc::new(Mutex::new(false));
        let cloned_stopped = stopped.clone();
        let handler: FrameAvailableHandler = ConcreteBlock::new(move |status, _, surface, _| {
            use self::CGDisplayStreamFrameStatus::*;
            if status == Stopped {
                let mut lock = cloned_stopped.lock().unwrap();
                *lock = true;
                return;
            }
            if status == FrameComplete {
                handler(unsafe { Frame::new(surface) });
            }
        })
        .copy();

        let queue = unsafe {
            dispatch_queue_create(
                b"quadrupleslap.scrap\0".as_ptr() as *const i8,
                ptr::null_mut(),
            )
        };

        let stream = unsafe {
            let config = config.build();
            let stream = CGDisplayStreamCreateWithDispatchQueue(
                display.id(),
                width,
                height,
                format,
                config,
                queue,
                &*handler as *const Block<_, _> as *const c_void,
            );
            CFRelease(config);
            stream
        };

        match unsafe { CGDisplayStreamStart(stream) } {
            CGError::Success => Ok(Capturer {
                backend: CaptureBackend::CgDisplayStream {
                    stream,
                    queue,
                    stopped,
                },
                width,
                height,
                format,
                display,
            }),
            x => Err(x),
        }
    }

    pub fn width(&self) -> usize {
        self.width
    }
    pub fn height(&self) -> usize {
        self.height
    }
    pub fn format(&self) -> PixelFormat {
        self.format
    }
    pub fn display(&self) -> Display {
        self.display
    }

    pub fn has_errored(&self) -> bool {
        match &self.backend {
            CaptureBackend::Sck(sck) => sck.has_errored(),
            CaptureBackend::CgDisplayStream { stopped, .. } => {
                stopped.lock().map(|g| *g).unwrap_or(false)
            }
        }
    }
}

impl Drop for Capturer {
    fn drop(&mut self) {
        if let CaptureBackend::CgDisplayStream {
            stream,
            queue,
            stopped,
        } = &mut self.backend
        {
            unsafe {
                let _ = CGDisplayStreamStop(*stream);
                loop {
                    if *stopped.lock().unwrap() {
                        break;
                    }
                    std::thread::sleep(std::time::Duration::from_millis(30));
                }
                CFRelease(*stream);
                dispatch_release(*queue);
            }
        }
    }
}
