use super::ffi::*;
use super::Display;
use hbb_common::libc;
use std::{io, ptr, slice};

pub struct Capturer {
    display: Display,
    shmid: i32,
    xcbid: u32,
    buffer: *const u8,

    size: usize,
    saved_raw_data: Vec<u8>, // for faster compare and copy
}

impl Capturer {
    pub fn new(display: Display) -> io::Result<Capturer> {
        // Calculate dimensions.

        let pixel_width = display.pixfmt().bytes_per_pixel();
        let rect = display.rect();
        let pad = scanline_pad_bytes(&display, pixel_width * 8);
        let size = image_size(rect.w as usize, rect.h as usize, pixel_width, pad);

        // Create a shared memory segment.

        let shmid = unsafe {
            libc::shmget(
                libc::IPC_PRIVATE,
                size,
                // Everyone can do anything.
                libc::IPC_CREAT | 0o777,
            )
        };

        if shmid == -1 {
            return Err(io::Error::last_os_error());
        }

        // Attach the segment to a readable address.

        let buffer = unsafe { libc::shmat(shmid, ptr::null(), libc::SHM_RDONLY) } as *mut u8;

        if buffer as isize == -1 {
            return Err(io::Error::last_os_error());
        }

        // Attach the segment to XCB.

        let server = display.server().raw();
        let xcbid = unsafe { xcb_generate_id(server) };
        unsafe {
            xcb_shm_attach(
                server,
                xcbid,
                shmid as u32,
                0, // False, i.e. not read-only.
            );
        }

        let c = Capturer {
            display,
            shmid,
            xcbid,
            buffer,
            size,
            saved_raw_data: Vec::new(),
        };
        Ok(c)
    }

    pub fn display(&self) -> &Display {
        &self.display
    }

    fn get_image(&self) {
        let rect = self.display.rect();
        unsafe {
            let request = xcb_shm_get_image_unchecked(
                self.display.server().raw(),
                self.display.root(),
                rect.x,
                rect.y,
                rect.w,
                rect.h,
                !0,
                XCB_IMAGE_FORMAT_Z_PIXMAP,
                self.xcbid,
                0,
            );
            let response =
                xcb_shm_get_image_reply(self.display.server().raw(), request, ptr::null_mut());
            libc::free(response as *mut _);
        }
    }

    pub fn frame<'b>(&'b mut self) -> std::io::Result<&'b [u8]> {
        self.get_image();
        let result = unsafe { slice::from_raw_parts(self.buffer, self.size) };
        crate::would_block_if_equal(&mut self.saved_raw_data, result)?;
        Ok(result)
    }
}

impl Drop for Capturer {
    fn drop(&mut self) {
        unsafe {
            // Detach segment from XCB.
            xcb_shm_detach(self.display.server().raw(), self.xcbid);
            // Detach segment from our space.
            libc::shmdt(self.buffer as *mut _);
            // Destroy the shared memory segment.
            libc::shmctl(self.shmid, libc::IPC_RMID, ptr::null_mut());
        }
    }
}

// The server pads each row of a ZPixmap image to the scanline pad of its pixmap format: at 16 bits
// per pixel and an odd width, width * height * 2 bytes is too small and ShmGetImage fails.
fn image_size(width: usize, height: usize, bytes_per_pixel: usize, pad_bytes: usize) -> usize {
    (width * bytes_per_pixel + pad_bytes - 1) / pad_bytes * pad_bytes * height
}

// 1 (no padding, as before) unless the pixmap format of the root's depth has this pixel size and a
// pad the protocol allows.
fn scanline_pad_bytes(display: &Display, bits_per_pixel: usize) -> usize {
    // The setup belongs to the connection that `display` keeps open.
    let setup = display.server().setup();
    let (depth, formats) = unsafe {
        let mut screens = xcb_setup_roots_iterator(setup);
        let mut depth = None;
        while screens.rem > 0 {
            if (*screens.data).root == display.root() {
                depth = Some((*screens.data).root_depth);
                break;
            }
            xcb_screen_next(&mut screens);
        }
        let len = xcb_setup_pixmap_formats_length(setup);
        if len <= 0 {
            return 1;
        }
        (
            depth,
            slice::from_raw_parts(xcb_setup_pixmap_formats(setup), len as usize),
        )
    };
    match formats
        .iter()
        .find(|f| Some(f.depth) == depth && f.bits_per_pixel as usize == bits_per_pixel)
        .map(|f| f.scanline_pad)
    {
        Some(pad @ (8 | 16 | 32)) => pad as usize / 8,
        _ => 1,
    }
}

#[cfg(test)]
mod tests {
    use super::image_size;

    #[test]
    fn image_size_includes_the_row_padding_of_odd_16_bit_widths() {
        assert_eq!(image_size(1023, 768, 2, 4), 2048 * 768);
        assert_eq!(image_size(1280, 800, 2, 4), 1280 * 800 * 2);
        for pad in [1, 2, 4] {
            assert_eq!(image_size(1023, 768, 4, pad), 1023 * 768 * 4);
        }
    }
}
