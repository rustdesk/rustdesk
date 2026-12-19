use super::{keysyms, source::Source, xkb, State, XkbKeymap, XKB_KEYCODE_OFFSET};
use base::message_proto::{ControlKey, KeyEvent};
use hbb_common::{libloading::Library, ResultType};
use std::{
    ffi::{c_char, c_int},
    time::Duration,
};

pub(in crate::server) fn filter_ios_numlock(event: &mut KeyEvent) {
    let numlock = ControlKey::NumLock.into();
    if !event.modifiers.contains(&numlock) || !crate::server::input_service::wayland_use_uinput() {
        return;
    }

    // A layout can change mid-session. The text-input cache skips mapped keys.
    match Source::read().and_then(|source| supports_numlock(&source)) {
        Ok(true) => return,
        Ok(false) => hbb_common::log::trace!("XKB repurposes NumLock or its indicator"),
        Err(error) => hbb_common::throttled_log!(
            Duration::from_secs(5),
            warn,
            "Cannot verify XKB NumLock, preserving previous iOS keypad behavior: {}",
            error
        ),
    }
    event.modifiers.retain(|modifier| *modifier != numlock);
}

fn supports_numlock(source: &Source) -> ResultType<bool> {
    let map = XkbKeymap::open(source)?;
    let mut state = State::new(&map)?;
    let key = evdev::Key::KEY_NUMLOCK.code() + XKB_KEYCODE_OFFSET;
    if state.symbol(key) != keysyms::Num_Lock {
        return Ok(false);
    }

    // xkbcommon-dl exposes the LED name but not the named LED query.
    type LedActive = unsafe extern "C" fn(*mut xkb::xkb_state, *const c_char) -> c_int;
    let library = unsafe { Library::new("libxkbcommon.so.0")? };
    let active = unsafe { library.get::<LedActive>(b"xkb_state_led_name_is_active\0")? };
    let led = |state: &State<'_>| unsafe {
        active(state.state.as_ptr(), xkb::XKB_LED_NAME_NUM.as_ptr().cast())
    };

    // Probe the isolated XKB state only. grp_led:num tracks the group instead.
    if led(&state) != 0 {
        return Ok(false);
    }
    for expected in [1, 0] {
        state.update_key(key, xkb::xkb_key_direction::XKB_KEY_DOWN);
        state.update_key(key, xkb::xkb_key_direction::XKB_KEY_UP);
        if led(&state) != expected {
            return Ok(false);
        }
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::super::source::Names;
    use super::*;
    use std::ffi::CString;

    #[test]
    fn ios_numlock_requires_the_physical_key_and_its_indicator() -> ResultType<()> {
        for (layout, variant, options, expected) in [
            ("us", "", "", true),
            ("de", "", "", true),
            ("us", "", "grp_led:num", false),
            ("de", "neo", "", false),
        ] {
            let source = Source::Gnome(Names {
                model: CString::new("pc105")?,
                layout: CString::new(layout)?,
                variant: CString::new(variant)?,
                options: CString::new(options)?,
            });
            assert_eq!(
                supports_numlock(&source)?,
                expected,
                "{layout} {variant} {options}"
            );
        }
        Ok(())
    }
}
