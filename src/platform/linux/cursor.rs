use hbb_common::{anyhow::Context, bail, log, ResultType};
use std::{
    cell::{Cell, RefCell},
    time::{Duration, Instant},
};
use x11rb::{
    protocol::xproto::{Atom, ConnectionExt, GetPropertyReply},
    rust_connection::RustConnection,
    NONE,
};

mod xsettings;

const X11_SETTINGS_REFRESH_INTERVAL: Duration = Duration::from_millis(250);

struct X11Settings {
    connection: RustConnection,
    selection: Atom,
    property: Atom,
}

thread_local! {
    static SETTINGS: RefCell<Option<X11Settings>> = const { RefCell::new(None) };
    static X11_SCALE: Cell<Option<f64>> = const { Cell::new(Some(0.0)) };
    static X11_SCALE_LAST_CHECK: Cell<Option<Instant>> = const { Cell::new(None) };
}

pub(super) fn cache_id(id: u64, scale: f64) -> u64 {
    if scale == 0.0 {
        return id;
    }
    crate::cursor_cache_id((id, scale.to_bits()))
}

pub(super) fn x11_cursor_id(id: u64) -> u64 {
    if X11_SCALE_LAST_CHECK
        .get()
        .is_some_and(|checked| checked.elapsed() < X11_SETTINGS_REFRESH_INTERVAL)
    {
        return cache_id(id, x11_cursor_scale());
    }
    X11_SCALE_LAST_CHECK.set(Some(Instant::now()));
    match x11_scale() {
        Ok(scale) => X11_SCALE.set(Some(scale)),
        Err(err) => {
            // XSETTINGS is optional; warn once per failure streak without
            // turning valid XFixes cursor updates into service errors.
            if X11_SCALE.replace(None).is_some() {
                log::warn!("Failed to read XSETTINGS cursor density; using unknown density: {err}");
            }
        }
    }
    cache_id(id, x11_cursor_scale())
}

pub(super) fn x11_cursor_scale() -> f64 {
    // The cursor service reads the ID and bitmap on the same thread. Reuse
    // that poll's density even if the settings manager changes between them.
    X11_SCALE.get().unwrap_or(0.0)
}

pub(super) fn x11_scale() -> ResultType<f64> {
    if !super::is_x11() {
        return Ok(0.0);
    }
    SETTINGS.with(|settings| {
        let mut state = settings.try_borrow_mut()?;
        if state.is_none() {
            let (connection, screen) = x11rb::connect(None)?;
            let selection =
                connection.intern_atom(false, format!("_XSETTINGS_S{screen}").as_bytes())?;
            let property = connection.intern_atom(false, b"_XSETTINGS_SETTINGS")?;
            let selection = selection.reply()?.atom;
            let property = property.reply()?.atom;
            *state = Some(X11Settings {
                connection,
                selection,
                property,
            });
        }
        let settings = state.as_ref().context("Missing XSETTINGS connection")?;
        let result = read_settings(settings);
        if result.is_err() {
            *state = None;
        }
        result
    })
}

fn read_settings(settings: &X11Settings) -> ResultType<f64> {
    let connection = &settings.connection;
    let owner = connection
        .get_selection_owner(settings.selection)?
        .reply()?
        .owner;
    if owner == NONE {
        return Ok(0.0);
    }
    let property = settings.property;
    let reply = connection
        .get_property(false, owner, property, property, 0, u32::MAX)?
        .reply()?;
    property_scale(&reply)
}

fn property_scale(reply: &GetPropertyReply) -> ResultType<f64> {
    if reply.type_ == NONE {
        return Ok(0.0);
    }
    if reply.format != 8 || reply.bytes_after != 0 {
        bail!("Incomplete XSETTINGS property");
    }
    // Xft/DPI includes text scaling; it is not the cursor's pixel density.
    // Zero explicitly keeps the existing policy on desktops without a window scale.
    Ok(xsettings::scale(&reply.value)?.unwrap_or(0.0))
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
    fn unpublished_xsettings_property_has_unknown_density() {
        assert_eq!(property_scale(&GetPropertyReply::default()).unwrap(), 0.0);
    }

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
