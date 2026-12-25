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
        if src.is_null() || src_width == 0 || src_height == 0 || dst_width == 0 || dst_height == 0 {
            return None;
        }
        let src_row_bytes = src_width.checked_mul(4)?;
        if src_bytes_per_row < src_row_bytes {
            return None;
        }
        let dst_row_bytes = dst_width.checked_mul(4)?;
        let total_bytes = dst_row_bytes.checked_mul(dst_height)?;
        let mut bgra = vec![0u8; total_bytes];

        if src_width == dst_width && src_height == dst_height && src_bytes_per_row == dst_row_bytes {
            ptr::copy_nonoverlapping(src, bgra.as_mut_ptr(), total_bytes);
        } else {
            let copy_rows = src_height.min(dst_height);
            let copy_row_bytes = src_row_bytes.min(dst_row_bytes);
            for y in 0..copy_rows {
                ptr::copy_nonoverlapping(
                    src.add(y * src_bytes_per_row),
                    bgra.as_mut_ptr().add(y * dst_row_bytes),
                    copy_row_bytes,
                );
            }
        }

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
