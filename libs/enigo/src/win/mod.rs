mod win_impl;

pub mod keycodes;
pub use self::win_impl::{
    keyboard_extra_info, set_keyboard_extra_info, Enigo, ENIGO_INPUT_EXTRA_VALUE,
};
