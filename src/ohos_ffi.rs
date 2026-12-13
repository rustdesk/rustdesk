// OpenHarmony controller (主控端) FFI.
//
// The HarmonyOS app (`harmonyos/`) loads `librustdesk.so`, dlsym's the
// `#[no_mangle]` functions below and wraps them in a NAPI module. The event
// JSON pushed through `event_cb` follows the same schema as the Flutter UI
// (`FlutterHandler::push_event`), so `docs/harmonyos-migration/ohos-controller-ffi.md`
// is the single contract shared by both sides.
//
// This module exists only for the `aarch64-unknown-linux-ohos` controller
// build; it never compiles on the existing desktop / mobile targets.

use crate::client::{file_trait::FileManager, Data, Interface, QualityStatus};
use crate::ui_session_interface::{io_loop, InvokeUiSession, Session};
use base::message_proto::*;
use hbb_common::{config::Config, lazy_static, log, rendezvous_proto::ConnType, SessionID};
use scrap::ImageRgb;
use serde::Serialize;
use serde_json::json;
use std::{
    collections::HashMap,
    ffi::{c_char, c_int, CStr, CString},
    sync::{Arc, RwLock},
};
use uuid::Uuid;

type EventCallback = extern "C" fn(json: *const c_char);
type RgbaCallback = unsafe extern "C" fn(
    display: c_int,
    data: *const u8,
    len: c_int,
    width: c_int,
    height: c_int,
    stride: c_int,
);
type ClipboardCallback = extern "C" fn(text: *const c_char);

#[derive(Clone, Copy)]
struct Callbacks {
    event: Option<EventCallback>,
    rgba: Option<RgbaCallback>,
    clipboard: Option<ClipboardCallback>,
}

unsafe impl Send for Callbacks {}
unsafe impl Sync for Callbacks {}

static CALLBACKS: RwLock<Option<Callbacks>> = RwLock::new(None);

fn with_event_cb(f: impl FnOnce(EventCallback)) {
    if let Some(cb) = CALLBACKS.read().unwrap().as_ref() {
        if let Some(event) = cb.event {
            f(event);
        }
    }
}

fn push_event<V>(name: &str, event: &[(&str, V)])
where
    V: Sized + Serialize + Clone,
{
    let mut h: HashMap<&str, serde_json::Value> =
        event.iter().map(|(k, v)| (*k, json!(*v))).collect();
    h.insert("name", json!(name));
    let out = serde_json::ser::to_string(&h).unwrap_or("".to_owned());
    with_event_cb(|cb| {
        // The callback must copy; the string is freed when this returns.
        if let Ok(c) = CString::new(out) {
            cb(c.as_ptr());
        }
    });
}

#[derive(Clone)]
pub struct OhosHandler {
    session_id: SessionID,
}

impl Default for OhosHandler {
    fn default() -> Self {
        Self {
            session_id: Default::default(),
        }
    }
}

impl OhosHandler {
    fn with_session_id(&self, f: impl FnOnce(SessionID)) {
        f(self.session_id);
    }

    // Every session event carries the session id so the receiving page can
    // drop events from a session that is still tearing down after a switch.
    fn push_event_sid<V>(&self, name: &str, event: &[(&str, V)])
    where
        V: Sized + Serialize + Clone,
    {
        // Rebuild as serde values so the sid entry can join the generic one.
        let mut event: Vec<(&str, serde_json::Value)> =
            event.iter().map(|(k, v)| (*k, serde_json::json!(v))).collect();
        event.push(("sid", serde_json::json!(self.session_id.to_string())));
        push_event(name, &event);
    }
}

impl InvokeUiSession for OhosHandler {
    #[cfg(feature = "flutter")]
    fn is_multi_ui_session(&self) -> bool {
        false
    }

    fn ohos_session_id(&self) -> SessionID {
        self.session_id
    }
    // Colors arrive validated and uncompressed from the receive loop; base64
    // keeps the JSON event single-line for the ArkTS JSON parser. Order with
    // the cursor_id events around each shape matters and is preserved by the
    // synchronous event callback.
    fn set_cursor_data(&self, cd: CursorData) {
        use hbb_common::base64::Engine;
        let colors = hbb_common::base64::engine::general_purpose::STANDARD.encode(&cd.colors);
        self.push_event_sid(
            "cursor_data",
            &[
                ("id", &cd.id.to_string()),
                ("hotx", &cd.hotx.to_string()),
                ("hoty", &cd.hoty.to_string()),
                ("width", &cd.width.to_string()),
                ("height", &cd.height.to_string()),
                ("colors", &colors),
            ],
        );
    }

    fn set_cursor_id(&self, id: String) {
        self.push_event_sid("cursor_id", &[("id", &id)]);
    }

    fn set_cursor_position(&self, cp: CursorPosition) {
        self.push_event_sid(
            "cursor_position",
            &[("x", &cp.x.to_string()), ("y", &cp.y.to_string())],
        );
    }

    fn set_display(&self, _x: i32, _y: i32, _w: i32, _h: i32, _cursor_embedded: bool, _scale: f64) {}

    fn switch_display(&self, display: &SwitchDisplay) {
        let resolutions = serialize_resolutions(&display.resolutions.resolutions);
        self.push_event_sid(
            "switch_display",
            &[
                ("display", &display.display.to_string()),
                ("x", &display.x.to_string()),
                ("y", &display.y.to_string()),
                ("width", &display.width.to_string()),
                ("height", &display.height.to_string()),
                ("cursor_embedded", &display.cursor_embedded.to_string()),
                ("resolutions", &resolutions),
            ],
        );
    }

    fn set_peer_info(&self, pi: &PeerInfo) {
        let displays = make_displays_msg(&pi.displays);
        let mut features: HashMap<&str, bool> = Default::default();
        for ref f in pi.features.iter() {
            features.insert("privacy_mode", f.privacy_mode);
        }
        if hbb_common::get_version_number(&pi.version) < hbb_common::get_version_number("1.2.0") {
            features.insert("privacy_mode", false);
        }
        let features = serde_json::ser::to_string(&features).unwrap_or("".to_owned());
        let resolutions = serialize_resolutions(&pi.resolutions.resolutions);
        self.push_event_sid(
            "peer_info",
            &[
                ("username", &pi.username),
                ("hostname", &pi.hostname),
                ("platform", &pi.platform),
                ("sas_enabled", &pi.sas_enabled.to_string()),
                ("displays", &displays),
                ("version", &pi.version),
                ("features", &features),
                ("current_display", &pi.current_display.to_string()),
                ("resolutions", &resolutions),
            ],
        );
    }

    fn set_displays(&self, displays: &Vec<DisplayInfo>) {
        self.push_event_sid("sync_peer_info", &[("displays", &make_displays_msg(displays))]);
    }

    fn set_platform_additions(&self, data: &str) {
        self.push_event_sid("sync_platform_additions", &[("platform_additions", &data)]);
    }

    fn on_connected(&self, _conn_type: ConnType) {}

    fn update_privacy_mode(&self) {
        push_event::<&str>("update_privacy_mode", &[]);
    }

    fn set_permission(&self, name: &str, value: bool) {
        self.push_event_sid("permission", &[(name, &value.to_string())]);
    }

    fn close_success(&self) {}

    fn on_connection_closed(&self) {
        self.push_event_sid::<&str>("connection_closed", &[]);
    }

    fn new_message(&self, msg: String) {
        self.push_event_sid("chat_client_mode", &[("text", &msg)]);
    }

    fn update_transfer_list(&self) {}

    fn update_quality_status(&self, status: QualityStatus) {
        const NULL: String = String::new();
        self.push_event_sid(
            "update_quality_status",
            &[
                ("speed", &status.speed.map_or(NULL, |it| it)),
                (
                    "fps",
                    &serde_json::ser::to_string(&status.fps).unwrap_or(NULL.to_owned()),
                ),
                ("delay", &status.delay.map_or(NULL, |it| it.to_string())),
                (
                    "target_bitrate",
                    &status.target_bitrate.map_or(NULL, |it| it.to_string()),
                ),
                (
                    "codec_format",
                    &status.codec_format.map_or(NULL, |it| it.to_string()),
                ),
                ("chroma", &status.chroma.map_or(NULL, |it| it.to_string())),
            ],
        );
    }

    fn set_connection_type(&self, is_secured: bool, direct: bool, stream_type: &str) {
        self.push_event_sid(
            "connection_ready",
            &[
                ("secure", &is_secured.to_string()),
                ("direct", &direct.to_string()),
                ("stream_type", &stream_type.to_string()),
            ],
        );
    }

    fn set_fingerprint(&self, fingerprint: String) {
        self.push_event_sid("fingerprint", &[("fingerprint", &fingerprint)]);
    }

    fn job_error(&self, id: i32, err: String, file_num: i32) {
        self.push_event_sid(
            "job_error",
            &[
                ("id", &id.to_string()),
                ("err", &err),
                ("file_num", &file_num.to_string()),
            ],
        );
    }

    fn job_done(&self, id: i32, file_num: i32) {
        self.push_event_sid(
            "job_done",
            &[("id", &id.to_string()), ("file_num", &file_num.to_string())],
        );
    }

    fn clear_all_jobs(&self) {}

    fn load_last_job(&self, _cnt: i32, job_json: &str, _auto_start: bool) {
        self.push_event_sid("load_last_job", &[("value", job_json)]);
    }

    fn update_folder_files(
        &self,
        id: i32,
        entries: &Vec<FileEntry>,
        path: String,
        _is_local: bool,
        only_count: bool,
    ) {
        if only_count {
            self.push_event_sid(
                "update_folder_files",
                &[("info", &make_fd_flutter(id, entries, only_count))],
            );
        } else {
            self.push_event_sid(
                "file_dir",
                &[
                    ("is_local", "false"),
                    ("value", &crate::common::make_fd_to_json(id, path, entries)),
                ],
            );
        }
    }

    fn confirm_delete_files(&self, _id: i32, _i: i32, _name: String) {}

    fn override_file_confirm(
        &self,
        id: i32,
        file_num: i32,
        to: String,
        is_upload: bool,
        is_identical: bool,
    ) {
        self.push_event_sid(
            "override_file_confirm",
            &[
                ("id", &id.to_string()),
                ("file_num", &file_num.to_string()),
                ("read_path", &to),
                ("is_upload", &is_upload.to_string()),
                ("is_identical", &is_identical.to_string()),
            ],
        );
    }

    fn update_block_input_state(&self, _on: bool) {}

    fn job_progress(&self, id: i32, file_num: i32, speed: f64, finished_size: f64) {
        self.push_event_sid(
            "job_progress",
            &[
                ("id", &id.to_string()),
                ("file_num", &file_num.to_string()),
                ("speed", &speed.to_string()),
                ("finished_size", &finished_size.to_string()),
            ],
        );
    }

    fn adapt_size(&self) {}

    fn on_rgba(&self, display: usize, rgba: &mut ImageRgb) {
        if let Some(rgba_cb) = CALLBACKS.read().unwrap().as_ref().and_then(|c| c.rgba) {
            // `align` is the byte alignment, not the stride; the real row
            // stride is what libyuv filled: raw.len() / h.
            let stride = if rgba.h > 0 {
                rgba.raw.len() / rgba.h
            } else {
                0
            };
            // The callback copies synchronously; the buffer is reused afterwards.
            unsafe {
                rgba_cb(
                    display as _,
                    rgba.raw.as_ptr(),
                    rgba.raw.len() as _,
                    rgba.w as _,
                    rgba.h as _,
                    stride as _,
                );
            }
        }
    }

    fn msgbox(&self, msgtype: &str, title: &str, text: &str, link: &str, retry: bool) {
        let has_retry = if retry { "true" } else { "" };
        self.push_event_sid(
            "msgbox",
            &[
                ("type", msgtype),
                ("title", title),
                ("text", text),
                ("link", link),
                ("hasRetry", has_retry),
            ],
        );
    }

    fn clipboard(&self, content: String) {
        if let Some(clipboard_cb) = CALLBACKS
            .read()
            .unwrap()
            .as_ref()
            .and_then(|c| c.clipboard)
        {
            if let Ok(c) = CString::new(content) {
                clipboard_cb(c.as_ptr());
            }
        }
    }

    fn clipboard_html(&self, html: String) {
        self.push_event_sid("clipboard_html", &[("html", &html)]);
    }

    fn clipboard_image_png(&self, content: Vec<u8>) {
        use hbb_common::base64::Engine;
        let encoded = hbb_common::base64::engine::general_purpose::STANDARD.encode(&content);
        self.push_event_sid("clipboard_image", &[("png", &encoded)]);
    }

    fn cancel_msgbox(&self, tag: &str) {
        self.push_event_sid("cancel_msgbox", &[("tag", tag)]);
    }

    fn switch_back(&self, _id: &str) {}

    fn portable_service_running(&self, _running: bool) {}

    fn on_voice_call_started(&self) {
        push_event::<&str>("voice_call_started", &[]);
    }
    fn on_voice_call_closed(&self, _reason: &str) {
        push_event::<&str>("voice_call_closed", &[]);
    }
    fn on_voice_call_waiting(&self) {
        push_event::<&str>("voice_call_waiting", &[]);
    }
    fn on_voice_call_incoming(&self) {
        push_event::<&str>("voice_call_incoming", &[]);
    }

    fn get_rgba(&self, _display: usize) -> *const u8 {
        std::ptr::null()
    }

    fn next_rgba(&self, _display: usize) {}

    fn set_multiple_windows_session(&self, _sessions: Vec<WindowsSession>) {}

    fn set_current_display(&self, _disp_idx: i32) {}

    fn update_record_status(&self, start: bool) {
        self.push_event_sid("record_status", &[("start", &start.to_string())]);
    }

    fn printer_request(&self, _id: i32, _path: String) {}

    fn handle_screenshot_resp(&self, _sid: String, _msg: String) {}

    fn handle_terminal_response(&self, _response: TerminalResponse) {}
}

fn make_displays_msg(displays: &Vec<DisplayInfo>) -> String {
    #[derive(Debug, serde::Serialize)]
    struct DisplayInfoSerde {
        x: i32,
        y: i32,
        width: i32,
        height: i32,
        cursor_embedded: bool,
    }
    let mut displays_serde = Vec::new();
    for ref d in displays.iter() {
        displays_serde.push(DisplayInfoSerde {
            x: d.x,
            y: d.y,
            width: d.width,
            height: d.height,
            cursor_embedded: d.cursor_embedded,
        });
    }
    serde_json::ser::to_string(&displays_serde).unwrap_or("".to_owned())
}

fn serialize_resolutions(resolutions: &Vec<Resolution>) -> String {
    #[derive(Debug, serde::Serialize)]
    struct ResolutionSerde {
        width: i32,
        height: i32,
    }
    let v: Vec<ResolutionSerde> = resolutions
        .iter()
        .map(|r| ResolutionSerde {
            width: r.width,
            height: r.height,
        })
        .collect();
    serde_json::ser::to_string(&v).unwrap_or("".to_string())
}

fn make_fd_flutter(id: i32, entries: &Vec<FileEntry>, only_count: bool) -> String {
    let mut m = serde_json::Map::new();
    m.insert("id".into(), json!(id));
    let mut a = vec![];
    let mut n: u64 = 0;
    for entry in entries {
        n += entry.size;
        if only_count {
            continue;
        }
        let mut e = serde_json::Map::new();
        e.insert("name".into(), json!(entry.name.to_owned()));
        let tmp = entry.entry_type.value();
        e.insert("type".into(), json!(if tmp == 0 { 1 } else { tmp }));
        e.insert("time".into(), json!(entry.modified_time as f64));
        e.insert("size".into(), json!(entry.size as f64));
        a.push(e);
    }
    if only_count {
        m.insert("num_entries".into(), json!(entries.len() as i32));
    } else {
        m.insert("entries".into(), json!(a));
    }
    m.insert("total_size".into(), json!(n as f64));
    serde_json::to_string(&m).unwrap_or("".into())
}

// ---------------------------------------------------------------------------
// Session registry
// ---------------------------------------------------------------------------

pub type OhosSession = Arc<Session<OhosHandler>>;

lazy_static::lazy_static! {
    // session id -> session
    static ref SESSIONS: RwLock<HashMap<SessionID, OhosSession>> = Default::default();
}

fn get_session_by_session_id(id: &SessionID) -> Option<OhosSession> {
    SESSIONS.read().unwrap().get(id).cloned()
}

fn remove_session_by_session_id(id: &SessionID) -> Option<OhosSession> {
    SESSIONS.write().unwrap().remove(id)
}

// ---------------------------------------------------------------------------
// C ABI helpers
// ---------------------------------------------------------------------------

fn cstr<'a>(p: *const c_char) -> &'a str {
    if p.is_null() {
        return "";
    }
    unsafe { CStr::from_ptr(p) }.to_str().unwrap_or("")
}

fn new_cstring(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(c) => c.into_raw(),
        Err(_) => CString::default().into_raw(),
    }
}

fn parse_session_id(p: *const c_char) -> Option<SessionID> {
    Uuid::parse_str(cstr(p)).ok()
}

// ---------------------------------------------------------------------------
// C ABI
// ---------------------------------------------------------------------------

#[no_mangle]
pub extern "C" fn ohos_version() -> *mut c_char {
    // concat! only takes literals, so build the string at runtime.
    // The caller owns it and must free it with `ohos_free_string`.
    new_cstring(crate::VERSION.to_owned())
}

#[no_mangle]
pub extern "C" fn ohos_free_string(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

/// Initialize config paths and logging. Call once before everything else.
#[no_mangle]
pub extern "C" fn ohos_init(
    home_dir: *const c_char,
    app_dir: *const c_char,
    custom_client_config: *const c_char,
) -> c_int {
    // hbb_common's APP_HOME_DIR/APP_DIR statics are android/ios-gated; on ohos
    // the non-mobile `Config::get_home()` reads $HOME, so the sandbox home
    // passed by the ArkTS side is set as the HOME environment variable.
    std::env::set_var("HOME", cstr(home_dir));
    let custom = cstr(custom_client_config);
    if custom.is_empty() {
        crate::load_custom_client();
    } else {
        crate::read_custom_client(custom);
    }
    let _logger = hbb_common::init_log(false, "rustdesk-ohos");
    log::info!(
        "ohos_init, home: {}, app_dir: {}",
        cstr(home_dir),
        cstr(app_dir)
    );
    0
}

/// Read a config option (e.g. "custom-rendezvous-server", "key"). The caller
/// owns the returned string and must free it with `ohos_free_string`.
#[no_mangle]
pub extern "C" fn ohos_get_option(key: *const c_char) -> *mut c_char {
    new_cstring(Config::get_option(cstr(key)))
}

/// Write a config option; persists to RustDesk2.toml. An empty value removes
/// the key (reset to default). Takes effect on the next session connection.
#[no_mangle]
pub extern "C" fn ohos_set_option(key: *const c_char, value: *const c_char) -> c_int {
    Config::set_option(cstr(key).to_owned(), cstr(value).to_owned());
    0
}

#[no_mangle]
pub extern "C" fn ohos_set_callbacks(
    event_cb: EventCallback,
    rgba_cb: RgbaCallback,
    clipboard_cb: ClipboardCallback,
) -> c_int {
    *CALLBACKS.write().unwrap() = Some(Callbacks {
        event: Some(event_cb),
        rgba: Some(rgba_cb),
        clipboard: Some(clipboard_cb),
    });
    0
}

#[no_mangle]
pub extern "C" fn ohos_init_video(
    session_id: *const c_char,
    display: c_int,
    surface_id: u64,
    width: c_int,
    height: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if display < 0 || surface_id == 0 || width <= 0 || height <= 0 {
        return -1;
    }
    #[cfg(feature = "flutter")]
    if let Some(result) = crate::flutter::ohos_init_video(
        session_id,
        display as usize,
        surface_id,
        width,
        height,
    ) {
        return result;
    }
    if !SESSIONS.read().unwrap().contains_key(&session_id) {
        return -1;
    }
    scrap::ohos::direct_render::register(
        session_id.as_u128(),
        display as usize,
        surface_id,
        width,
        height,
    );
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.send(Data::ResetDecoder(None));
        // The rebuilt decoder waits on delta frames until something asks the
        // peer for a keyframe; pair the reset with a refresh request the way
        // use_texture_render_changed does.
        let mut msg = Message::new();
        let mut misc = Misc::new();
        misc.set_refresh_video(true);
        msg.set_misc(misc);
        session.send(Data::Message(msg));
    }
    0
}

#[no_mangle]
pub extern "C" fn ohos_deinit_video(session_id: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    // Flutter's platform bridge invokes this on a worker, then releases the
    // texture only after all old Surface decoders have finished resetting.
    #[cfg(feature = "flutter")]
    if let Some(result) = crate::flutter::ohos_deinit_video(session_id) {
        return result;
    }
    scrap::ohos::direct_render::unregister(session_id.as_u128());
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.send(Data::ResetDecoder(None));
        let mut msg = Message::new();
        let mut misc = Misc::new();
        misc.set_refresh_video(true);
        msg.set_misc(misc);
        session.send(Data::Message(msg));
    }
    0
}

#[no_mangle]
pub extern "C" fn ohos_session_new(
    peer_id: *const c_char,
    // 0 = remote control, 1 = file transfer, 2 = view camera.
    session_kind: c_int,
    password: *const c_char,
    force_relay: c_int,
) -> *mut c_char {
    let peer_id = cstr(peer_id).to_owned();
    if peer_id.is_empty() {
        return new_cstring("".to_owned());
    }
    let session_id = Uuid::new_v4();
    let conn_type = match session_kind {
        1 => ConnType::FILE_TRANSFER,
        2 => ConnType::VIEW_CAMERA,
        _ => ConnType::DEFAULT_CONN,
    };
    let mut session: Session<OhosHandler> = Session {
        password: cstr(password).to_owned(),
        server_keyboard_enabled: Arc::new(RwLock::new(true)),
        server_file_transfer_enabled: Arc::new(RwLock::new(true)),
        server_clipboard_enabled: Arc::new(RwLock::new(true)),
        reconnect_count: Arc::new(std::sync::atomic::AtomicUsize::new(0)),
        ..Default::default()
    };
    session.ui_handler.session_id = session_id;
    session.lc.write().unwrap().initialize(
        peer_id.clone(),
        conn_type,
        None,
        force_relay != 0,
        None,
        None,
        None,
        "",
    );
    let session: OhosSession = Arc::new(session);
    SESSIONS.write().unwrap().insert(session_id, session);
    new_cstring(session_id.to_string())
}

#[no_mangle]
pub extern "C" fn ohos_session_start(session_id: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    let Some(session) = get_session_by_session_id(&session_id) else {
        return -1;
    };
    let session = (*session).clone();
    std::thread::spawn(move || {
        let round = session.connection_round_state.lock().unwrap().new_round();
        // `io_loop` is `#[tokio::main]`: it builds its own current-thread
        // runtime and blocks this thread until the session ends.
        io_loop(session, round);
    });
    0
}

#[no_mangle]
pub extern "C" fn ohos_session_login(
    session_id: *const c_char,
    password: *const c_char,
    remember: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        // The OS-username/password prompt is a desktop flow; empty on M1.
        session.login("".to_owned(), "".to_owned(), cstr(password).to_owned(), remember != 0);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_session_send2fa(
    session_id: *const c_char,
    code: *const c_char,
    trust_this_device: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.send2fa(cstr(code).to_owned(), trust_this_device != 0);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_session_reconnect(session_id: *const c_char, force_relay: c_int) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.reconnect(force_relay != 0);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_session_close(session_id: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = remove_session_by_session_id(&session_id) {
        scrap::ohos::direct_render::unregister(session_id.as_u128());
        crate::keyboard::release_remote_keys("map");
        session.close();
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_send_mouse(
    session_id: *const c_char,
    mask: c_int,
    x: c_int,
    y: c_int,
    alt: c_int,
    ctrl: c_int,
    shift: c_int,
    command: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.send_mouse(mask, x, y, alt != 0, ctrl != 0, shift != 0, command != 0);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_input_key(
    session_id: *const c_char,
    name: *const c_char,
    down: c_int,
    press: c_int,
    alt: c_int,
    ctrl: c_int,
    shift: c_int,
    command: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.input_key(
            cstr(name),
            down != 0,
            press != 0,
            alt != 0,
            ctrl != 0,
            shift != 0,
            command != 0,
        );
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_input_hid_key(
    session_id: *const c_char,
    usb_hid: c_int,
    down: c_int,
    lock_modes: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        // USB HID usages carry the physical key position; the peer maps it to
        // its own layout and injects a real key stroke, which is what lets a
        // peer-side IME compose. Legacy mode builds events from key names
        // instead, so tell the caller to use that path.
        let keyboard_mode = session.get_keyboard_mode();
        if crate::keyboard::get_keyboard_mode_enum(&keyboard_mode) == KeyboardMode::Legacy {
            return -2;
        }
        session.handle_flutter_key_event(session_id, &keyboard_mode, "", usb_hid, lock_modes, down != 0);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_input_string(session_id: *const c_char, value: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.input_string(cstr(value));
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_session_refresh(session_id: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.refresh_video(0);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_switch_display(session_id: *const c_char, display: c_int) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.switch_display(display);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_send_clipboard(session_id: *const c_char, text: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        let mut msg = Message::new();
        msg.set_clipboard(Clipboard {
            content: cstr(text).as_bytes().to_vec().into(),
            ..Default::default()
        });
        session.send(Data::Message(msg));
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_read_dir(
    session_id: *const c_char,
    path: *const c_char,
    include_hidden: c_int,
    // Always the remote side on the controller; kept for contract symmetry.
    _is_remote: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.read_remote_dir(cstr(path).to_owned(), include_hidden != 0);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_send_files(
    session_id: *const c_char,
    act_id: c_int,
    path: *const c_char,
    to: *const c_char,
    file_num: c_int,
    include_hidden: c_int,
    is_remote: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.send_files(
            act_id,
            base::fs::JobType::Generic.into(),
            cstr(path).to_owned(),
            cstr(to).to_owned(),
            file_num,
            include_hidden != 0,
            is_remote != 0,
        );
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_set_confirm_override_file(
    session_id: *const c_char,
    act_id: c_int,
    file_num: c_int,
    need_override: c_int,
    remember: c_int,
    is_upload: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.set_confirm_override_file(
            act_id,
            file_num,
            need_override != 0,
            remember != 0,
            is_upload != 0,
        );
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_cancel_job(session_id: *const c_char, act_id: c_int) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.cancel_job(act_id);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_remove_file(
    session_id: *const c_char,
    act_id: c_int,
    path: *const c_char,
    file_num: c_int,
    is_remote: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.remove_file(act_id, cstr(path).to_owned(), file_num, is_remote != 0);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_record_screen(session_id: *const c_char, start: c_int) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.record_screen(start != 0);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_request_voice_call(session_id: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.request_voice_call();
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_close_voice_call(session_id: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.close_voice_call();
        return 0;
    }
    -1
}

/// Answer a voice call the controlled side offered (`accept != 0` accepts).
#[no_mangle]
pub extern "C" fn ohos_answer_voice_call(session_id: *const c_char, accept: c_int) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.answer_voice_call(accept != 0);
        return 0;
    }
    -1
}

#[no_mangle]
pub extern "C" fn ohos_send_clipboard_image_png(
    session_id: *const c_char,
    // Base64 of the PNG bytes (the ArkTS pasteboard round-trips bytes as strings).
    png_base64: *const c_char,
) -> c_int {
    use hbb_common::base64::Engine;
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    let Ok(data) = hbb_common::base64::engine::general_purpose::STANDARD.decode(cstr(png_base64))
    else {
        return -2;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        let mut msg = Message::new();
        let mut cb = Clipboard {
            content: data.into(),
            compress: false,
            format: ClipboardFormat::ImagePng.into(),
            ..Default::default()
        };
        cb.compress = false;
        msg.set_clipboard(cb);
        session.send(Data::Message(msg));
        return 0;
    }
    -1
}

// ---------------------------------------------------------------------------
// Display options: image quality, codec preference, view-only (contract §2).
// The read/write pair stores into the peer config like Flutter's
// sessionGetOption/sessionPeerOption; the save functions also push the
// matching OptionMessage to the peer.
// ---------------------------------------------------------------------------

/// Read a session (peer config) option, e.g. "image_quality",
/// "codec-preference", "custom-fps", "zoom-style". The caller owns the
/// returned string and must free it with `ohos_free_string`.
#[no_mangle]
pub extern "C" fn ohos_session_get_option(session_id: *const c_char, key: *const c_char) -> *mut c_char {
    let Some(session_id) = parse_session_id(session_id) else {
        return new_cstring("".to_owned());
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        return new_cstring(session.get_option(cstr(key).to_owned()));
    }
    new_cstring("".to_owned())
}

/// Write a session (peer config) option. Takes effect on the next video
/// negotiation; codec-preference also needs `ohos_update_supported_decodings`.
#[no_mangle]
pub extern "C" fn ohos_session_set_option(
    session_id: *const c_char,
    key: *const c_char,
    value: *const c_char,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.set_option(cstr(key).to_owned(), cstr(value).to_owned());
        return 0;
    }
    -1
}

/// Switch image quality ("low" / "balanced" / "best"); "custom" is stored and
/// reported by the following two functions.
#[no_mangle]
pub extern "C" fn ohos_save_image_quality(session_id: *const c_char, value: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.save_image_quality(cstr(value).to_owned());
        return 0;
    }
    -1
}

/// Save a custom bitrate (percent 10..2000, implies image quality "custom").
#[no_mangle]
pub extern "C" fn ohos_save_custom_image_quality(
    session_id: *const c_char,
    quality: c_int,
) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.save_custom_image_quality(quality);
        return 0;
    }
    -1
}

/// Save a custom fps limit (5..120).
#[no_mangle]
pub extern "C" fn ohos_set_custom_fps(session_id: *const c_char, fps: c_int) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.set_custom_fps(fps);
        return 0;
    }
    -1
}

/// Toggle a session option ("view-only", "show-remote-cursor", ...) and push
/// the matching OptionMessage to the peer.
#[no_mangle]
pub extern "C" fn ohos_toggle_option(session_id: *const c_char, name: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.toggle_option(cstr(name).to_owned());
        return 0;
    }
    -1
}

/// Query a toggle option's current state. Returns 1/0, -1 on session missing.
#[no_mangle]
pub extern "C" fn ohos_get_toggle_option(session_id: *const c_char, name: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        return if session.get_toggle_option(cstr(name).to_owned()) {
            1
        } else {
            0
        };
    }
    -1
}

/// Re-send our decoding abilities after a codec-preference change (the peer
/// re-negotiates the encoder from it).
#[no_mangle]
pub extern "C" fn ohos_update_supported_decodings(session_id: *const c_char) -> c_int {
    let Some(session_id) = parse_session_id(session_id) else {
        return -1;
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        session.update_supported_decodings();
        return 0;
    }
    -1
}

/// Alternative (usable both ways) codecs, JSON `{"vp8":bool,"av1":bool,
/// "h264":bool,"h265":bool}` for the codec-preference menu enablement.
/// The caller owns the returned string and must free it with `ohos_free_string`.
#[no_mangle]
pub extern "C" fn ohos_alternative_codecs(session_id: *const c_char) -> *mut c_char {
    let fallback = json!({"vp8": false, "av1": false, "h264": false, "h265": false}).to_string();
    let Some(session_id) = parse_session_id(session_id) else {
        return new_cstring(fallback);
    };
    if let Some(session) = get_session_by_session_id(&session_id) {
        let (vp8, av1, h264, h265) = session.alternative_codecs();
        let s = json!({"vp8": vp8, "av1": av1, "h264": h264, "h265": h265}).to_string();
        return new_cstring(s);
    }
    new_cstring(fallback)
}

// ---------------------------------------------------------------------------
// Controlled side (被控端): server lifecycle, the connection-manager bridge
// and capture control. Mirrors the Android JNI entries in flutter_ffi.rs and
// the CM channel start in flutter.rs::connection_manager.
// ---------------------------------------------------------------------------

pub mod connection_manager {
    use crate::ui_cm_interface::{start_listen, Client, ConnectionManager, InvokeUiCM};
    use hbb_common::{
        log,
        tokio::sync::mpsc::{UnboundedReceiver, UnboundedSender},
    };

    // In-process counterpart of flutter.rs::connection_manager::start_channel:
    // every Connection hands us one half of its channel pair and we run the CM
    // loop for it on a dedicated thread.
    pub fn start_channel(
        rx: UnboundedReceiver<crate::ipc::Data>,
        tx: UnboundedSender<crate::ipc::Data>,
    ) {
        let cm = ConnectionManager {
            ui_handler: OhosCMHandler {},
        };
        // `start_listen` is `#[tokio::main(current_thread)]`: it builds its own
        // runtime and blocks this thread until the CM loop ends.
        std::thread::spawn(move || start_listen(cm, rx, tx));
    }

    #[derive(Clone)]
    struct OhosCMHandler {}

    impl InvokeUiCM for OhosCMHandler {
        fn add_connection(&self, client: &Client) {
            let client_json = serde_json::to_string(&client).unwrap_or("".into());
            super::push_event("cm_add_connection", &[("client", &client_json)]);
        }

        fn remove_connection(&self, id: i32, close: bool) {
            super::push_event(
                "cm_remove_connection",
                &[("id", &id.to_string()), ("close", &close.to_string())],
            );
        }

        fn new_message(&self, id: i32, text: String) {
            super::push_event("cm_chat", &[("id", &id.to_string()), ("text", &text)]);
        }

        fn change_theme(&self, _dark: String) {}

        fn change_language(&self) {}

        fn show_elevation(&self, _show: bool) {}

        fn update_voice_call_state(&self, client: &Client) {
            let client_json = serde_json::to_string(&client).unwrap_or("".into());
            super::push_event("cm_voice_call_state", &[("client", &client_json)]);
        }

        fn file_transfer_log(&self, action: &str, log: &str) {
            super::push_event("cm_file_transfer_log", &[(action, log)]);
        }
    }
}

/// Forward a clipboard snapshot coming from a remote peer to the ArkTS
/// pasteboard. Called by `crate::clipboard::handle_msg_*` on the controlled
/// side; the same event schema as the controller-side clipboard events.
pub fn cm_write_clipboard(clipboards: &MultiClipboards) {
    use hbb_common::base64::Engine;
    let mut text = "";
    let mut html = "";
    let mut png = String::new();
    for cb in clipboards.clipboards.iter() {
        let Ok(format) = cb.format.enum_value() else {
            continue;
        };
        match format {
            ClipboardFormat::Html => html = std::str::from_utf8(&cb.content).unwrap_or(""),
            ClipboardFormat::ImagePng => {
                png = hbb_common::base64::engine::general_purpose::STANDARD.encode(&cb.content);
            }
            ClipboardFormat::Text => text = std::str::from_utf8(&cb.content).unwrap_or(""),
            _ => {}
        }
    }
    #[cfg(feature = "flutter")]
    crate::flutter::push_ohos_event(
        "cm_clipboard_write",
        &[("text", text), ("html", html), ("png", &png)],
    );
    #[cfg(not(feature = "flutter"))]
    push_event(
        "cm_clipboard_write",
        &[("text", text), ("html", html), ("png", &png)],
    );
}

fn register_capture_state_hook() {
    scrap::ohos::screencap::set_on_state_change(Some(Box::new(|state| {
        if state == 0 {
            crate::platform::ohos::start_cursor_monitor();
        } else {
            crate::platform::ohos::stop_cursor_monitor();
            crate::platform::ohos::release_pressed_input();
        }
        push_event("server_capture_state", &[("state", &state.to_string())]);
    })));
}

/// Start the controlled-side server (rendezvous registration + direct/relay
/// listeners). Same semantics as Android `FFI.startServer`.
#[no_mangle]
pub extern "C" fn ohos_server_start() -> c_int {
    // Only the first call spawns the mediator loop; later ones are no-ops
    // (configuration changes go through start_service / stop_service).
    static STARTED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
    if STARTED.swap(true, std::sync::atomic::Ordering::SeqCst) {
        return 0;
    }
    // `start_server` is `#[tokio::main]` and blocks; same call shape as Android.
    std::thread::spawn(|| crate::start_server(true));
    0
}

/// Clear the stop-service flag and restart the mediator. Same as Android
/// `FFI.startService`.
#[no_mangle]
pub extern "C" fn ohos_server_start_service() -> c_int {
    Config::set_option("stop-service".into(), "".into());
    crate::RendezvousMediator::restart();
    0
}

/// Set the stop-service flag and restart the mediator; capture keeps running
/// until stopped separately.
#[no_mangle]
pub extern "C" fn ohos_server_stop_service() -> c_int {
    Config::set_option("stop-service".into(), "Y".into());
    crate::RendezvousMediator::restart();
    0
}

/// The ID this device registers with. The caller owns the returned string.
#[no_mangle]
pub extern "C" fn ohos_get_server_id() -> *mut c_char {
    new_cstring(Config::get_id())
}

/// Current CM connection records, for a (re)opening page to catch requests
/// that arrived while it was away. The caller owns the returned string.
#[no_mangle]
pub extern "C" fn ohos_get_clients() -> *mut c_char {
    new_cstring(crate::ui_cm_interface::get_clients_state())
}

/// The one-time password shown in the share UI. The caller owns the string.
#[no_mangle]
pub extern "C" fn ohos_get_server_password() -> *mut c_char {
    new_cstring(crate::ui_interface::temporary_password())
}

/// Regenerate the one-time password.
#[no_mangle]
pub extern "C" fn ohos_update_server_password() -> c_int {
    crate::ui_interface::update_temporary_password();
    0
}

/// Whether a permanent password is set (drives the password type shown in UI).
#[no_mangle]
pub extern "C" fn ohos_has_permanent_password() -> c_int {
    if Config::has_permanent_password() {
        1
    } else {
        0
    }
}

/// Report the outcome of the system input-injection authorization dialog.
pub(crate) fn push_input_authorized_event(status: i32) {
    push_event("server_input_authorized", &[("status", status)]);
}

/// Ask the system for input-injection permission (API 20+). The result arrives
/// asynchronously through the `server_input_authorized` event.
#[no_mangle]
pub extern "C" fn ohos_request_input_injection() -> c_int {
    crate::platform::ohos::request_input_injection()
}

/// 0 unauthorized, 1 authorizing, 2 authorized.
#[no_mangle]
pub extern "C" fn ohos_input_injection_status() -> c_int {
    crate::platform::ohos::input_injection_status()
}

/// Set the permanent password (empty string clears it). Returns 0 when the
/// value was accepted, non-zero when the change is rejected.
#[no_mangle]
pub extern "C" fn ohos_set_server_password(pwd: *const c_char) -> c_int {
    let pwd = cstr(pwd).to_owned();
    if crate::ui_interface::set_permanent_password_with_result(pwd) {
        0
    } else {
        1
    }
}

/// Answer a connection request. `accept != 0` authorizes the client, anything
/// else closes it.
#[no_mangle]
pub extern "C" fn ohos_server_authorize(id: c_int, accept: c_int) -> c_int {
    if accept != 0 {
        crate::ui_cm_interface::authorize(id);
    } else {
        crate::ui_cm_interface::close(id);
    }
    0
}

/// Close an established incoming connection (and its sessions).
#[no_mangle]
pub extern "C" fn ohos_server_close_connection(id: c_int) -> c_int {
    crate::ui_cm_interface::close(id);
    crate::ui_cm_interface::remove(id);
    0
}

/// Answer an incoming voice call from the CM UI (`accept` accepts, anything
/// else declines). Mirrors flutter_ffi::cm_handle_incoming_voice_call.
#[no_mangle]
pub extern "C" fn ohos_cm_handle_incoming_voice_call(id: c_int, accept: c_int) -> c_int {
    crate::ui_cm_interface::handle_incoming_voice_call(id, accept != 0);
    0
}

/// Hang up an active voice call from the CM UI. Mirrors
/// flutter_ffi::cm_close_voice_call.
#[no_mangle]
pub extern "C" fn ohos_cm_close_voice_call(id: c_int) -> c_int {
    crate::ui_cm_interface::close_voice_call(id);
    0
}

/// Offer a voice call to the controlling peer from the CM UI. Nonzero when
/// the connection id is unknown.
#[no_mangle]
pub extern "C" fn ohos_cm_request_voice_call(id: c_int) -> c_int {
    if crate::ui_cm_interface::request_voice_call(id) {
        0
    } else {
        -1
    }
}

/// Toggle a permission for one client from the CM UI.
#[no_mangle]
pub extern "C" fn ohos_server_switch_permission(
    id: c_int,
    name: *const c_char,
    enabled: c_int,
) -> c_int {
    crate::ui_cm_interface::switch_permission(id, cstr(name).to_owned(), enabled != 0);
    0
}

/// Server-mode chat to one client.
#[no_mangle]
pub extern "C" fn ohos_server_send_chat(id: c_int, text: *const c_char) -> c_int {
    crate::ui_cm_interface::send_chat(id, cstr(text).to_owned());
    0
}

/// Push the local pasteboard content into the server clipboard channel
/// (host side). Call on manual sync / foreground resume, like Android.
#[no_mangle]
pub extern "C" fn ohos_server_push_clipboard(text: *const c_char, html: *const c_char) -> c_int {
    let text = cstr(text);
    let html = cstr(html);
    if text.is_empty() && html.is_empty() {
        return -2;
    }
    let mut clips = MultiClipboards::default();
    if !text.is_empty() {
        clips.clipboards.push(Clipboard {
            content: text.as_bytes().to_vec().into(),
            format: ClipboardFormat::Text.into(),
            compress: false,
            ..Default::default()
        });
    }
    if !html.is_empty() {
        clips.clipboards.push(Clipboard {
            content: html.as_bytes().to_vec().into(),
            format: ClipboardFormat::Html.into(),
            compress: false,
            ..Default::default()
        });
    }
    scrap::ohos::ffi::set_clipboards(clips, false);
    0
}

/// Start screen capture at the given display size. Pops the system consent
/// picker; the `server_capture_state` event reports the
/// outcome (-1 = waiting for consent, 0 = started,
/// 1 = canceled by user, 2/3/4/10 = stopped by user/call/switch...).
#[no_mangle]
pub extern "C" fn ohos_capture_start(width: c_int, height: c_int) -> c_int {
    crate::platform::ohos::set_display_size(width, height);
    register_capture_state_hook();
    match scrap::ohos::screencap::start(width, height) {
        Ok(()) => {
            push_event::<&str>("server_capture_state", &[("state", "-1")]);
            0
        }
        Err(err) => {
            log::error!("failed to start capture: {err}");
            -1
        }
    }
}

#[no_mangle]
pub extern "C" fn ohos_capture_stop() -> c_int {
    crate::platform::ohos::stop_cursor_monitor();
    crate::platform::ohos::release_pressed_input();
    scrap::ohos::screencap::stop();
    push_event("server_capture_state", &[("state", "2")]);
    0
}

/// Toggle microphone collection on the running capture (voice call in/out).
#[no_mangle]
pub extern "C" fn ohos_capture_mic(enable: c_int) -> c_int {
    if scrap::ohos::screencap::set_mic_enabled(enable != 0) {
        0
    } else {
        -1
    }
}

#[no_mangle]
pub extern "C" fn ohos_capture_running() -> c_int {
    if scrap::ohos::screencap::is_running() {
        1
    } else {
        0
    }
}

/// Reports whether this process can inject host input (2 = AUTHORIZED, 0 = UNAUTHORIZED).
#[no_mangle]
pub extern "C" fn ohos_flutter_host_input_status() -> c_int {
    crate::platform::ohos::host_input_status()
}

/// Updates the runtime `ohos.permission.CONTROL_DEVICE` grant state from ArkTS.
#[no_mangle]
pub extern "C" fn ohos_flutter_set_host_input_permission(granted: c_int) -> c_int {
    crate::platform::ohos::set_control_device_granted(granted != 0);
    crate::platform::ohos::host_input_status()
}
