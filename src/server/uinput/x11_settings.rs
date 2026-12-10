use hbb_common::x11::{xinput2, xlib};

const PROPERTY_FORMAT: i32 = 8;
// X11 property lengths are in 32-bit units. Natural scrolling uses one byte.
const PROPERTY_LENGTH: std::os::raw::c_long = 1;
const NATURAL_SCROLL_PROPERTY: &[u8] = b"libinput Natural Scrolling Enabled\0";
const NATURAL_SCROLL_DISABLED: u8 = 0;
const NATURAL_SCROLL_ENABLED: u8 = 1;

pub(super) unsafe fn disable_natural_scrolling(
    display: *mut xlib::Display,
    device_id: i32,
) -> bool {
    let atom = xlib::XInternAtom(display, NATURAL_SCROLL_PROPERTY.as_ptr().cast(), xlib::True);
    if atom == 0 {
        return false;
    }
    match natural_scrolling(display, device_id, atom) {
        Some(NATURAL_SCROLL_DISABLED) => return true,
        Some(NATURAL_SCROLL_ENABLED) => {}
        _ => return false,
    }
    // The controller already chooses the scroll direction. Normalize only our virtual device.
    let mut value = [NATURAL_SCROLL_DISABLED];
    xinput2::XIChangeProperty(
        display,
        device_id,
        atom,
        xlib::XA_INTEGER,
        PROPERTY_FORMAT,
        xlib::PropModeReplace,
        value.as_mut_ptr(),
        value.len() as std::os::raw::c_int,
    );
    // XIChangeProperty has no status result; read back the effective driver property.
    let disabled = natural_scrolling(display, device_id, atom) == Some(NATURAL_SCROLL_DISABLED);
    if disabled {
        hbb_common::log::info!("Disabled natural scrolling on RustDesk X11 device {device_id}");
    } else {
        hbb_common::log::error!(
            "Failed to disable natural scrolling on RustDesk X11 device {device_id}"
        );
    }
    disabled
}

unsafe fn natural_scrolling(
    display: *mut xlib::Display,
    device_id: i32,
    atom: xlib::Atom,
) -> Option<u8> {
    let (mut actual_type, mut format, mut items, mut remaining) = (0, 0, 0, 0);
    let mut data = std::ptr::null_mut();
    let status = xinput2::XIGetProperty(
        display,
        device_id,
        atom,
        0,
        PROPERTY_LENGTH,
        xlib::False,
        xlib::XA_INTEGER,
        &mut actual_type,
        &mut format,
        &mut items,
        &mut remaining,
        &mut data,
    );
    let value = (status == i32::from(xlib::Success)
        && actual_type == xlib::XA_INTEGER
        && format == PROPERTY_FORMAT
        && items == 1
        && remaining == 0
        && !data.is_null())
    .then(|| *data);
    if !data.is_null() {
        xlib::XFree(data.cast());
    }
    value
}
