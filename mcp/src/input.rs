use base::message_proto::{ControlKey, DisplayInfo, KeyEvent, KeyboardMode};
use hbb_common::{
    anyhow::{anyhow, bail},
    protobuf::EnumOrUnknown,
    ResultType,
};

pub const MOUSE_TYPE_MOVE: i32 = 0;
pub const MOUSE_TYPE_DOWN: i32 = 1;
pub const MOUSE_TYPE_UP: i32 = 2;
pub const MOUSE_TYPE_WHEEL: i32 = 3;
pub const MOUSE_BUTTON_LEFT: i32 = 0x01;
pub const MOUSE_BUTTON_RIGHT: i32 = 0x02;
pub const MOUSE_BUTTON_MIDDLE: i32 = 0x04;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ScrollDirection {
    Up,
    Down,
    Left,
    Right,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum KeyAction {
    Down,
    Up,
}

pub fn mouse_mask(event_type: i32, buttons: i32) -> i32 {
    (buttons << 3) | event_type
}

pub fn button_mask(name: &str) -> ResultType<i32> {
    match name.to_ascii_lowercase().as_str() {
        "left" => Ok(MOUSE_BUTTON_LEFT),
        "right" => Ok(MOUSE_BUTTON_RIGHT),
        "middle" => Ok(MOUSE_BUTTON_MIDDLE),
        other => bail!("unknown mouse button: {other}"),
    }
}

pub fn normalized_to_pixels(x: f64, y: f64, d: &DisplayInfo) -> ResultType<(i32, i32)> {
    if !(0.0..=1.0).contains(&x) || !(0.0..=1.0).contains(&y) {
        bail!("coordinate out of range: {x},{y}");
    }
    if d.width <= 0 || d.height <= 0 {
        bail!("display has no resolution");
    }
    // Map 0.0..=1.0 onto the last pixel inside the display, so 1.0 never lands on the
    // first pixel of the adjacent display.
    let px = d.x + (x * (d.width - 1) as f64).round() as i32;
    let py = d.y + (y * (d.height - 1) as f64).round() as i32;
    Ok((px, py))
}

pub fn pixel_to_absolute(x: i32, y: i32, d: &DisplayInfo) -> ResultType<(i32, i32)> {
    if x < 0 || y < 0 || x >= d.width || y >= d.height {
        bail!("coordinate out of range: {x},{y}");
    }
    Ok((d.x + x, d.y + y))
}

pub fn scroll_delta(dir: ScrollDirection, amount: i32) -> ResultType<(i32, i32)> {
    if amount < 1 {
        bail!("scroll amount must be at least 1: {amount}");
    }
    Ok(match dir {
        ScrollDirection::Up => (0, amount),
        ScrollDirection::Down => (0, -amount),
        ScrollDirection::Left => (amount, 0),
        ScrollDirection::Right => (-amount, 0),
    })
}

pub fn named_key(name: &str) -> Option<ControlKey> {
    let key = match name.to_ascii_lowercase().as_str() {
        "ctrl" | "control" => ControlKey::Control,
        "alt" => ControlKey::Alt,
        "shift" => ControlKey::Shift,
        "meta" | "win" | "cmd" | "super" => ControlKey::Meta,
        "enter" | "return" => ControlKey::Return,
        "esc" | "escape" => ControlKey::Escape,
        "tab" => ControlKey::Tab,
        "space" => ControlKey::Space,
        "backspace" => ControlKey::Backspace,
        "delete" | "del" => ControlKey::Delete,
        "insert" => ControlKey::Insert,
        "home" => ControlKey::Home,
        "end" => ControlKey::End,
        "pageup" => ControlKey::PageUp,
        "pagedown" => ControlKey::PageDown,
        "up" => ControlKey::UpArrow,
        "down" => ControlKey::DownArrow,
        "left" => ControlKey::LeftArrow,
        "right" => ControlKey::RightArrow,
        "capslock" => ControlKey::CapsLock,
        "f1" => ControlKey::F1,
        "f2" => ControlKey::F2,
        "f3" => ControlKey::F3,
        "f4" => ControlKey::F4,
        "f5" => ControlKey::F5,
        "f6" => ControlKey::F6,
        "f7" => ControlKey::F7,
        "f8" => ControlKey::F8,
        "f9" => ControlKey::F9,
        "f10" => ControlKey::F10,
        "f11" => ControlKey::F11,
        "f12" => ControlKey::F12,
        "num0" => ControlKey::Numpad0,
        "num1" => ControlKey::Numpad1,
        "num2" => ControlKey::Numpad2,
        "num3" => ControlKey::Numpad3,
        "num4" => ControlKey::Numpad4,
        "num5" => ControlKey::Numpad5,
        "num6" => ControlKey::Numpad6,
        "num7" => ControlKey::Numpad7,
        "num8" => ControlKey::Numpad8,
        "num9" => ControlKey::Numpad9,
        "ctrl_alt_del" => ControlKey::CtrlAltDel,
        "lock_screen" => ControlKey::LockScreen,
        _ => return None,
    };
    Some(key)
}

pub fn key_events_for_name(name: &str, action: KeyAction) -> ResultType<Vec<KeyEvent>> {
    let event = single(name, action == KeyAction::Down, false, &[])?;
    Ok(vec![event])
}

pub fn key_events_for_combo(combo: &str, peer_platform: &str) -> ResultType<Vec<KeyEvent>> {
    let parts: Vec<&str> = combo
        .split('+')
        .map(str::trim)
        .filter(|part| !part.is_empty())
        .collect();
    if parts.is_empty() {
        bail!("empty key combo");
    }
    if is_ctrl_alt_del(&parts) {
        if peer_platform == "Windows" {
            let mut event = KeyEvent::new();
            event.down = true;
            event.set_control_key(ControlKey::CtrlAltDel);
            event.mode = KeyboardMode::Legacy.into();
            return Ok(vec![event]);
        }
        return combo_sequence(&["ctrl", "alt", "delete"]);
    }
    combo_sequence(&parts)
}

fn is_ctrl_alt_del(parts: &[&str]) -> bool {
    let parts: Vec<String> = parts.iter().map(|part| part.to_ascii_lowercase()).collect();
    if parts.iter().any(|part| part == "ctrl_alt_del") {
        return true;
    }
    parts.len() == 3
        && parts[0] == "ctrl"
        && parts[1] == "alt"
        && matches!(parts[2].as_str(), "del" | "delete")
}

fn is_modifier(key: ControlKey) -> bool {
    matches!(
        key,
        ControlKey::Control | ControlKey::Alt | ControlKey::Shift | ControlKey::Meta
    )
}

fn combo_sequence(parts: &[&str]) -> ResultType<Vec<KeyEvent>> {
    let (target, modifier_names) = parts
        .split_last()
        .ok_or_else(|| anyhow!("empty key combo"))?;
    let mut modifiers = Vec::new();
    for name in modifier_names {
        let Some(key) = named_key(name) else {
            bail!("unknown key: {name}");
        };
        if !is_modifier(key) {
            bail!(
                "only modifier keys may precede the final key: {}",
                parts.join("+")
            );
        }
        modifiers.push(key);
    }
    let mut events = Vec::new();
    for (index, key) in modifiers.iter().enumerate() {
        let others: Vec<ControlKey> = modifiers
            .iter()
            .enumerate()
            .filter(|(other, _)| *other != index)
            .map(|(_, key)| *key)
            .collect();
        events.push(control_event(*key, true, false, &others));
    }
    events.push(single(target, false, true, &modifiers)?);
    for (index, key) in modifiers.iter().enumerate().rev() {
        let others: Vec<ControlKey> = modifiers
            .iter()
            .enumerate()
            .filter(|(other, _)| *other != index)
            .map(|(_, key)| *key)
            .collect();
        events.push(control_event(*key, false, false, &others));
    }
    Ok(events)
}

fn single(name: &str, down: bool, press: bool, modifiers: &[ControlKey]) -> ResultType<KeyEvent> {
    if let Some(key) = named_key(name) {
        return Ok(control_event(key, down, press, modifiers));
    }
    let mut chars = name.chars();
    match (chars.next(), chars.next()) {
        (Some(c), None) => Ok(char_event(c, down, press, modifiers)),
        _ => bail!("unknown key: {name}"),
    }
}

fn control_event(key: ControlKey, down: bool, press: bool, modifiers: &[ControlKey]) -> KeyEvent {
    let mut event = KeyEvent::new();
    event.down = down;
    event.press = press;
    event.set_control_key(key);
    event.modifiers = modifiers
        .iter()
        .filter(|modifier| **modifier != key)
        .map(|modifier| EnumOrUnknown::new(*modifier))
        .collect();
    event.mode = KeyboardMode::Legacy.into();
    event
}

fn char_event(c: char, down: bool, press: bool, modifiers: &[ControlKey]) -> KeyEvent {
    let mut event = KeyEvent::new();
    event.down = down;
    event.press = press;
    event.set_chr(c as u32);
    event.modifiers = modifiers
        .iter()
        .map(|modifier| EnumOrUnknown::new(*modifier))
        .collect();
    event.mode = KeyboardMode::Legacy.into();
    event
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::message_proto::{ControlKey, DisplayInfo, KeyboardMode};

    #[test]
    fn mouse_masks_match_protocol() {
        assert_eq!(mouse_mask(MOUSE_TYPE_MOVE, 0), 0);
        assert_eq!(mouse_mask(MOUSE_TYPE_DOWN, MOUSE_BUTTON_LEFT), 9);
        assert_eq!(mouse_mask(MOUSE_TYPE_UP, MOUSE_BUTTON_LEFT), 10);
        assert_eq!(mouse_mask(MOUSE_TYPE_DOWN, MOUSE_BUTTON_RIGHT), 17);
        assert_eq!(mouse_mask(MOUSE_TYPE_UP, MOUSE_BUTTON_RIGHT), 18);
        assert_eq!(mouse_mask(MOUSE_TYPE_DOWN, MOUSE_BUTTON_MIDDLE), 33);
        assert_eq!(mouse_mask(MOUSE_TYPE_UP, MOUSE_BUTTON_MIDDLE), 34);
        assert_eq!(mouse_mask(MOUSE_TYPE_WHEEL, 0), 3);
    }

    #[test]
    fn normalized_coordinates_use_display_origin() {
        let d = DisplayInfo {
            x: 100,
            y: 50,
            width: 1920,
            height: 1080,
            online: true,
            ..Default::default()
        };
        assert_eq!(normalized_to_pixels(0.0, 0.0, &d).unwrap(), (100, 50));
        // 1.0 is the last pixel inside the display, never the first pixel of the next one.
        assert_eq!(normalized_to_pixels(1.0, 1.0, &d).unwrap(), (2019, 1129));
        assert_eq!(normalized_to_pixels(0.5, 0.5, &d).unwrap(), (1060, 590));
        assert!(normalized_to_pixels(-0.1, 0.5, &d).is_err());
        assert!(normalized_to_pixels(0.5, 1.1, &d).is_err());
        assert!(normalized_to_pixels(f64::NAN, 0.5, &d).is_err());
    }

    #[test]
    fn normalized_coordinates_stay_inside_adjacent_displays() {
        let left = DisplayInfo {
            x: 0,
            width: 1920,
            height: 1080,
            online: true,
            ..Default::default()
        };
        let right = DisplayInfo {
            x: 1920,
            width: 1920,
            height: 1080,
            online: true,
            ..Default::default()
        };
        assert_eq!(normalized_to_pixels(1.0, 0.0, &left).unwrap(), (1919, 0));
        assert_eq!(normalized_to_pixels(0.0, 0.0, &right).unwrap(), (1920, 0));
    }

    #[test]
    fn pixel_coordinates_are_relative_to_display_origin() {
        let d = DisplayInfo {
            x: 100,
            y: 50,
            width: 1920,
            height: 1080,
            online: true,
            ..Default::default()
        };
        assert_eq!(pixel_to_absolute(0, 0, &d).unwrap(), (100, 50));
        assert_eq!(pixel_to_absolute(1919, 1079, &d).unwrap(), (2019, 1129));
        assert!(pixel_to_absolute(1920, 0, &d).is_err());
        assert!(pixel_to_absolute(0, -1, &d).is_err());
    }

    #[test]
    fn scroll_direction_matches_official_client() {
        // 官方客户端把滚轮向下（scrollDelta.dy > 0）映射成 y = -1，向右（dx > 0）映射成 x = -1；
        // 被控端再按平台取反。
        assert_eq!(scroll_delta(ScrollDirection::Down, 1).unwrap(), (0, -1));
        assert_eq!(scroll_delta(ScrollDirection::Up, 1).unwrap(), (0, 1));
        assert_eq!(scroll_delta(ScrollDirection::Right, 2).unwrap(), (-2, 0));
        assert_eq!(scroll_delta(ScrollDirection::Left, 2).unwrap(), (2, 0));
        assert!(scroll_delta(ScrollDirection::Down, 0).is_err());
    }

    #[test]
    fn named_keys_map_to_control_keys() {
        assert_eq!(named_key("enter"), Some(ControlKey::Return));
        assert_eq!(named_key("esc"), Some(ControlKey::Escape));
        assert_eq!(named_key("ctrl"), Some(ControlKey::Control));
        assert_eq!(named_key("f12"), Some(ControlKey::F12));
        assert_eq!(named_key("num0"), Some(ControlKey::Numpad0));
        assert_eq!(named_key("ctrl_alt_del"), Some(ControlKey::CtrlAltDel));
        assert_eq!(named_key("nope"), None);
    }

    #[test]
    fn combo_expands_to_down_press_up() {
        let evts = key_events_for_combo("ctrl+c", "Windows").unwrap();
        assert_eq!(evts.len(), 3);
        assert!(evts[0].down && !evts[0].press);
        assert_eq!(evts[0].control_key(), ControlKey::Control);
        assert!(evts[1].press && !evts[1].down);
        assert_eq!(evts[1].chr(), 'c' as u32);
        assert_eq!(evts[1].modifiers, vec![ControlKey::Control.into()]);
        assert!(!evts[2].down && !evts[2].press);
        assert_eq!(evts[2].control_key(), ControlKey::Control);
        assert_eq!(evts[0].mode.enum_value().unwrap(), KeyboardMode::Legacy);
    }

    #[test]
    fn ctrl_alt_del_is_platform_specific() {
        let win = key_events_for_combo("ctrl+alt+del", "Windows").unwrap();
        assert_eq!(win.len(), 1);
        assert!(win[0].down);
        assert_eq!(win[0].control_key(), ControlKey::CtrlAltDel);

        let mac = key_events_for_combo("ctrl+alt+del", "macOS").unwrap();
        assert!(mac
            .iter()
            .any(|e| e.press && e.control_key() == ControlKey::Delete));
        assert!(mac
            .iter()
            .any(|e| e.modifiers.contains(&ControlKey::Alt.into())));
    }

    #[test]
    fn unknown_key_name_is_an_error() {
        assert!(key_events_for_combo("ctrl+nope", "Windows").is_err());
        assert!(key_events_for_name("nope", KeyAction::Down).is_err());
    }
}
