use std::{ops, ptr, slice};

use super::ffi::*;

enum FrameInner {
    IOSurface {
        surface: IOSurfaceRef,
        inner: &'static [u8],
        bgra: Vec<u8>,
        bgra_stride: usize,
    },
    Bgra {
        bgra: Vec<u8>,
        bgra_stride: usize,
    },
}

pub struct Frame(FrameInner);

impl Frame {
    pub unsafe fn new(surface: IOSurfaceRef) -> Frame {
        CFRetain(surface);
        IOSurfaceIncrementUseCount(surface);

        IOSurfaceLock(surface, SURFACE_LOCK_READ_ONLY, ptr::null_mut());

        let inner = slice::from_raw_parts(
            IOSurfaceGetBaseAddress(surface) as *const u8,
            IOSurfaceGetAllocSize(surface),
        );

        Frame(FrameInner::IOSurface {
            surface,
            inner,
            bgra: Vec::new(),
            bgra_stride: 0,
        })
    }

    pub unsafe fn from_sck_bgra(
        src: *const u8,
        src_width: usize,
        src_height: usize,
        src_bytes_per_row: usize,
        dst_width: usize,
        dst_height: usize,
    ) -> Option<Frame> {
        if src.is_null()
            || src_width == 0
            || src_height == 0
            || src_width != dst_width
            || src_height != dst_height
        {
            return None;
        }
        let dst_row_bytes = dst_width.checked_mul(4)?;
        if src_bytes_per_row < dst_row_bytes {
            return None;
        }
        let total_bytes = dst_row_bytes.checked_mul(dst_height)?;
        // Verify source offset arithmetic cannot overflow before copying.
        src_bytes_per_row.checked_mul(src_height)?;

        let mut bgra = Vec::with_capacity(total_bytes);
        let dst_ptr = bgra.as_mut_ptr();
        if src_bytes_per_row == dst_row_bytes {
            ptr::copy_nonoverlapping(src, dst_ptr, total_bytes);
        } else {
            for y in 0..dst_height {
                ptr::copy_nonoverlapping(
                    src.add(y * src_bytes_per_row),
                    dst_ptr.add(y * dst_row_bytes),
                    dst_row_bytes,
                );
            }
        }
        bgra.set_len(total_bytes);

        Some(Frame(FrameInner::Bgra {
            bgra,
            bgra_stride: dst_row_bytes,
        }))
    }

    #[inline]
    pub fn inner(&self) -> &[u8] {
        match &self.0 {
            FrameInner::IOSurface { inner, .. } => inner,
            FrameInner::Bgra { bgra, .. } => bgra,
        }
    }

    pub fn stride(&self) -> usize {
        match &self.0 {
            FrameInner::IOSurface { bgra_stride, .. } => *bgra_stride,
            FrameInner::Bgra { bgra_stride, .. } => *bgra_stride,
        }
    }

    pub fn surface_to_bgra(&mut self, h: usize) {
        if let FrameInner::IOSurface {
            surface,
            bgra,
            bgra_stride,
            ..
        } = &mut self.0
        {
            unsafe {
                let plane0 = IOSurfaceGetBaseAddressOfPlane(*surface, 0);
                *bgra_stride = IOSurfaceGetBytesPerRowOfPlane(*surface, 0);
                bgra.resize(*bgra_stride * h, 0);
                std::ptr::copy_nonoverlapping(
                    plane0 as _,
                    bgra.as_mut_ptr(),
                    *bgra_stride * h,
                );
            }
        }
    }
}

impl ops::Deref for Frame {
    type Target = [u8];
    fn deref(&self) -> &[u8] {
        match &self.0 {
            FrameInner::IOSurface { bgra, .. } => bgra,
            FrameInner::Bgra { bgra, .. } => bgra,
        }
    }
}

impl Drop for Frame {
    fn drop(&mut self) {
        if let FrameInner::IOSurface { surface, .. } = &mut self.0 {
            unsafe {
                IOSurfaceUnlock(*surface, SURFACE_LOCK_READ_ONLY, ptr::null_mut());

                IOSurfaceDecrementUseCount(*surface);
                CFRelease(*surface);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn from_sck_bgra_tightly_packed() {
        let src: Vec<u8> = (0u8..32).collect();
        let frame = unsafe { Frame::from_sck_bgra(src.as_ptr(), 4, 2, 16, 4, 2) }.unwrap();
        assert_eq!(frame.stride(), 16);
        assert_eq!(frame.inner(), src.as_slice());
        assert_eq!(&*frame, src.as_slice());
    }

    #[test]
    fn from_sck_bgra_strips_row_padding() {
        // 2x2 image (row = 8 bytes), padded stride = 12 bytes
        let mut src = vec![0xAAu8; 24];
        src[0..8].copy_from_slice(&[1, 2, 3, 4, 5, 6, 7, 8]);
        src[12..20].copy_from_slice(&[9, 10, 11, 12, 13, 14, 15, 16]);
        let frame = unsafe { Frame::from_sck_bgra(src.as_ptr(), 2, 2, 12, 2, 2) }.unwrap();
        assert_eq!(frame.stride(), 8);
        assert_eq!(
            frame.inner(),
            &[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
        );
    }

    #[test]
    fn from_sck_bgra_rejects_invalid_inputs() {
        let buf = vec![0u8; 64];
        unsafe {
            assert!(Frame::from_sck_bgra(ptr::null(), 2, 2, 8, 2, 2).is_none());
            assert!(Frame::from_sck_bgra(buf.as_ptr(), 0, 2, 8, 0, 2).is_none());
            assert!(Frame::from_sck_bgra(buf.as_ptr(), 2, 0, 8, 2, 0).is_none());
            // Dimension mismatch must be rejected (not silently cropped)
            assert!(Frame::from_sck_bgra(buf.as_ptr(), 4, 2, 16, 2, 2).is_none());
            // Stride smaller than width * 4
            assert!(Frame::from_sck_bgra(buf.as_ptr(), 4, 2, 12, 4, 2).is_none());
            // Overflow guard
            assert!(Frame::from_sck_bgra(buf.as_ptr(), usize::MAX, 1, usize::MAX, usize::MAX, 1).is_none());
        }
    }
}
