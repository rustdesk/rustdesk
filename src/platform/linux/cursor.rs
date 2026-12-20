#[cfg(feature = "drm")]
use hbb_common::{bail, ResultType};

pub(super) fn cache_id(id: u64, scale: f64) -> u64 {
    if scale == 0.0 {
        return id;
    }
    crate::cursor_cache_id((id, scale.to_bits()))
}

#[cfg(feature = "drm")]
pub(super) fn drm_snapshot<T>(
    f: impl Fn(&crate::server::drm_capturer::DrmCursorData) -> T,
) -> ResultType<Option<(T, f64)>> {
    let Some((cursor, display)) = crate::server::drm_capturer::drm_cursor_snapshot(f) else {
        return Ok(None);
    };
    // A hidden cursor or an unavailable display probe has no density metadata.
    let scale = match display {
        Some(display) => wayland_scale(&display)?,
        None => 0.0,
    };
    Ok(Some((cursor, scale)))
}

#[cfg(feature = "drm")]
fn wayland_scale(display: &base::platform::linux::WaylandDisplayInfo) -> ResultType<f64> {
    // Missing logical geometry means unknown density, as with older senders.
    let Some((logical_width, logical_height)) = display.logical_size else {
        return Ok(0.0);
    };
    if logical_width <= 0 || logical_height <= 0 || display.width <= 0 || display.height <= 0 {
        bail!("Invalid Wayland cursor display dimensions");
    }
    // Logical geometry is already rotated; the physical mode dimensions are not.
    let width = if matches!(display.transform, 90 | 270) {
        display.height
    } else {
        display.width
    };
    let scale = f64::from(width) / f64::from(logical_width);
    // Mutter can report physical desktop coordinates even at 2x/3x output scale.
    // Keep geometry-derived fractional densities for logically scaled desktops.
    Ok(if scale == 1.0 && display.scale_factor > 1 {
        f64::from(display.scale_factor)
    } else {
        scale
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cursor_cache_ids_fit_legacy_web_numbers() {
        for cursor in [1, 123, u64::MAX] {
            assert_eq!(cache_id(cursor, 0.0), cursor);
            for scale in [1.0, 1.25, 2.0] {
                assert!((1..=9_007_199_254_740_991).contains(&cache_id(cursor, scale)));
            }
        }
    }
}
