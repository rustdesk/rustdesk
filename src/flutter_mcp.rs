//! Native state behind the MCP server that runs in the Flutter main window.

use crate::{
    client::{Data, Interface, Key, KEY_MAP},
    flutter_ffi::SessionID,
    input::{
        MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_TYPE_DOWN, MOUSE_TYPE_MASK, MOUSE_TYPE_UP,
    },
    keyboard::client::legacy_modifiers,
};
use base::message_proto::{
    Clipboard, ClipboardFormat, ControlKey, KeyEvent, KeyboardMode, Message, MouseEvent,
    ScreenshotResponse,
};
use std::{
    collections::{HashSet, VecDeque},
    fs::OpenOptions,
    io::Write,
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex, OnceLock, RwLock,
    },
};

// Results nobody collects, e.g. after a timeout, are dropped oldest first.
const MAX_SCREENSHOTS: usize = 4;
// A request's sid carries the session UUID and a request UUID, and the peer
// echoes it.
const MCP_REQUEST_SEPARATOR: char = '#';

static ENABLED: AtomicBool = AtomicBool::new(false);

/// Whether the MCP server was started in this process. The hooks in existing
/// session code check this first, so with the server off each path is the one
/// it was before, at the cost of this load. The one that does not is the
/// record of whether a connection is verified, in `set_connection_type`.
pub fn enabled() -> bool {
    ENABLED.load(Ordering::Relaxed)
}

pub(crate) fn set_enabled(on: bool) {
    ENABLED.store(
        on && !hbb_common::config::is_incoming_only(),
        Ordering::Relaxed,
    );
}

lazy_static::lazy_static! {
    static ref SCREENSHOTS: Mutex<VecDeque<ScreenshotResponse>> = Default::default();
}

#[derive(Default)]
pub struct ConnectionInput {
    /// Made on first use: none is made while the server is off.
    id: OnceLock<SessionID>,
    pub(crate) creator_session: OnceLock<SessionID>,
    owner: RwLock<InputOwner>,
    /// Keys the human holds through the legacy key API, which reports names
    /// instead of forwarded events. Recorded under the same gate as the send,
    /// so a handoff can release them before the agent takes over.
    human_keys: Mutex<HashSet<String>>,
    /// The current native connection did not verify the peer's identity.
    /// Written and read under `owner`.
    unverified: AtomicBool,
}

impl ConnectionInput {
    pub fn id(&self) -> SessionID {
        *self.id.get_or_init(SessionID::new_v4)
    }
}

/// Agent input names the remote key it wants, so the local Control/Command swap
/// preference must not rewrite it. Human input keeps going through
/// `Session::input_key`, which applies the preference.
fn send_agent_key(
    session: &crate::flutter::FlutterSession,
    name: &str,
    down: bool,
    press: bool,
    alt: bool,
    ctrl: bool,
    shift: bool,
    command: bool,
) {
    let chars: Vec<char> = name.chars().collect();
    let key = if chars.len() == 1 {
        Key::_Raw(chars[0] as _)
    } else if let Some(key) = KEY_MAP.get(name) {
        key.clone()
    } else {
        return;
    };
    let mut key_event = KeyEvent::new();
    match key {
        Key::Chr(chr) => key_event.set_chr(chr),
        Key::ControlKey(control_key) => key_event.set_control_key(control_key),
        Key::_Raw(raw) => key_event.set_chr(raw),
    }
    if press {
        key_event.press = true;
    } else if down {
        key_event.down = true;
    }
    legacy_modifiers(&mut key_event, alt, ctrl, shift, command);
    key_event.mode = KeyboardMode::Legacy.into();
    let mut msg_out = Message::new();
    msg_out.set_key_event(key_event);
    session.send(Data::Message(msg_out));
}

#[derive(Default)]
struct InputOwner {
    grant_id: String,
    human_epoch: u64,
    human_buttons: i32,
    agent_buttons: i32,
    agent_keys: HashSet<String>,
    human_pan: Option<(i32, i32)>,
}

impl InputOwner {
    fn reset(&mut self) {
        // A password queued before a grant must stay cancelled even if the human takes over again.
        *self = Self {
            human_epoch: self.human_epoch.wrapping_add(1),
            ..Self::default()
        };
    }

    fn accepts(&self, grant_id: Option<&str>) -> bool {
        match grant_id {
            Some(id) => !id.is_empty() && self.grant_id == id,
            None => self.grant_id.is_empty(),
        }
    }

    fn grant(&mut self, grant_id: String, release: impl FnOnce(i32, Option<(i32, i32)>)) {
        release(
            std::mem::take(&mut self.human_buttons),
            self.human_pan.take(),
        );
        self.grant_id = grant_id;
    }

    fn mouse(&mut self, grant_id: Option<&str>, mask: i32, send: impl FnOnce()) -> bool {
        if !self.accepts(grant_id) {
            return false;
        }
        let buttons = if grant_id.is_none() {
            &mut self.human_buttons
        } else {
            &mut self.agent_buttons
        };
        match mask & MOUSE_TYPE_MASK {
            MOUSE_TYPE_DOWN => *buttons |= mask >> 3,
            MOUSE_TYPE_UP => *buttons &= !(mask >> 3),
            _ => {}
        }
        send();
        true
    }

    fn release_agent(&mut self, session: &crate::flutter::FlutterSession) {
        let buttons = std::mem::take(&mut self.agent_buttons);
        for button in [1, 2, 4, 8, 16] {
            if buttons & button != 0 {
                crate::client::send_mouse(
                    (button << 3) | MOUSE_TYPE_UP,
                    0,
                    0,
                    false,
                    false,
                    false,
                    false,
                    &**session,
                );
            }
        }
        for key in self.agent_keys.drain() {
            send_agent_key(session, &key, false, false, false, false, false, false);
        }
    }

    fn pointer(&mut self, msg: &str, send: impl FnOnce()) {
        if !self.accepts(None) {
            return;
        }
        if let Ok(value) = serde_json::from_str::<serde_json::Value>(msg) {
            if value["k"] == "touch" {
                let event = &value["v"];
                match event["t"].as_str() {
                    Some("pan_start") => {
                        if let (Some(x), Some(y)) =
                            (event["v"]["x"].as_i64(), event["v"]["y"].as_i64())
                        {
                            self.human_pan = Some((x as _, y as _));
                        }
                    }
                    Some("pan_end") => self.human_pan = None,
                    _ => {}
                }
            }
        }
        send();
    }
}

pub fn try_set_agent_control(
    session_id: SessionID,
    connection_id: &str,
    grant_id: String,
    initial: bool,
) -> bool {
    let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) else {
        return false;
    };
    let mcp = &session.ui_handler.mcp;
    if mcp.id().to_string() != connection_id
        || (initial && mcp.creator_session.get() != Some(&session_id))
    {
        return false;
    }
    let mut owner = mcp.owner.write().unwrap();
    if !grant_id.is_empty() && mcp.unverified.load(Ordering::SeqCst) {
        return false;
    }
    // The originating tab may have closed while the grant waited for the owner lock.
    if !crate::flutter::sessions::get_session_by_session_id(&session_id)
        .is_some_and(|current| current.ui_handler.mcp.id() == mcp.id())
    {
        return false;
    }
    owner.release_agent(&session);
    if grant_id.is_empty() {
        owner.reset();
        return true;
    }
    // Human keys held through the legacy key API are not part of the forwarded
    // event tracker, so release them here. The owner lock is held, so no human
    // send can be recorded between the release and the grant below.
    for key in session.ui_handler.mcp.human_keys.lock().unwrap().drain() {
        session.input_key(&key, false, false, false, false, false, false);
    }
    owner.grant(grant_id, |buttons, pan| {
        // Forwarded human keys are tracked for the tab that has focus, and the
        // grant covers the whole connection. Release them through that tab as
        // long as it shares this connection, so a grant that lands on a sibling
        // tab still cleans up what the focused one left down.
        let current_id = crate::flutter::get_cur_session_id();
        if let Some(current) = crate::flutter::sessions::get_session_by_session_id(&current_id) {
            if current.ui_handler.mcp.id() == session.ui_handler.mcp.id() {
                crate::keyboard::release_remote_keys_for_session(&current, current_id);
            }
        }
        let swap = session.get_toggle_option("swap-left-right-mouse".to_owned());
        for button in [1, 2, 4, 8, 16] {
            if buttons & button == 0 {
                continue;
            }
            let button = match (swap, button) {
                (true, MOUSE_BUTTON_LEFT) => MOUSE_BUTTON_RIGHT,
                (true, MOUSE_BUTTON_RIGHT) => MOUSE_BUTTON_LEFT,
                _ => button,
            };
            crate::client::send_mouse(
                (button << 3) | MOUSE_TYPE_UP,
                0,
                0,
                false,
                false,
                false,
                false,
                &*session,
            );
        }
        if let Some((x, y)) = pan {
            session.send_touch_pan_event("pan_end", x, y, false, false, false, false);
        }
    });
    true
}

// Hold the connection itself across cleanup; UI tabs can disappear independently.
pub fn release_input(connection_id: &str, grant_id: &str, revoke: bool) {
    let Some(session) = crate::flutter::sessions::mcp_connection(connection_id) else {
        return;
    };
    let mut owner = session.ui_handler.mcp.owner.write().unwrap();
    if !owner.accepts(Some(grant_id)) {
        return;
    }
    owner.release_agent(&session);
    if revoke {
        owner.reset();
    }
}

/// Agent control is only for connections whose peer identity was verified. A
/// connection that is not, such as a reconnect where TCP fell back to an
/// unsigned key, ends it. Nothing is sent: what the agent held belonged to the
/// previous connection.
pub fn set_connection_verified(mcp: &ConnectionInput, secure: bool) {
    let mut owner = mcp.owner.write().unwrap();
    mcp.unverified.store(!secure, Ordering::SeqCst);
    if !secure && !owner.grant_id.is_empty() {
        owner.reset();
    }
}

pub fn close_connection(session: &crate::flutter::FlutterSession) {
    // Finish in-flight native sends and revoke before the connection queues Close.
    let mut owner = session.ui_handler.mcp.owner.write().unwrap();
    owner.release_agent(session);
    session.ui_handler.mcp.human_keys.lock().unwrap().clear();
    owner.reset();
}

pub fn input_key(
    session_id: SessionID,
    grant_id: &str,
    name: &str,
    down: bool,
    press: bool,
    alt: bool,
    ctrl: bool,
    shift: bool,
    command: bool,
) -> String {
    let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) else {
        return "The session was closed.".into();
    };
    let mut owner = session.ui_handler.mcp.owner.write().unwrap();
    if !owner.accepts(Some(grant_id)) {
        return "Control changed; this input was cancelled.".into();
    }
    if !press
        && session.peer_platform() == "Linux"
        && !matches!(name, "VK_SHIFT" | "VK_CONTROL" | "VK_MENU" | "Meta")
    {
        return "Linux peers do not support holding ordinary keys across calls. Use action press."
            .into();
    }
    // A Windows or macOS peer types a character at `down` and ignores its `up`. Only with a
    // hotkey modifier (Ctrl, Meta, on Windows also Alt) does it hold the key, and then an `up`
    // without one, as every release of what the agent holds sends, leaves the key down for good.
    if !press && (name.chars().count() == 1 || matches!(KEY_MAP.get(name), Some(Key::Chr(_)))) {
        return "A character key cannot be held across calls. Use action press.".into();
    }
    send_agent_key(&session, name, down, press, alt, ctrl, shift, command);
    if down && !press {
        owner.agent_keys.insert(name.to_owned());
    } else {
        owner.agent_keys.remove(name);
    }
    String::new()
}

pub fn input_string(session_id: SessionID, grant_id: &str, value: &str) -> String {
    let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) else {
        return "The session was closed.".into();
    };
    let owner = session.ui_handler.mcp.owner.read().unwrap();
    if !owner.accepts(Some(grant_id)) {
        return "Control changed; this input was cancelled.".into();
    }
    session.input_string(value);
    String::new()
}

/// Sets the peer's text clipboard for a paste shortcut. Some apps drop the
/// Unicode key events `input_string` produces, e.g. PSReadLine in Windows
/// PowerShell 5.1, but accept pasted text.
pub fn set_clipboard(session_id: SessionID, grant_id: &str, value: &str) -> String {
    let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) else {
        return "The session was closed.".into();
    };
    let owner = session.ui_handler.mcp.owner.read().unwrap();
    if !owner.accepts(Some(grant_id)) {
        return "Control changed; this input was cancelled.".into();
    }
    // Without clipboard sharing the peer ignores the text and the paste would
    // insert whatever its clipboard already holds.
    if !session.is_text_clipboard_required() {
        return "Clipboard sharing is off for this session, here or on the remote side. Use type_text."
            .into();
    }
    let mut msg_out = Message::new();
    msg_out.set_clipboard(Clipboard {
        content: value.as_bytes().to_vec().into(),
        format: ClipboardFormat::Text.into(),
        ..Default::default()
    });
    session.send(Data::Message(msg_out));
    String::new()
}

/// Toolbar actions an agent cannot express as ordinary keys.
pub fn remote_action(session_id: SessionID, grant_id: &str, action: &str) -> String {
    let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) else {
        return "The session was closed.".into();
    };
    let owner = session.ui_handler.mcp.owner.read().unwrap();
    if !owner.accepts(Some(grant_id)) {
        return "Control changed; this input was cancelled.".into();
    }
    if !*session.server_keyboard_enabled.read().unwrap() || session.lc.read().unwrap().view_only.v {
        return "Keyboard input is disabled for this session.".into();
    }
    let lc = session.lc.read().unwrap();
    let Some(pi) = lc.peer_info.as_ref() else {
        return "The session is not ready.".into();
    };
    match action {
        "ctrl_alt_del" => {
            if pi.platform != "Linux" && !(pi.platform == "Windows" && pi.sas_enabled) {
                return "This peer does not support Ctrl+Alt+Del.".into();
            }
            let mut msg = Message::new();
            msg.set_key_event(crate::keyboard::client::event_ctrl_alt_del(&pi.platform));
            drop(lc);
            session.send(Data::Message(msg));
        }
        "lock_screen" => {
            if !matches!(pi.platform.as_str(), "Windows" | "Mac OS" | "Linux") {
                return "This peer does not support locking the screen.".into();
            }
            let mut msg = Message::new();
            msg.set_key_event(crate::keyboard::client::event_lock_screen());
            drop(lc);
            session.send(Data::Message(msg));
        }
        _ => return format!("Unknown action: {action}"),
    }
    String::new()
}

/// Adds a terminal-only connection for `run_command` to the peer of
/// `session_id`. It logs in like that session, so the agent never sees the
/// password. It asks the peer for a service of its own: a terminal service
/// ends when its last connection closes, so joining the human's would end
/// their terminal with the command.
pub fn add_terminal_session(
    session_id: SessionID,
    grant_id: &str,
    terminal_session_id: SessionID,
) -> String {
    let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) else {
        return "The session was closed.".into();
    };
    let (id, peer_relay, conn_token, login_method) = {
        let owner = session.ui_handler.mcp.owner.read().unwrap();
        if !owner.accepts(Some(grant_id)) {
            return "Control changed; the command was cancelled.".into();
        }
        let lc = session.lc.read().unwrap();
        let Some(pi) = lc.peer_info.as_ref() else {
            return "The session is not ready.".into();
        };
        if pi.platform == crate::common::PLATFORM_ANDROID {
            return "Android peers have no terminal.".into();
        }
        if hbb_common::get_version_number(&pi.version) < hbb_common::get_version_number("1.4.1")
        {
            return "Running commands needs RustDesk 1.4.1 or newer on the remote side.".into();
        }
        (
            lc.get_id().to_owned(),
            lc.peer_relay,
            lc.get_conn_token(),
            lc.get_login_method(),
        )
    };
    // Sessions of one peer and type share a connection, so a terminal window
    // to this peer would carry the command and its service.
    let terminals = || {
        crate::flutter::sessions::get_session_count(
            id.clone(),
            hbb_common::rendezvous_proto::ConnType::TERMINAL,
        )
    };
    if terminals() > 0 {
        return "A terminal connection to this peer is open, in a RustDesk terminal window or for another command. Close the window or wait for the command, then try again.".into();
    }
    let terminal = match crate::flutter::session_add(
        &terminal_session_id,
        &id,
        false,
        false,
        false,
        false,
        true,
        "",
        peer_relay,
        String::new(),
        false,
        conn_token,
        login_method,
    ) {
        Ok(terminal) => terminal,
        Err(e) => return e.to_string(),
    };
    if !crate::flutter::sessions::get_session_by_session_id(&terminal_session_id)
        .is_some_and(|current| std::sync::Arc::ptr_eq(&current, &terminal))
        || terminals() != 1
    {
        crate::flutter::sessions::remove_session_by_session_id(&terminal_session_id);
        return "A terminal connection to this peer was opened meanwhile. Try again.".into();
    }
    let mut lc = terminal.lc.write().unwrap();
    lc.mcp_terminal = true;
    lc.is_terminal_admin = false;
    String::new()
}

pub fn with_human_input(session_id: SessionID, send: impl FnOnce()) {
    with_human_session(session_id, |_| send());
}

pub fn with_human_session(
    session_id: SessionID,
    send: impl FnOnce(&crate::flutter::FlutterSession),
) {
    let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) else {
        return;
    };
    let owner = session.ui_handler.mcp.owner.read().unwrap();
    if owner.accepts(None) {
        send(&session);
    }
}

pub fn send_human_key_event(key_event: &KeyEvent) {
    let session_id = crate::flutter::get_cur_session_id();
    with_human_session(session_id, |session| session.send_key_event(key_event));
}

/// The legacy key API sends a named key instead of a forwarded event, so the
/// handoff cannot find the keys it left down in the event tracker. Record them
/// while the human gate is held, so releasing them at the grant cannot race a
/// human key-down.
pub fn with_human_key_input(
    session_id: SessionID,
    name: &str,
    down: bool,
    press: bool,
    send: impl FnOnce(&crate::flutter::FlutterSession),
) {
    let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) else {
        return;
    };
    let owner = session.ui_handler.mcp.owner.read().unwrap();
    if !owner.accepts(None) {
        return;
    }
    if !press {
        let mut keys = session.ui_handler.mcp.human_keys.lock().unwrap();
        if down {
            keys.insert(name.to_owned());
        } else {
            keys.remove(name);
        }
    }
    send(&session);
}

pub fn input_os_password(session_id: SessionID, value: String) {
    let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) else {
        return;
    };
    let epoch = {
        let owner = session.ui_handler.mcp.owner.read().unwrap();
        if !owner.accepts(None) {
            return;
        }
        owner.human_epoch
    };
    std::thread::spawn(move || {
        let human_owner = || {
            let current = crate::flutter::sessions::get_session_by_session_id(&session_id)?;
            if !std::sync::Arc::ptr_eq(&current, &session) {
                return None;
            }
            let owner = session.ui_handler.mcp.owner.read().unwrap();
            (owner.accepts(None) && owner.human_epoch == epoch).then_some(owner)
        };
        let activated = crate::client::activate_os_while(&*session, !value.is_empty(), |send| {
            let Some(_owner) = human_owner() else {
                return false;
            };
            send();
            true
        });
        if !activated || value.is_empty() {
            return;
        }
        std::thread::sleep(crate::client::OS_PASSWORD_PROMPT_DELAY);
        if let Some(_owner) = human_owner() {
            crate::client::_input_os_password(value, false, (*session).clone());
        }
    });
}

pub fn process_human_key_event(keyboard_mode: &str, event: &rdev::Event, lock_modes: Option<i32>) {
    let session_id = crate::flutter::get_cur_session_id();
    if let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) {
        with_human_input(session_id, || {
            crate::keyboard::client::process_event_with_session(
                keyboard_mode,
                event,
                lock_modes,
                &session,
                session_id,
            );
        });
    } else {
        // Leaving the last session still needs to clear local shortcut/modifier state.
        if !crate::keyboard::shortcuts::try_dispatch(
            Some(&session_id),
            event,
            keyboard_mode,
            String::new,
            |_| {},
        ) && !crate::keyboard::is_long_press(event)
        {
            crate::keyboard::event_to_key_events(
                String::new(),
                event,
                crate::keyboard::get_keyboard_mode_enum(keyboard_mode),
                lock_modes,
            );
        }
    }
}

pub fn send_mouse(
    session_id: SessionID,
    grant_id: Option<&str>,
    mask: i32,
    send: impl FnOnce(),
) -> bool {
    let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) else {
        return false;
    };
    let result = session
        .ui_handler
        .mcp
        .owner
        .write()
        .unwrap()
        .mouse(grant_id, mask, send);
    result
}

// MCP modifiers name remote keys and must not use human keyboard preferences.
pub fn send_agent_mouse(
    session: &crate::flutter::FlutterSession,
    mask: i32,
    x: i32,
    y: i32,
    alt: bool,
    ctrl: bool,
    shift: bool,
    command: bool,
) {
    let mut message = Message::new();
    message.set_mouse_event(MouseEvent {
        mask,
        x,
        y,
        modifiers: [
            (alt, ControlKey::Alt),
            (shift, ControlKey::Shift),
            (ctrl, ControlKey::Control),
            (command, ControlKey::Meta),
        ]
        .into_iter()
        .filter_map(|(pressed, key)| pressed.then(|| key.into()))
        .collect(),
        ..Default::default()
    });
    session.send(Data::Message(message));
}

pub fn send_human_pointer(session_id: SessionID, msg: &str, send: impl FnOnce()) {
    if let Some(session) = crate::flutter::sessions::get_session_by_session_id(&session_id) {
        session
            .ui_handler
            .mcp
            .owner
            .write()
            .unwrap()
            .pointer(msg, send);
    }
}

pub fn agent_control_grant(session_id: &SessionID) -> String {
    crate::flutter::sessions::get_session_by_session_id(session_id)
        .map(|s| s.ui_handler.mcp.owner.read().unwrap().grant_id.clone())
        .unwrap_or_default()
}

pub fn screenshot_sid(session_id: &SessionID, request_id: &str) -> String {
    format!("{session_id}{MCP_REQUEST_SEPARATOR}{request_id}")
}

pub fn is_requested_screenshot(response: &ScreenshotResponse) -> bool {
    response.sid.contains(MCP_REQUEST_SEPARATOR)
}

pub fn store_screenshot(response: ScreenshotResponse) {
    let mut screenshots = SCREENSHOTS.lock().unwrap();
    if screenshots.len() >= MAX_SCREENSHOTS {
        screenshots.pop_front();
    }
    screenshots.push_back(response);
}

/// Writes the result for `sid` to `path`. Returns `None` while it has not
/// arrived, otherwise an empty string or the error.
pub fn save_screenshot(sid: &str, path: &str) -> Option<String> {
    let response = {
        let mut screenshots = SCREENSHOTS.lock().unwrap();
        let i = screenshots.iter().position(|r| r.sid == sid)?;
        screenshots.remove(i)?
    };
    if !response.msg.is_empty() {
        return Some(response.msg);
    }
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    Some(
        match options
            .open(path)
            .and_then(|mut f| f.write_all(&response.data))
        {
            Ok(()) => String::new(),
            Err(e) => e.to_string(),
        },
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::Data;
    use base::message_proto::{
        key_event::Union as KeyUnion, message::Union as MessageUnion, ControlKey, KeyEvent,
    };
    use hbb_common::tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver};

    /// Human mouse events read the process-wide local modifier state, which
    /// tests that press local modifiers change.
    static LOCAL_MODIFIERS: Mutex<()> = Mutex::new(());

    /// Stands in for the peer: every outbound message lands here.
    fn capture(session: &crate::flutter::FlutterSession) -> UnboundedReceiver<Data> {
        let (tx, rx) = unbounded_channel();
        *session.sender.write().unwrap() = Some(tx);
        rx
    }

    fn sent_keys(rx: &mut UnboundedReceiver<Data>) -> Vec<KeyEvent> {
        std::iter::from_fn(|| rx.try_recv().ok())
            .filter_map(|data| match data {
                Data::Message(msg) => match msg.union {
                    Some(MessageUnion::KeyEvent(evt)) => Some(evt),
                    _ => None,
                },
                _ => None,
            })
            .collect()
    }

    fn control_key(evt: &KeyEvent) -> Option<ControlKey> {
        match evt.union {
            Some(KeyUnion::ControlKey(ck)) => Some(ck.enum_value_or_default()),
            _ => None,
        }
    }

    fn keys_of(keys: &[KeyEvent]) -> Vec<String> {
        keys.iter()
            .map(|k| format!("{:?} down={} press={}", k.union, k.down, k.press))
            .collect()
    }

    fn session() -> (SessionID, crate::flutter::FlutterSession) {
        // Human input is gated only while the MCP server is on.
        ENABLED.store(true, Ordering::Relaxed);
        let id = SessionID::new_v4();
        let session: crate::flutter::FlutterSession = std::sync::Arc::new(Default::default());
        session.lc.write().unwrap().initialize(
            id.to_string(),
            hbb_common::rendezvous_proto::ConnType::DEFAULT_CONN,
            None,
            false,
            None,
            None,
            None,
            "",
        );
        crate::flutter::sessions::insert_session(
            id,
            hbb_common::rendezvous_proto::ConnType::DEFAULT_CONN,
            session.clone(),
        );
        (id, session)
    }

    fn set_agent_control(session_id: SessionID, grant_id: String) {
        let connection = crate::flutter_ffi::session_mcp_connection_id(session_id).0;
        assert!(try_set_agent_control(
            session_id, &connection, grant_id, false
        ));
    }

    #[test]
    fn initial_control_requires_the_tab_that_created_the_native_connection() {
        let (creator, session) = session();
        let sibling = SessionID::new_v4();
        let connection = session.ui_handler.mcp.id().to_string();
        crate::flutter::sessions::insert_session(
            sibling,
            hbb_common::rendezvous_proto::ConnType::DEFAULT_CONN,
            std::sync::Arc::new(crate::ui_session_interface::Session {
                lc: session.lc.clone(),
                ..Default::default()
            }),
        );
        assert!(!try_set_agent_control(
            sibling, &connection, "other-launch".into(), true
        ));
        assert_eq!(agent_control_grant(&creator), "");
        assert!(try_set_agent_control(
            creator, &connection, "new-launch".into(), true
        ));
        assert_eq!(agent_control_grant(&sibling), "new-launch");
        crate::flutter_ffi::session_close(sibling);
        crate::flutter_ffi::session_close(creator);
    }

    #[test]
    fn grant_waits_for_human_key_submission_and_blocks_later_keys() {
        use std::{sync::mpsc, thread, time::Duration};

        let (session_id, _) = session();
        let (started, received_start) = mpsc::channel();
        let (finish, received_finish) = mpsc::channel();
        let human = thread::spawn(move || {
            with_human_input(session_id, || {
                started.send(()).unwrap();
                received_finish.recv().unwrap();
            });
        });
        received_start.recv_timeout(Duration::from_secs(2)).unwrap();
        let (granted, received_grant) = mpsc::channel();
        let grant = thread::spawn(move || {
            set_agent_control(session_id, "grant".to_owned());
            granted.send(()).unwrap();
        });
        assert!(received_grant
            .recv_timeout(Duration::from_millis(50))
            .is_err());
        finish.send(()).unwrap();
        human.join().unwrap();
        received_grant.recv_timeout(Duration::from_secs(2)).unwrap();
        grant.join().unwrap();

        let mut sent = Vec::new();
        with_human_input(session_id, || sent.push("late human key"));
        assert!(sent.is_empty());
        set_agent_control(session_id, String::new());
        with_human_input(session_id, || sent.push("human key after release"));
        assert_eq!(sent, ["human key after release"]);
        crate::flutter_ffi::session_close(session_id);
    }

    #[test]
    fn human_release_cannot_interrupt_agent_drag() {
        let mut owner = InputOwner::default();
        let mut sent = Vec::new();
        let down = (MOUSE_BUTTON_LEFT << 3) | MOUSE_TYPE_DOWN;
        let up = (MOUSE_BUTTON_LEFT << 3) | MOUSE_TYPE_UP;
        assert!(owner.mouse(None, down, || sent.push("human down")));
        owner.grant("grant".to_owned(), |buttons, pan| {
            assert_eq!(buttons, MOUSE_BUTTON_LEFT);
            assert_eq!(pan, None);
            sent.push("handover up");
        });
        assert!(owner.mouse(Some("grant"), down, || sent.push("agent down")));
        assert!(!owner.mouse(None, up, || sent.push("late human up")));
        assert!(!owner.mouse(None, down, || sent.push("new human down")));
        assert!(!owner.mouse(Some("old"), up, || sent.push("stale agent up")));
        assert!(owner.mouse(Some("grant"), up, || sent.push("agent up")));
        assert_eq!(
            sent,
            ["human down", "handover up", "agent down", "agent up"]
        );
    }

    #[test]
    fn handover_ends_human_pan_and_drops_late_pointer_events() {
        let mut owner = InputOwner::default();
        let mut sent = Vec::new();
        let start = r#"{"k":"touch","v":{"t":"pan_start","v":{"x":30,"y":40}}}"#;
        let end = r#"{"k":"touch","v":{"t":"pan_end","v":{"x":30,"y":40}}}"#;
        owner.pointer(start, || sent.push("pan start"));
        owner.grant("grant".to_owned(), |buttons, pan| {
            assert_eq!(buttons, 0);
            assert_eq!(pan, Some((30, 40)));
            sent.push("pan end before grant");
        });
        owner.pointer(end, || sent.push("late pan end"));
        owner.pointer(r#"{"k":"touch","v":{"t":"scale","v":10}}"#, || {
            sent.push("scale")
        });
        assert_eq!(sent, ["pan start", "pan end before grant"]);
    }

    #[test]
    fn closing_session_clears_agent_control() {
        let (session_id, _) = session();
        set_agent_control(session_id, "grant".to_owned());
        assert_eq!(agent_control_grant(&session_id), "grant");
        crate::flutter_ffi::session_close(session_id);
        assert_eq!(agent_control_grant(&session_id), "");
    }

    #[test]
    fn ownership_reads_follow_revoke_and_regrant_without_window_updates() {
        let (session_id, _) = session();
        set_agent_control(session_id, "old".to_owned());
        let old_notice = agent_control_grant(&session_id);
        set_agent_control(session_id, String::new());
        assert_eq!(agent_control_grant(&session_id), "");
        set_agent_control(session_id, "new".to_owned());
        // A window refresh reads current state, even for an old notification.
        assert_ne!(agent_control_grant(&session_id), old_notice);
        assert_eq!(agent_control_grant(&session_id), "new");
        set_agent_control(session_id, String::new());
        crate::flutter_ffi::session_close(session_id);
    }

    #[test]
    fn sibling_windows_share_control_and_survive_one_window_closing() {
        let (a, connection) = session();
        let b = SessionID::new_v4();
        crate::flutter::sessions::insert_session(
            b,
            hbb_common::rendezvous_proto::ConnType::DEFAULT_CONN,
            connection,
        );
        assert_eq!(
            crate::flutter_ffi::session_mcp_connection_id(a).0,
            crate::flutter_ffi::session_mcp_connection_id(b).0
        );
        set_agent_control(a, "grant".into());
        assert_eq!(agent_control_grant(&b), "grant");
        with_human_input(b, || panic!("sibling keyboard must be blocked"));
        assert!(!send_mouse(b, None, MOUSE_TYPE_DOWN, || panic!(
            "sibling mouse must be blocked"
        )));
        crate::flutter_ffi::session_close(a);
        assert_eq!(agent_control_grant(&b), "grant");
        assert!(send_mouse(b, Some("grant"), MOUSE_TYPE_UP, || {}));
        set_agent_control(b, String::new());
        let mut sent = false;
        with_human_input(b, || sent = true);
        assert!(sent);
        crate::flutter_ffi::session_close(b);
    }

    #[test]
    fn cleanup_survives_tab_close_and_cannot_revoke_a_new_grant() {
        let (a, connection) = session();
        let b = SessionID::new_v4();
        let connection_id = connection.ui_handler.mcp.id().to_string();
        crate::flutter::sessions::insert_session(
            b,
            hbb_common::rendezvous_proto::ConnType::DEFAULT_CONN,
            connection.clone(),
        );
        let (sender, mut receiver) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        *connection.sender.write().unwrap() = Some(sender);
        set_agent_control(a, "old".into());
        assert!(send_mouse(
            a,
            Some("old"),
            (MOUSE_BUTTON_LEFT << 3) | MOUSE_TYPE_DOWN,
            || {}
        ));
        assert!(input_key(a, "old", "VK_UP", true, false, false, false, false, false).is_empty());
        receiver.try_recv().unwrap();
        crate::flutter_ffi::session_close(a);
        assert!(receiver.try_recv().is_err());
        release_input(&connection_id, "old", true);
        let crate::client::Data::Message(mouse) = receiver.try_recv().unwrap() else {
            panic!("expected mouse release");
        };
        assert_eq!(
            mouse.mouse_event().mask,
            (MOUSE_BUTTON_LEFT << 3) | MOUSE_TYPE_UP
        );
        let crate::client::Data::Message(key) = receiver.try_recv().unwrap() else {
            panic!("expected key release");
        };
        assert!(!key.key_event().down);
        assert_eq!(agent_control_grant(&b), "");
        let mut human_sent = false;
        with_human_input(b, || human_sent = true);
        assert!(human_sent);
        set_agent_control(b, "new".into());
        release_input(&connection_id, "old", true);
        assert!(receiver.try_recv().is_err());
        assert_eq!(agent_control_grant(&b), "new");
        crate::flutter_ffi::session_close(b);
    }

    #[test]
    fn disconnect_releases_keys_before_closing_but_preserves_close_grant() {
        let (id, connection) = session();
        let connection_id = connection.ui_handler.mcp.id().to_string();
        let (sender, mut receiver) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        *connection.sender.write().unwrap() = Some(sender);
        set_agent_control(id, "grant".into());
        assert!(
            input_key(id, "grant", "VK_UP", true, false, false, false, false, false).is_empty()
        );
        receiver.try_recv().unwrap();
        release_input(&connection_id, "grant", false);
        assert_eq!(agent_control_grant(&id), "grant");
        crate::flutter_ffi::session_close(id);
        let crate::client::Data::Message(key) = receiver.try_recv().unwrap() else {
            panic!("expected key release before close");
        };
        assert!(!key.key_event().down);
        assert!(matches!(
            receiver.try_recv().unwrap(),
            crate::client::Data::Close
        ));
    }

    #[test]
    fn native_keyboard_and_text_require_the_matching_owner() {
        let (id, connection) = session();
        let (sender, mut receiver) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        *connection.sender.write().unwrap() = Some(sender);
        set_agent_control(id, "grant".into());
        crate::flutter_ffi::session_input_key(
            id,
            "VK_RETURN".into(),
            false,
            true,
            false,
            false,
            false,
            false,
        );
        crate::flutter_ffi::session_input_string(id, "human".into());
        crate::flutter_ffi::session_input_os_password(id, "password".into());
        crate::flutter_ffi::session_lock_screen(id);
        crate::flutter_ffi::session_ctrl_alt_del(id);
        assert!(!input_key(
            id,
            "stale",
            "VK_RETURN",
            false,
            true,
            false,
            false,
            false,
            false
        )
        .is_empty());
        assert!(!input_string(id, "stale", "stale").is_empty());
        assert!(receiver.try_recv().is_err());
        assert!(input_string(id, "grant", "agent").is_empty());
        let crate::client::Data::Message(text) = receiver.try_recv().unwrap() else {
            panic!("expected text");
        };
        assert_eq!(text.key_event().seq(), "agent");
        set_agent_control(id, String::new());
        crate::flutter_ffi::session_input_string(id, "human".into());
        let crate::client::Data::Message(text) = receiver.try_recv().unwrap() else {
            panic!("expected text");
        };
        assert_eq!(text.key_event().seq(), "human");
        crate::flutter_ffi::session_close(id);
    }

    #[test]
    fn pointer_and_handoff_do_not_wait_for_the_password_prompt() {
        use hbb_common::tokio::{runtime::Builder, time::timeout};
        use std::time::Duration;

        let (id, session) = session();
        let mut outgoing = capture(&session);
        let rt = Builder::new_current_thread().enable_time().build().unwrap();
        input_os_password(id, "test-only".into());
        rt.block_on(async {
            // Wait for the wake-up click to reach the peer before moving the pointer.
            timeout(Duration::from_secs(3), async {
                for action in [MOUSE_TYPE_DOWN, MOUSE_TYPE_UP] {
                    let mask = MOUSE_BUTTON_LEFT << 3 | action;
                    loop {
                        let packet = outgoing.recv().await.unwrap();
                        if matches!(packet, Data::Message(m) if m.has_mouse_event() && m.mouse_event().mask == mask) {
                            break;
                        }
                    }
                }
            }).await.unwrap();
            assert!(send_mouse(id, None, 0, || {
                crate::client::send_mouse(0, 37, 12, false, false, false, false, &*session);
            }));
            let next = outgoing.try_recv().unwrap();
            assert!(matches!(next, Data::Message(m) if m.has_mouse_event() && m.mouse_event().x == 37));
            set_agent_control(id, "grant".into());
            set_agent_control(id, String::new());
            assert!(timeout(crate::client::OS_PASSWORD_PROMPT_DELAY + Duration::from_millis(250), outgoing.recv()).await.is_err());
        });
        crate::flutter_ffi::session_close(id);
    }

    #[test]
    fn clipboard_text_needs_the_grant_and_clipboard_sharing() {
        let (id, connection) = session();
        let mut receiver = capture(&connection);
        set_agent_control(id, "grant".into());
        assert!(!set_clipboard(id, "grant", "Get-Date").is_empty());
        *connection.server_keyboard_enabled.write().unwrap() = true;
        *connection.server_clipboard_enabled.write().unwrap() = true;
        assert!(!set_clipboard(id, "stale", "Get-Date").is_empty());
        assert!(receiver.try_recv().is_err());
        assert!(set_clipboard(id, "grant", "Get-Date").is_empty());
        let Data::Message(msg) = receiver.try_recv().unwrap() else {
            panic!("expected clipboard");
        };
        assert_eq!(msg.clipboard().content.as_ref(), b"Get-Date");
        crate::flutter_ffi::session_close(id);
    }

    #[test]
    fn remote_actions_require_the_grant_keyboard_and_peer_capability() {
        let (id, connection) = session();
        let mut receiver = capture(&connection);
        set_agent_control(id, "grant".into());
        {
            let mut lc = connection.lc.write().unwrap();
            let pi = base::message_proto::PeerInfo {
                platform: "Windows".into(),
                version: "1.5.1".into(),
                ..Default::default()
            };
            lc.handle_peer_info(&pi);
            lc.peer_info = Some(pi);
        }
        assert!(!remote_action(id, "grant", "lock_screen").is_empty());
        *connection.server_keyboard_enabled.write().unwrap() = true;
        assert!(!remote_action(id, "stale", "ctrl_alt_del").is_empty());
        assert!(!remote_action(id, "grant", "format_disk").is_empty());
        assert!(!remote_action(id, "grant", "ctrl_alt_del").is_empty());
        assert!(receiver.try_recv().is_err());
        connection
            .lc
            .write()
            .unwrap()
            .peer_info
            .as_mut()
            .unwrap()
            .sas_enabled = true;
        assert!(remote_action(id, "grant", "ctrl_alt_del").is_empty());
        assert!(remote_action(id, "grant", "lock_screen").is_empty());
        let keys = sent_keys(&mut receiver);
        assert_eq!(keys.len(), 2);
        assert_eq!(control_key(&keys[0]), Some(ControlKey::CtrlAltDel));
        assert_eq!(control_key(&keys[1]), Some(ControlKey::LockScreen));
        {
            let mut lc = connection.lc.write().unwrap();
            let mut pi = lc.peer_info.clone().unwrap();
            pi.platform = "Linux".into();
            lc.handle_peer_info(&pi);
            lc.peer_info = Some(pi);
            lc.toggle_option("allow_swap_key".into());
        }
        assert!(remote_action(id, "grant", "ctrl_alt_del").is_empty());
        let keys = sent_keys(&mut receiver);
        assert_eq!(keys.len(), 1);
        assert_eq!(control_key(&keys[0]), Some(ControlKey::Delete));
        assert!(keys[0].modifiers.contains(&ControlKey::Control.into()));
        assert!(keys[0].modifiers.contains(&ControlKey::Alt.into()));
        assert!(!keys[0].modifiers.contains(&ControlKey::Meta.into()));
        set_agent_control(id, String::new());
        assert!(!remote_action(id, "grant", "lock_screen").is_empty());
        assert!(receiver.try_recv().is_err());
        crate::flutter_ffi::session_close(id);
    }

    #[test]
    fn ordinary_close_releases_agent_input_before_disconnect() {
        let (id, connection) = session();
        let (sender, mut receiver) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        *connection.sender.write().unwrap() = Some(sender);
        set_agent_control(id, "grant".into());
        assert!(
            input_key(id, "grant", "VK_UP", true, false, false, false, false, false).is_empty()
        );
        crate::flutter_ffi::session_send_mcp_mouse(
            id,
            "grant".into(),
            r#"{"type":"down","buttons":"left"}"#.into(),
        );
        receiver.try_recv().unwrap();
        receiver.try_recv().unwrap();
        crate::flutter_ffi::session_close(id);
        let crate::client::Data::Message(mouse) = receiver.try_recv().unwrap() else {
            panic!("expected mouse release");
        };
        assert_eq!(
            mouse.mouse_event().mask,
            (MOUSE_BUTTON_LEFT << 3) | MOUSE_TYPE_UP
        );
        let crate::client::Data::Message(key) = receiver.try_recv().unwrap() else {
            panic!("expected key release");
        };
        assert!(!key.key_event().down);
        assert!(matches!(
            receiver.try_recv().unwrap(),
            crate::client::Data::Close
        ));
        assert!(!input_string(id, "grant", "late typing").is_empty());
        assert!(receiver.try_recv().is_err());
    }

    #[test]
    fn linux_peer_rejects_held_ordinary_keys_but_accepts_press() {
        let (id, connection) = session();
        connection
            .lc
            .write()
            .unwrap()
            .handle_peer_info(&base::message_proto::PeerInfo {
                platform: "Linux".into(),
                ..Default::default()
            });
        let (sender, mut receiver) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        *connection.sender.write().unwrap() = Some(sender);
        set_agent_control(id, "grant".into());
        for down in [true, false] {
            assert!(
                input_key(id, "grant", "VK_UP", down, false, false, false, false, false)
                    .contains("Linux")
            );
        }
        assert!(receiver.try_recv().is_err());
        assert!(
            input_key(id, "grant", "VK_UP", false, true, false, false, false, false).is_empty()
        );
        let crate::client::Data::Message(key) = receiver.try_recv().unwrap() else {
            panic!("expected key press");
        };
        assert!(key.key_event().press);
        crate::flutter_ffi::session_close(id);
    }

    #[test]
    fn agent_mouse_uses_only_explicit_modifiers() {
        let _modifiers = LOCAL_MODIFIERS.lock().unwrap_or_else(|e| e.into_inner());
        use rdev::{Event, EventType, Key};
        let (id, connection) = session();
        let (sender, mut receiver) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        *connection.sender.write().unwrap() = Some(sender);
        set_agent_control(id, "grant".into());
        let mut event = Event {
            time: std::time::SystemTime::now(),
            unicode: None,
            event_type: EventType::KeyPress(Key::ControlLeft),
            platform_code: 0,
            position_code: 0,
            usb_hid: 0,
            #[cfg(any(target_os = "windows", target_os = "macos"))]
            extra_data: 0,
        };
        crate::keyboard::event_to_key_events(
            "Windows".into(),
            &event,
            base::message_proto::KeyboardMode::Legacy,
            None,
        );
        assert!(crate::keyboard::client::get_modifiers_state(false, false, false, false).1);
        for (msg, count) in [
            (r#"{"type":"down","buttons":"left"}"#, 0),
            (r#"{"type":"wheel","y":"1","shift":"true"}"#, 1),
        ] {
            crate::flutter_ffi::session_send_mcp_mouse(id, "grant".into(), msg.into());
            let crate::client::Data::Message(message) = receiver.try_recv().unwrap() else {
                panic!("expected mouse");
            };
            assert_eq!(message.mouse_event().modifiers.len(), count);
            if count == 1 {
                assert_eq!(
                    message.mouse_event().modifiers[0].enum_value_or_default(),
                    base::message_proto::ControlKey::Shift
                );
            }
        }
        event.event_type = EventType::KeyRelease(Key::ControlLeft);
        crate::keyboard::event_to_key_events(
            "Windows".into(),
            &event,
            base::message_proto::KeyboardMode::Legacy,
            None,
        );
        crate::flutter_ffi::session_close(id);
    }

    #[test]
    fn agent_mouse_ignores_the_human_swap_preference() {
        let _modifiers = LOCAL_MODIFIERS.lock().unwrap_or_else(|e| e.into_inner());
        let (id, connection) = session();
        connection
            .lc
            .write()
            .unwrap()
            .toggle_option("allow_swap_key".to_owned());
        let mut receiver = capture(&connection);
        set_agent_control(id, "grant".into());
        for (modifier, expected, human) in [
            ("ctrl", ControlKey::Control, ControlKey::Meta),
            ("command", ControlKey::Meta, ControlKey::Control),
        ] {
            for event_type in ["down", "wheel"] {
                let msg = format!(
                    r#"{{"type":"{event_type}","buttons":"left","x":"12","y":"34","{modifier}":"true"}}"#
                );
                crate::flutter_ffi::session_send_mcp_mouse(id, "grant".into(), msg.clone());
                let Data::Message(message) = receiver.try_recv().unwrap() else {
                    panic!("expected agent mouse");
                };
                assert_eq!(message.mouse_event().x, 12);
                assert_eq!(message.mouse_event().y, 34);
                assert_eq!(message.mouse_event().modifiers, vec![expected.into()]);
                release_input(&connection.ui_handler.mcp.id().to_string(), "grant", true);
                while receiver.try_recv().is_ok() {}
                crate::flutter_ffi::session_send_mouse(id, msg);
                let Data::Message(message) = receiver.try_recv().unwrap() else {
                    panic!("expected human mouse");
                };
                assert_eq!(message.mouse_event().modifiers, vec![human.into()]);
                set_agent_control(id, "grant".into());
                while receiver.try_recv().is_ok() {}
            }
        }
        crate::flutter_ffi::session_close(id);
    }

    #[test]
    fn a_character_key_is_pressed_but_not_held() {
        let (id, session) = session();
        let mut receiver = capture(&session);
        set_agent_control(id, "grant".into());
        for name in ["a", "VK_A", "VK_0"] {
            for down in [true, false] {
                assert!(
                    !input_key(id, "grant", name, down, false, false, true, false, false)
                        .is_empty(),
                    "{name}"
                );
            }
        }
        assert!(sent_keys(&mut receiver).is_empty());
        assert!(input_key(id, "grant", "a", false, true, false, true, false, false).is_empty());
        assert!(
            input_key(id, "grant", "VK_LEFT", true, false, false, false, false, false).is_empty()
        );
        assert!(
            input_key(id, "grant", "VK_LEFT", false, false, false, false, false, false).is_empty()
        );
        assert_eq!(sent_keys(&mut receiver).len(), 3);
        crate::flutter_ffi::session_close(id);
    }

    #[test]
    fn an_unverified_connection_ends_agent_control() {
        use crate::ui_session_interface::InvokeUiSession;
        let (id, session) = session();
        let connection = session.ui_handler.mcp.id().to_string();
        let mut receiver = capture(&session);
        set_agent_control(id, "grant".into());
        session.ui_handler.set_connection_type(true, false, "TCP");
        assert_eq!(agent_control_grant(&id), "grant");
        while receiver.try_recv().is_ok() {}

        session.ui_handler.set_connection_type(false, false, "TCP");
        assert!(agent_control_grant(&id).is_empty());
        assert!(!input_string(id, "grant", "text").is_empty());
        assert!(!try_set_agent_control(
            id,
            &connection,
            "again".into(),
            false
        ));
        assert!(receiver.try_recv().is_err());

        session.ui_handler.set_connection_type(true, false, "TCP");
        set_agent_control(id, "again".into());
        crate::flutter_ffi::session_close(id);
    }

    #[test]
    fn saves_only_the_requested_screenshot() {
        let session_id = SessionID::new_v4();
        let late = screenshot_sid(&session_id, "late");
        let wanted = screenshot_sid(&session_id, "wanted");
        let other = screenshot_sid(&SessionID::new_v4(), "wanted");
        for (sid, data) in [
            (&late, "late image"),
            (&other, "other session"),
            (&wanted, "wanted image"),
        ] {
            let response = ScreenshotResponse {
                sid: sid.clone(),
                data: data.as_bytes().to_vec().into(),
                ..Default::default()
            };
            assert!(is_requested_screenshot(&response));
            store_screenshot(response);
        }
        let path = std::env::temp_dir().join(format!("rustdesk-mcp-{session_id}.png"));
        let path = path.to_string_lossy();

        assert_eq!(save_screenshot(&wanted, &path).as_deref(), Some(""));
        assert_eq!(std::fs::read(&*path).unwrap(), b"wanted image");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                std::fs::metadata(&*path).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }
        assert_eq!(save_screenshot(&wanted, &path), None);
        std::fs::remove_file(&*path).unwrap();
        assert_eq!(save_screenshot(&other, &path).as_deref(), Some(""));
        assert_eq!(std::fs::read(&*path).unwrap(), b"other session");
        // A pre-existing path must never be overwritten (including symlinks).
        assert!(!save_screenshot(&late, &path).unwrap().is_empty());
        assert_eq!(std::fs::read(&*path).unwrap(), b"other session");
        std::fs::remove_file(&*path).unwrap();
    }

    #[test]
    fn handoff_releases_a_key_held_through_the_legacy_key_api() {
        let (session_id, session) = session();
        let mut rx = capture(&session);
        let human_key = |down: bool, press: bool| {
            crate::flutter_ffi::session_input_key(
                session_id,
                "VK_UP".to_owned(),
                down,
                press,
                false,
                false,
                false,
                false,
            )
        };

        // Held through the legacy API: no forwarded event ever sees this key.
        human_key(true, false);
        let keys = sent_keys(&mut rx);
        assert_eq!(keys.len(), 1, "{:?}", keys_of(&keys));
        assert!(
            control_key(&keys[0]) == Some(ControlKey::UpArrow)
                && keys[0].down
                && !keys[0].press,
            "{:?}",
            keys_of(&keys)
        );

        // The agent takes over; the peer must see the key come up first.
        set_agent_control(session_id, "grant".to_owned());
        let keys = sent_keys(&mut rx);
        assert!(
            keys.iter()
                .any(|k| control_key(k) == Some(ControlKey::UpArrow) && !k.down),
            "no release for the held key: {:?}",
            keys_of(&keys)
        );

        // The human key-up after the grant is dropped, so it cannot arrive
        // after the agent's own input.
        human_key(false, false);
        assert!(sent_keys(&mut rx).is_empty());

        // The agent still gets its input.
        assert!(input_key(session_id, "grant", "VK_DOWN", false, true, false, false, false, false)
            .is_empty());
        assert_eq!(sent_keys(&mut rx).len(), 1);
        set_agent_control(session_id, String::new());
        crate::flutter_ffi::session_close(session_id);
    }

    #[test]
    fn handoff_releases_forwarded_keys_held_by_a_sibling_tab() {
        let (a, connection) = session();
        let b = SessionID::new_v4();
        crate::flutter::sessions::insert_session(
            b,
            hbb_common::rendezvous_proto::ConnType::DEFAULT_CONN,
            connection.clone(),
        );
        // The human types in tab b; the agent grant lands on tab a.
        crate::flutter::set_cur_session_id(b);
        let mut rx = capture(&connection);

        let press = rdev::Event {
            time: std::time::SystemTime::now(),
            unicode: None,
            platform_code: 0,
            position_code: 0,
            event_type: rdev::EventType::KeyPress(rdev::Key::UpArrow),
            usb_hid: 0,
            #[cfg(any(target_os = "windows", target_os = "macos"))]
            extra_data: 0,
        };
        let forwarded = crate::keyboard::event_to_key_events(
            "windows".to_owned(),
            &press,
            crate::keyboard::get_keyboard_mode_enum("legacy"),
            None,
        );
        assert!(!forwarded.is_empty(), "the press must be forwardable");

        set_agent_control(a, "grant".to_owned());
        let keys = sent_keys(&mut rx);
        assert!(
            keys.iter()
                .any(|k| control_key(k) == Some(ControlKey::UpArrow) && !k.down),
            "no release through the focused sibling tab: {:?}",
            keys_of(&keys)
        );
        set_agent_control(a, String::new());
        crate::flutter_ffi::session_close(a);
        crate::flutter_ffi::session_close(b);
    }

    #[test]
    fn agent_keys_ignore_the_human_swap_preference() {
        let (session_id, session) = session();
        session
            .lc
            .write()
            .unwrap()
            .toggle_option("allow_swap_key".to_owned());
        let mut rx = capture(&session);
        set_agent_control(session_id, "grant".to_owned());
        sent_keys(&mut rx);

        // The agent asked for Control, so Control goes on the wire.
        assert!(
            input_key(session_id, "grant", "VK_CONTROL", true, false, false, false, false, false)
                .is_empty()
        );
        let keys = sent_keys(&mut rx);
        assert_eq!(keys.len(), 1, "{:?}", keys_of(&keys));
        assert!(
            control_key(&keys[0]) == Some(ControlKey::Control) && keys[0].down,
            "{:?}",
            keys_of(&keys)
        );

        // Revoking releases the key the agent pressed, not its swapped form.
        set_agent_control(session_id, String::new());
        let keys = sent_keys(&mut rx);
        assert!(
            keys.iter()
                .any(|k| control_key(k) == Some(ControlKey::Control) && !k.down),
            "release did not match the pressed key: {:?}",
            keys_of(&keys)
        );
        assert!(
            !keys
                .iter()
                .any(|k| control_key(k) == Some(ControlKey::Meta)),
            "agent input was swapped: {:?}",
            keys_of(&keys)
        );

        // Human input keeps honoring the preference.
        crate::flutter_ffi::session_input_key(
            session_id,
            "VK_CONTROL".to_owned(),
            false,
            true,
            false,
            false,
            false,
            false,
        );
        let keys = sent_keys(&mut rx);
        assert_eq!(keys.len(), 1, "{:?}", keys_of(&keys));
        assert!(
            control_key(&keys[0]) == Some(ControlKey::Meta),
            "human input ignored the swap preference: {:?}",
            keys_of(&keys)
        );
        crate::flutter_ffi::session_close(session_id);
    }
}
