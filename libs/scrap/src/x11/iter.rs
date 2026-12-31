use std::ffi::CString;
use std::ptr;
use std::rc::Rc;

use crate::Pixfmt;
use hbb_common::libc;

use super::ffi::*;
use super::{Display, Rect, Server};

//TODO: Do I have to free the displays?

pub struct DisplayIter {
    outer: xcb_screen_iterator_t,
    // The monitor iterator points into the reply, so the reply is freed only when moving on.
    inner: Option<(
        xcb_randr_monitor_info_iterator_t,
        xcb_window_t,
        *mut xcb_randr_get_monitors_reply_t,
    )>,
    server: Rc<Server>,
}

impl DisplayIter {
    pub unsafe fn new(server: Rc<Server>) -> DisplayIter {
        let mut outer = xcb_setup_roots_iterator(server.setup());
        let inner = Self::next_screen(&mut outer, &server);
        DisplayIter {
            outer,
            inner,
            server,
        }
    }

    fn next_screen(
        outer: &mut xcb_screen_iterator_t,
        server: &Server,
    ) -> Option<(
        xcb_randr_monitor_info_iterator_t,
        xcb_window_t,
        *mut xcb_randr_get_monitors_reply_t,
    )> {
        if outer.rem == 0 {
            return None;
        }

        unsafe {
            let root = (*outer.data).root;

            if !has_randr(server) {
                return Some(root_as_monitor(outer));
            }

            let cookie = xcb_randr_get_monitors_unchecked(
                server.raw(),
                root,
                1, //TODO: I don't know if this should be true or false.
            );

            let response = xcb_randr_get_monitors_reply(server.raw(), cookie, ptr::null_mut());

            // RandR before 1.5 does not know this request.
            if response.is_null() {
                return Some(root_as_monitor(outer));
            }

            let inner = xcb_randr_get_monitors_monitors_iterator(response);

            xcb_screen_next(outer);

            Some((inner, root, response))
        }
    }

    fn free_reply(&mut self) {
        if let Some((_, _, response)) = self.inner.take() {
            unsafe {
                libc::free(response as *mut _);
            }
        }
    }
}

impl Iterator for DisplayIter {
    type Item = Display;

    fn next(&mut self) -> Option<Display> {
        loop {
            if let Some((ref mut inner, root, _)) = self.inner {
                // If there is something in the current screen, return that.
                if inner.rem != 0 {
                    unsafe {
                        let data = &*inner.data;
                        let name = get_atom_name(self.server.raw(), data.name);
                        let pixfmt = get_pixfmt(self.server.raw(), root).unwrap_or(Pixfmt::BGRA);
                        let rect = Rect {
                            x: data.x,
                            y: data.y,
                            w: data.width,
                            h: data.height,
                        };
                        let display = Display::new(
                            self.server.clone(),
                            data.primary != 0,
                            clip_to_root(rect, get_root_size(self.server.raw(), root)),
                            root,
                            name,
                            pixfmt,
                        );

                        xcb_randr_monitor_info_next(inner);
                        return Some(display);
                    }
                }
            } else {
                // If there is no current screen, the screen iterator is empty.
                return None;
            }

            // The current screen was empty, so try the next screen.
            self.free_reply();
            self.inner = Self::next_screen(&mut self.outer, &self.server);
        }
    }
}

impl Drop for DisplayIter {
    fn drop(&mut self) {
        self.free_reply();
    }
}

// libxcb closes the connection when a request belongs to an extension the server does not have.
unsafe fn has_randr(server: &Server) -> bool {
    let data = xcb_get_extension_data(server.raw(), ptr::addr_of_mut!(xcb_randr_id));
    !data.is_null() && (*data).present != 0
}

// An X server has no RandR when Xinerama is on. Its root window then stands for the only monitor.
// `free_reply` frees the monitor like a reply.
unsafe fn root_as_monitor(
    outer: &mut xcb_screen_iterator_t,
) -> (
    xcb_randr_monitor_info_iterator_t,
    xcb_window_t,
    *mut xcb_randr_get_monitors_reply_t,
) {
    let screen = &*outer.data;
    let size = std::mem::size_of::<xcb_randr_monitor_info_t>();
    let monitor = libc::calloc(1, size) as *mut xcb_randr_monitor_info_t;
    if !monitor.is_null() {
        (*monitor).primary = 1;
        (*monitor).width = screen.width_in_pixels;
        (*monitor).height = screen.height_in_pixels;
    }
    let inner = xcb_randr_monitor_info_iterator_t {
        data: monitor,
        rem: !monitor.is_null() as _,
        index: 0,
    };
    xcb_screen_next(outer);
    (inner, screen.root, monitor as _)
}

fn get_atom_name(conn: *mut xcb_connection_t, atom: xcb_atom_t) -> String {
    let empty = "".to_owned();
    if atom == 0 {
        return empty;
    }
    unsafe {
        let mut e: *mut xcb_generic_error_t = std::ptr::null_mut();
        let reply = xcb_get_atom_name_reply(conn, xcb_get_atom_name(conn, atom), &mut e as _);
        if reply == std::ptr::null() {
            return empty;
        }
        let length = xcb_get_atom_name_name_length(reply);
        let name = xcb_get_atom_name_name(reply);
        let mut v = vec![0u8; length as _];
        std::ptr::copy_nonoverlapping(name as _, v.as_mut_ptr(), length as _);
        libc::free(reply as *mut _);
        if let Ok(s) = CString::new(v) {
            return s.to_string_lossy().to_string();
        }
        empty
    }
}

unsafe fn get_root_size(conn: *mut xcb_connection_t, root: xcb_window_t) -> Option<(u16, u16)> {
    let geo_cookie = xcb_get_geometry_unchecked(conn, root);
    let geo = xcb_get_geometry_reply(conn, geo_cookie, ptr::null_mut());
    if geo.is_null() {
        return None;
    }
    let size = ((*geo).width, (*geo).height);
    libc::free(geo as _);
    Some(size)
}

// With a fractional scale, XFCE can round the screen size down while the X server rounds the monitor
// size up. ShmGetImage fails for a rect that leaves the root window, and the peer sees only black.
fn clip_to_root(rect: Rect, root: Option<(u16, u16)>) -> Rect {
    let clip = |pos: i16, len: u16, max: u16| {
        let inside = max as i32 - pos as i32;
        if pos >= 0 && inside > 0 {
            len.min(inside as u16)
        } else {
            len
        }
    };
    match root {
        Some((w, h)) => Rect {
            w: clip(rect.x, rect.w, w),
            h: clip(rect.y, rect.h, h),
            ..rect
        },
        None => rect,
    }
}

unsafe fn get_pixfmt(conn: *mut xcb_connection_t, root: xcb_window_t) -> Option<Pixfmt> {
    let geo_cookie = xcb_get_geometry_unchecked(conn, root);
    let geo = xcb_get_geometry_reply(conn, geo_cookie, ptr::null_mut());
    if geo.is_null() {
        return None;
    }
    let depth = (*geo).depth;
    libc::free(geo as _);
    // now only support little endian
    // https://github.com/FFmpeg/FFmpeg/blob/a9c05eb657d0d05f3ac79fe9973581a41b265a5e/libavdevice/xcbgrab.c#L519
    match depth {
        16 => Some(Pixfmt::RGB565LE),
        32 => Some(Pixfmt::BGRA),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::{clip_to_root, Rect};

    #[test]
    fn a_monitor_is_clipped_to_the_root_window() {
        let rect = |x, y, w, h| Rect { x, y, w, h };
        // 1360x768 scaled by 1.15.
        let clipped = clip_to_root(rect(0, 0, 1564, 884), Some((1564, 883)));
        assert_eq!(clipped, rect(0, 0, 1564, 883));
        let second = clip_to_root(rect(1920, 0, 1564, 884), Some((3483, 1080)));
        assert_eq!(second, rect(1920, 0, 1563, 884));
        let fits = rect(1920, 0, 1920, 1080);
        assert_eq!(clip_to_root(fits, Some((3840, 1080))), fits);
        assert_eq!(clip_to_root(fits, None), fits);
    }
}
