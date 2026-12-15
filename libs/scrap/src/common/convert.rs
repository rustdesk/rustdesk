#![allow(non_camel_case_types)]
#![allow(non_snake_case)]
#![allow(non_upper_case_globals)]
#![allow(improper_ctypes)]
#![allow(dead_code)]

include!(concat!(env!("OUT_DIR"), "/yuv_ffi.rs"));

#[cfg(not(target_os = "ios"))]
use crate::PixelBuffer;
use crate::{generate_call_macro, EncodeYuvFormat, TraitPixelBuffer};
use hbb_common::{anyhow::anyhow, bail, log, ResultType};

generate_call_macro!(call_yuv, false);

#[cfg(not(target_os = "ios"))]
fn checked_mul(a: usize, b: usize, what: &str) -> ResultType<usize> {
    a.checked_mul(b)
        .ok_or_else(|| anyhow!("{what} overflows: {a} * {b}"))
}

#[cfg(not(target_os = "ios"))]
fn align64(x: usize) -> ResultType<usize> {
    x.checked_add(63)
        .map(|x| (x / 64) * 64)
        .ok_or_else(|| anyhow!("aligned size overflows: {x}"))
}

#[cfg(not(target_os = "ios"))]
fn checked_plane_end(offset: usize, stride: usize, rows: usize, what: &str) -> ResultType<usize> {
    let size = checked_mul(stride, rows, what)?;
    offset
        .checked_add(size)
        .ok_or_else(|| anyhow!("{what} end overflows: {offset} + {size}"))
}

#[cfg(not(target_os = "ios"))]
pub fn convert_to_yuv(
    captured: &impl TraitPixelBuffer,
    dst_fmt: EncodeYuvFormat,
    dst: &mut Vec<u8>,
    mid_data: &mut Vec<u8>,
) -> ResultType<()> {
    let src = captured.data();
    let src_stride = captured.stride();
    let src_pixfmt = captured.pixfmt();
    let src_width = captured.width();
    let src_height = captured.height();
    if src_width > dst_fmt.w || src_height > dst_fmt.h {
        bail!(
            "src rect > dst rect: ({src_width}, {src_height}) > ({},{})",
            dst_fmt.w,
            dst_fmt.h
        );
    }
    if src_pixfmt == crate::Pixfmt::BGRA
        || src_pixfmt == crate::Pixfmt::RGBA
        || src_pixfmt == crate::Pixfmt::RGB565LE
    {
        // stride is calculated, not real, so we need to check it
        let src_stride0 = src_stride
            .first()
            .copied()
            .ok_or_else(|| anyhow!("src stride is missing"))?;
        let row_bytes = checked_mul(src_width, src_pixfmt.bytes_per_pixel(), "src row size")?;
        if src_stride0 < row_bytes {
            bail!("src_stride too small: {} < {}", src_stride0, row_bytes);
        }
        let min_src_len = checked_mul(src_stride0, src_height, "src buffer size")?;
        if src.len() < min_src_len {
            bail!(
                "wrong src len, {} < {} * {}",
                src.len(),
                src_stride0,
                src_height
            );
        }
    }
    let unsupported = format!(
        "unsupported pixfmt conversion: {src_pixfmt:?} -> {:?}",
        dst_fmt.pixfmt
    );

    match (src_pixfmt, dst_fmt.pixfmt) {
        (crate::Pixfmt::BGRA, crate::Pixfmt::I420)
        | (crate::Pixfmt::RGBA, crate::Pixfmt::I420)
        | (crate::Pixfmt::RGB565LE, crate::Pixfmt::I420) => {
            let dst_stride_y = dst_fmt.stride[0];
            let dst_stride_uv = dst_fmt.stride[1];
            // waste some memory to ensure memory safety
            let dst_len = checked_mul(dst_fmt.h, dst_stride_y, "dst y plane size")?;
            let dst_len = checked_mul(dst_len, 2, "dst buffer size")?;
            let uv_rows = dst_fmt.h / 2 + dst_fmt.h % 2;
            let u_end = checked_plane_end(dst_fmt.u, dst_stride_uv, uv_rows, "dst u plane")?;
            let v_end = checked_plane_end(dst_fmt.v, dst_stride_uv, uv_rows, "dst v plane")?;
            if u_end > dst_len || v_end > dst_len {
                bail!(
                    "dst buffer too small: {}, u ends at {}, v ends at {}",
                    dst_len,
                    u_end,
                    v_end
                );
            }
            dst.resize(dst_len, 0);
            let dst_y = dst.as_mut_ptr();
            let dst_u = dst[dst_fmt.u..].as_mut_ptr();
            let dst_v = dst[dst_fmt.v..].as_mut_ptr();
            let f = match src_pixfmt {
                crate::Pixfmt::BGRA => ARGBToI420,
                crate::Pixfmt::RGBA => ABGRToI420,
                crate::Pixfmt::RGB565LE => RGB565ToI420,
                _ => bail!(unsupported),
            };
            call_yuv!(f(
                src.as_ptr(),
                src_stride[0] as _,
                dst_y,
                dst_stride_y as _,
                dst_u,
                dst_stride_uv as _,
                dst_v,
                dst_stride_uv as _,
                src_width as _,
                src_height as _,
            ));
        }
        (crate::Pixfmt::BGRA, crate::Pixfmt::NV12)
        | (crate::Pixfmt::RGBA, crate::Pixfmt::NV12)
        | (crate::Pixfmt::RGB565LE, crate::Pixfmt::NV12) => {
            let dst_stride_y = dst_fmt.stride[0];
            let dst_stride_uv = dst_fmt.stride[1];
            let aligned_h = align64(dst_fmt.h)?;
            let aligned_row = align64(dst_stride_y)?
                .checked_add(align64(dst_stride_uv / 2)?)
                .ok_or_else(|| anyhow!("dst row size overflows"))?;
            let dst_len = checked_mul(aligned_h, aligned_row, "dst buffer size")?;
            let uv_rows = dst_fmt.h / 2 + dst_fmt.h % 2;
            let u_end = checked_plane_end(dst_fmt.u, dst_stride_uv, uv_rows, "dst uv plane")?;
            if u_end > dst_len {
                bail!("dst buffer too small: {}, uv ends at {}", dst_len, u_end);
            }
            dst.resize(dst_len, 0);
            let dst_y = dst.as_mut_ptr();
            let dst_uv = dst[dst_fmt.u..].as_mut_ptr();
            let (input, input_stride) = match src_pixfmt {
                crate::Pixfmt::BGRA => (src.as_ptr(), src_stride[0]),
                crate::Pixfmt::RGBA => (src.as_ptr(), src_stride[0]),
                crate::Pixfmt::RGB565LE => {
                    let mid_stride = checked_mul(src_width, 4, "mid buffer stride")?;
                    let mid_len = checked_mul(mid_stride, src_height, "mid buffer size")?;
                    mid_data.resize(mid_len, 0);
                    call_yuv!(RGB565ToARGB(
                        src.as_ptr(),
                        src_stride[0] as _,
                        mid_data.as_mut_ptr(),
                        mid_stride as _,
                        src_width as _,
                        src_height as _,
                    ));
                    (mid_data.as_ptr(), mid_stride)
                }
                _ => bail!(unsupported),
            };
            let f = match src_pixfmt {
                crate::Pixfmt::BGRA => ARGBToNV12,
                crate::Pixfmt::RGBA => ABGRToNV12,
                crate::Pixfmt::RGB565LE => ARGBToNV12,
                _ => bail!(unsupported),
            };
            call_yuv!(f(
                input,
                input_stride as _,
                dst_y,
                dst_stride_y as _,
                dst_uv,
                dst_stride_uv as _,
                src_width as _,
                src_height as _,
            ));
        }
        (crate::Pixfmt::BGRA, crate::Pixfmt::I444)
        | (crate::Pixfmt::RGBA, crate::Pixfmt::I444)
        | (crate::Pixfmt::RGB565LE, crate::Pixfmt::I444) => {
            let dst_stride_y = dst_fmt.stride[0];
            let dst_stride_u = dst_fmt.stride[1];
            let dst_stride_v = dst_fmt.stride[2];
            let aligned_h = align64(dst_fmt.h)?;
            let aligned_row = align64(dst_stride_y)?
                .checked_add(align64(dst_stride_u)?)
                .ok_or_else(|| anyhow!("dst row size overflows"))?;
            let aligned_row = aligned_row
                .checked_add(align64(dst_stride_v)?)
                .ok_or_else(|| anyhow!("dst row size overflows"))?;
            let dst_len = checked_mul(aligned_h, aligned_row, "dst buffer size")?;
            let u_end = checked_plane_end(dst_fmt.u, dst_stride_u, dst_fmt.h, "dst u plane")?;
            let v_end = checked_plane_end(dst_fmt.v, dst_stride_v, dst_fmt.h, "dst v plane")?;
            if u_end > dst_len || v_end > dst_len {
                bail!(
                    "dst buffer too small: {}, u ends at {}, v ends at {}",
                    dst_len,
                    u_end,
                    v_end
                );
            }
            dst.resize(dst_len, 0);
            let dst_y = dst.as_mut_ptr();
            let dst_u = dst[dst_fmt.u..].as_mut_ptr();
            let dst_v = dst[dst_fmt.v..].as_mut_ptr();
            let (input, input_stride) = match src_pixfmt {
                crate::Pixfmt::BGRA => (src.as_ptr(), src_stride[0]),
                crate::Pixfmt::RGBA => {
                    mid_data.resize(src.len(), 0);
                    call_yuv!(ABGRToARGB(
                        src.as_ptr(),
                        src_stride[0] as _,
                        mid_data.as_mut_ptr(),
                        src_stride[0] as _,
                        src_width as _,
                        src_height as _,
                    ));
                    (mid_data.as_ptr(), src_stride[0])
                }
                crate::Pixfmt::RGB565LE => {
                    let mid_stride = checked_mul(src_width, 4, "mid buffer stride")?;
                    let mid_len = checked_mul(mid_stride, src_height, "mid buffer size")?;
                    mid_data.resize(mid_len, 0);
                    call_yuv!(RGB565ToARGB(
                        src.as_ptr(),
                        src_stride[0] as _,
                        mid_data.as_mut_ptr(),
                        mid_stride as _,
                        src_width as _,
                        src_height as _,
                    ));
                    (mid_data.as_ptr(), mid_stride)
                }
                _ => bail!(unsupported),
            };

            call_yuv!(ARGBToI444(
                input,
                input_stride as _,
                dst_y,
                dst_stride_y as _,
                dst_u,
                dst_stride_u as _,
                dst_v,
                dst_stride_v as _,
                src_width as _,
                src_height as _,
            ));
        }
        _ => {
            bail!(unsupported);
        }
    }
    Ok(())
}

#[cfg(not(target_os = "ios"))]
pub fn convert(captured: &PixelBuffer, pixfmt: crate::Pixfmt, dst: &mut Vec<u8>) -> ResultType<()> {
    if captured.pixfmt() == pixfmt {
        dst.extend_from_slice(captured.data());
        return Ok(());
    }

    let src = captured.data();
    let src_stride = captured.stride();
    let src_pixfmt = captured.pixfmt();
    let src_width = captured.width();
    let src_height = captured.height();

    let unsupported = format!(
        "unsupported pixfmt conversion: {src_pixfmt:?} -> {:?}",
        pixfmt
    );

    match (src_pixfmt, pixfmt) {
        (crate::Pixfmt::BGRA, crate::Pixfmt::RGBA) | (crate::Pixfmt::RGBA, crate::Pixfmt::BGRA) => {
            dst.resize(src.len(), 0);
            call_yuv!(ABGRToARGB(
                src.as_ptr(),
                src_stride[0] as _,
                dst.as_mut_ptr(),
                src_stride[0] as _,
                src_width as _,
                src_height as _,
            ));
        }
        _ => {
            bail!(unsupported);
        }
    }
    Ok(())
}

#[cfg(all(test, not(target_os = "ios")))]
mod tests {
    use super::*;

    struct MockPixelBuffer<'a> {
        data: &'a [u8],
        pixfmt: crate::Pixfmt,
        width: usize,
        height: usize,
        stride: usize,
    }

    impl<'a> TraitPixelBuffer for MockPixelBuffer<'a> {
        fn data(&self) -> &[u8] {
            self.data
        }

        fn width(&self) -> usize {
            self.width
        }

        fn height(&self) -> usize {
            self.height
        }

        fn stride(&self) -> Vec<usize> {
            vec![self.stride]
        }

        fn pixfmt(&self) -> crate::Pixfmt {
            self.pixfmt
        }
    }

    fn i420_fmt(w: usize, h: usize, stride_y: usize, stride_uv: usize) -> EncodeYuvFormat {
        EncodeYuvFormat {
            pixfmt: crate::Pixfmt::I420,
            w,
            h,
            stride: vec![stride_y, stride_uv, stride_uv],
            u: stride_y * h,
            v: stride_y * h + stride_uv * (h / 2 + h % 2),
        }
    }

    #[test]
    fn rejects_src_row_size_overflow() {
        let data = [0u8; 16];
        let buf = MockPixelBuffer {
            data: &data,
            pixfmt: crate::Pixfmt::BGRA,
            width: usize::MAX / 4 + 1,
            height: 1,
            stride: 16,
        };
        let mut dst = Vec::new();
        let mut mid = Vec::new();
        let err =
            convert_to_yuv(&buf, i420_fmt(usize::MAX, 1, 64, 32), &mut dst, &mut mid).unwrap_err();
        assert!(err.to_string().contains("overflows"), "{err}");
    }

    #[test]
    fn rejects_src_buffer_size_overflow() {
        let data = [0u8; 16];
        let buf = MockPixelBuffer {
            data: &data,
            pixfmt: crate::Pixfmt::BGRA,
            width: 8,
            height: 4,
            stride: 1usize << 62,
        };
        let mut dst = Vec::new();
        let mut mid = Vec::new();
        let err = convert_to_yuv(&buf, i420_fmt(8, 4, 64, 32), &mut dst, &mut mid).unwrap_err();
        assert!(err.to_string().contains("overflows"), "{err}");
    }

    #[test]
    fn rejects_dst_buffer_size_overflow() {
        let data = [0u8; 128];
        let buf = MockPixelBuffer {
            data: &data,
            pixfmt: crate::Pixfmt::RGBA,
            width: 8,
            height: 4,
            stride: 32,
        };
        let mut dst = Vec::new();
        let mut mid = Vec::new();
        let fmt = EncodeYuvFormat {
            pixfmt: crate::Pixfmt::I420,
            w: 8,
            h: 4,
            stride: vec![usize::MAX / 4, 32, 32],
            u: 0,
            v: 0,
        };
        let err = convert_to_yuv(&buf, fmt, &mut dst, &mut mid).unwrap_err();
        assert!(err.to_string().contains("overflows"), "{err}");
    }

    #[test]
    fn rejects_dst_plane_past_buffer() {
        let data = [0u8; 64];
        let buf = MockPixelBuffer {
            data: &data,
            pixfmt: crate::Pixfmt::RGBA,
            width: 4,
            height: 4,
            stride: 16,
        };
        let mut dst = Vec::new();
        let mut mid = Vec::new();
        let mut fmt = i420_fmt(4, 4, 64, 32);
        fmt.u = 64 * 4 * 2;
        let err = convert_to_yuv(&buf, fmt, &mut dst, &mut mid).unwrap_err();
        assert!(err.to_string().contains("dst buffer too small"), "{err}");
    }

    #[test]
    fn rejects_aligned_dst_size_overflow() {
        let data = [0u8; 32];
        let buf = MockPixelBuffer {
            data: &data,
            pixfmt: crate::Pixfmt::RGBA,
            width: 8,
            height: 1,
            stride: 32,
        };
        let mut dst = Vec::new();
        let mut mid = Vec::new();
        let fmt = EncodeYuvFormat {
            pixfmt: crate::Pixfmt::NV12,
            w: 8,
            h: usize::MAX - 10,
            stride: vec![64, 64, 64],
            u: 0,
            v: 0,
        };
        let err = convert_to_yuv(&buf, fmt, &mut dst, &mut mid).unwrap_err();
        assert!(err.to_string().contains("overflows"), "{err}");
    }

    #[test]
    fn converts_valid_frame() {
        let data = [0u8; 64];
        let buf = MockPixelBuffer {
            data: &data,
            pixfmt: crate::Pixfmt::RGBA,
            width: 4,
            height: 4,
            stride: 16,
        };
        let mut dst = Vec::new();
        let mut mid = Vec::new();
        let fmt = i420_fmt(4, 4, 32, 16);
        convert_to_yuv(&buf, fmt, &mut dst, &mut mid).unwrap();
        assert_eq!(dst.len(), 4 * 32 * 2);
    }
}
