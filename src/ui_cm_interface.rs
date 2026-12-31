#[cfg(not(any(target_os = "android", target_os = "ios")))]
use crate::ipc::Connection;
#[cfg(not(any(target_os = "ios")))]
use crate::ipc::{self, Data};
#[cfg(target_os = "windows")]
use crate::{clipboard::ClipboardSide, ipc::ClipboardNonFile};
#[cfg(target_os = "windows")]
use base::config::keys::*;
#[cfg(not(any(target_os = "ios")))]
use base::fs::serialize_transfer_job;
use base::{
    config::keys::{OPTION_ENABLE_PERM_CHANGE_IN_ACCEPT_WINDOW, OPTION_FILE_TRANSFER_MAX_FILES},
    fs::{self, get_string, is_write_need_confirmation, new_send_confirm, DigestCheckResult},
    message_proto::*,
};
#[cfg(target_os = "windows")]
use clipboard::ContextSend;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
use hbb_common::tokio::sync::mpsc::unbounded_channel;
#[cfg(target_os = "windows")]
use hbb_common::tokio::sync::Mutex as TokioMutex;
use hbb_common::{
    allow_err, bail,
    config::{option2bool, Config},
    log,
    protobuf::Message as _,
    tokio::{
        self,
        sync::mpsc::{self, UnboundedSender},
        task::spawn_blocking,
    },
    ResultType,
};
use serde_derive::Serialize;
#[cfg(any(target_os = "android", target_os = "ios", feature = "flutter"))]
use std::iter::FromIterator;
#[cfg(not(any(target_os = "ios")))]
use std::path::PathBuf;
#[cfg(target_os = "windows")]
use std::sync::Arc;
use std::{
    collections::HashMap,
    ops::{Deref, DerefMut},
    sync::{
        atomic::{AtomicI64, Ordering},
        RwLock,
    },
};

/// Default maximum number of files allowed per transfer request.
/// Unit: number of files (not bytes).
#[cfg(not(any(target_os = "ios")))]
const DEFAULT_MAX_VALIDATED_FILES: usize = 10_000;

/// Maximum number of files allowed in a single file transfer request.
///
/// This limit prevents excessive I/O and memory usage when dealing with
/// large directories. It applies to:
/// - CM-side read jobs (server to client file transfers on Windows)
/// - `AllFiles` recursive directory listing operations
/// - Connection-side read jobs (non-Windows platforms)
///
/// Unit: number of files (not bytes).
/// Default: 10,000 files.
/// Configured via: `OPTION_FILE_TRANSFER_MAX_FILES` ("file-transfer-max-files")
#[cfg(not(any(target_os = "ios")))]
static MAX_VALIDATED_FILES: std::sync::OnceLock<usize> = std::sync::OnceLock::new();

/// Get the maximum number of files allowed per transfer request.
///
/// Initializes the value from configuration (`OPTION_FILE_TRANSFER_MAX_FILES`)
/// on first call. Semantics:
/// - If the option is set to `0`, `DEFAULT_MAX_VALIDATED_FILES` (10,000) is used as a safe upper bound.
/// - If the option is unset, negative, or non-integer,
///   `usize::MAX` is used to represent "no limit" for backward compatibility with older versions
///   that did not enforce any file‑count restriction.
///   (Note: negative values are not valid for `usize` and will cause parsing to fail.)
///
/// Unit: number of files.
#[cfg(not(any(target_os = "ios")))]
#[inline]
pub fn get_max_validated_files() -> usize {
    // If `OPTION_FILE_TRANSFER_MAX_FILES` unset, negative, or non-integer, use
    // `usize::MAX` to represent "no limit", maintaining backward compatibility
    // with versions that had no file transfer restrictions.
    const NO_LIMIT_FILE_COUNT: usize = usize::MAX;
    *MAX_VALIDATED_FILES.get_or_init(|| {
        let c = crate::get_builtin_option(OPTION_FILE_TRANSFER_MAX_FILES)
            .trim()
            .parse::<usize>()
            .unwrap_or(NO_LIMIT_FILE_COUNT);
        if c == 0 {
            DEFAULT_MAX_VALIDATED_FILES
        } else {
            c
        }
    })
}

/// Check if file count exceeds the maximum allowed limit.
///
/// This check is enforced in:
/// - `start_read_job()` for CM-side read jobs
/// - `read_all_files()` for recursive directory listings
/// - `Connection::on_message()` for connection-side read jobs
///
/// # Arguments
/// * `file_count` - Number of files in the transfer request
///
/// # Returns
/// * `Ok(())` if within limit
/// * `Err(String)` with error message if limit exceeded
#[cfg(not(any(target_os = "ios")))]
pub fn check_file_count_limit(file_count: usize) -> Result<(), String> {
    let max_files = get_max_validated_files();
    if file_count > max_files {
        let msg = format!(
            "file transfer rejected: too many files ({} files exceeds limit of {}). \
             Adjust '{}' option to increase limit.",
            file_count, max_files, OPTION_FILE_TRANSFER_MAX_FILES
        );
        log::warn!("{}", msg);
        Err(msg)
    } else {
        Ok(())
    }
}

#[derive(Serialize, Clone)]
pub struct Client {
    pub id: i32,
    pub authorized: bool,
    pub disconnected: bool,
    pub is_file_transfer: bool,
    pub is_view_camera: bool,
    pub is_terminal: bool,
    pub port_forward: String,
    pub name: String,
    pub avatar: String,
    pub peer_id: String,
    pub keyboard: bool,
    pub clipboard: bool,
    pub audio: bool,
    pub file: bool,
    pub restart: bool,
    pub recording: bool,
    pub block_input: bool,
    pub privacy_mode: bool,
    pub from_switch: bool,
    pub in_voice_call: bool,
    pub incoming_voice_call: bool,
    #[serde(skip)]
    #[cfg(not(any(target_os = "ios")))]
    tx: UnboundedSender<Data>,
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
struct IpcTaskRunner<T: InvokeUiCM> {
    stream: Connection,
    cm: ConnectionManager<T>,
    tx: mpsc::UnboundedSender<Data>,
    rx: mpsc::UnboundedReceiver<Data>,
    close: bool,
    running: bool,
    conn_id: i32,
    #[cfg(any(windows, feature = "unix-file-copy-paste"))]
    keyboard_enabled: bool,
    #[cfg(any(windows, feature = "unix-file-copy-paste"))]
    file_transfer_enabled: bool,
    #[cfg(target_os = "windows")]
    file_transfer_enabled_peer: bool,
    /// Read jobs for CM-side file reading (server to client transfers)
    read_jobs: Vec<fs::TransferJob>,
    pipelined: bool,
    blocks_in_flight: usize,
    /// Held until this connection turns out to be a session, which is in `CLIENTS` from its
    /// `Login` on, or the clipboard service, which has nothing to do with the window.
    attaching: Option<std::sync::Arc<()>>,
}

lazy_static::lazy_static! {
    static ref CLIENTS: RwLock<HashMap<i32, Client>> = Default::default();
}

static CLICK_TIME: AtomicI64 = AtomicI64::new(0);

#[derive(Clone)]
pub struct ConnectionManager<T: InvokeUiCM> {
    pub ui_handler: T,
}

pub trait InvokeUiCM: Send + Clone + 'static + Sized {
    fn add_connection(&self, client: &Client);

    fn remove_connection(&self, id: i32, close: bool);

    fn new_message(&self, id: i32, text: String);

    fn change_theme(&self, dark: String);

    fn change_language(&self);

    fn show_elevation(&self, show: bool);

    fn update_voice_call_state(&self, client: &Client);

    fn file_transfer_log(&self, action: &str, log: &str);
}

impl<T: InvokeUiCM> Deref for ConnectionManager<T> {
    type Target = T;

    fn deref(&self) -> &Self::Target {
        &self.ui_handler
    }
}

impl<T: InvokeUiCM> DerefMut for ConnectionManager<T> {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.ui_handler
    }
}

impl<T: InvokeUiCM> ConnectionManager<T> {
    fn add_connection(
        &self,
        id: i32,
        is_file_transfer: bool,
        is_view_camera: bool,
        is_terminal: bool,
        port_forward: String,
        peer_id: String,
        name: String,
        avatar: String,
        authorized: bool,
        keyboard: bool,
        clipboard: bool,
        audio: bool,
        file: bool,
        restart: bool,
        recording: bool,
        block_input: bool,
        privacy_mode: bool,
        from_switch: bool,
        #[cfg(not(any(target_os = "ios")))] tx: mpsc::UnboundedSender<Data>,
    ) {
        let client = Client {
            id,
            authorized,
            disconnected: false,
            is_file_transfer,
            is_view_camera,
            is_terminal,
            port_forward,
            name: name.clone(),
            avatar,
            peer_id: peer_id.clone(),
            keyboard,
            clipboard,
            audio,
            file,
            restart,
            recording,
            block_input,
            privacy_mode,
            from_switch,
            #[cfg(not(any(target_os = "ios")))]
            tx,
            in_voice_call: false,
            incoming_voice_call: false,
        };
        CLIENTS
            .write()
            .unwrap()
            .retain(|_, c| !(c.disconnected && c.peer_id == client.peer_id));
        CLIENTS.write().unwrap().insert(id, client.clone());
        self.ui_handler.add_connection(&client);
    }

    #[inline]
    #[cfg(any(windows, feature = "unix-file-copy-paste"))]
    fn is_authorized(&self, id: i32) -> bool {
        CLIENTS
            .read()
            .unwrap()
            .get(&id)
            .map(|c| c.authorized)
            .unwrap_or(false)
    }

    fn remove_connection(&self, id: i32, close: bool) {
        if close {
            CLIENTS.write().unwrap().remove(&id);
        } else {
            CLIENTS
                .write()
                .unwrap()
                .get_mut(&id)
                .map(|c| c.disconnected = true);
        }

        #[cfg(target_os = "windows")]
        {
            crate::clipboard::try_empty_clipboard_files(ClipboardSide::Host, id);
        }

        #[cfg(any(target_os = "android"))]
        if CLIENTS
            .read()
            .unwrap()
            .iter()
            .filter(|(_k, v)| !v.is_file_transfer && !v.is_terminal && v.port_forward.is_empty())
            .next()
            .is_none()
        {
            if let Err(e) =
                scrap::android::call_main_service_set_by_name("stop_capture", None, None)
            {
                log::debug!("stop_capture err:{}", e);
            }
        }

        self.ui_handler.remove_connection(id, close);
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn show_elevation(&self, show: bool) {
        self.ui_handler.show_elevation(show);
    }

    #[cfg(not(target_os = "ios"))]
    fn voice_call_started(&self, id: i32) {
        if let Some(client) = CLIENTS.write().unwrap().get_mut(&id) {
            client.incoming_voice_call = false;
            client.in_voice_call = true;
            self.ui_handler.update_voice_call_state(client);
        }
    }

    #[cfg(not(target_os = "ios"))]
    fn voice_call_incoming(&self, id: i32) {
        if let Some(client) = CLIENTS.write().unwrap().get_mut(&id) {
            client.incoming_voice_call = true;
            client.in_voice_call = false;
            self.ui_handler.update_voice_call_state(client);
        }
    }

    #[cfg(not(target_os = "ios"))]
    fn voice_call_closed(&self, id: i32, _reason: &str) {
        if let Some(client) = CLIENTS.write().unwrap().get_mut(&id) {
            client.incoming_voice_call = false;
            client.in_voice_call = false;
            self.ui_handler.update_voice_call_state(client);
        }
    }
}

#[inline]
#[cfg(not(any(target_os = "ios")))]
pub fn check_click_time(id: i32) {
    if let Some(client) = CLIENTS.read().unwrap().get(&id) {
        allow_err!(client.tx.send(Data::ClickTime(0)));
    };
}

#[inline]
pub fn get_click_time() -> i64 {
    CLICK_TIME.load(Ordering::SeqCst)
}

#[inline]
#[cfg(not(any(target_os = "ios")))]
pub fn authorize(id: i32) {
    if let Some(client) = CLIENTS.write().unwrap().get_mut(&id) {
        client.authorized = true;
        allow_err!(client.tx.send(Data::Authorize));
    };
}

#[inline]
#[cfg(not(any(target_os = "ios")))]
pub fn close(id: i32) {
    if let Some(client) = CLIENTS.read().unwrap().get(&id) {
        allow_err!(client.tx.send(Data::Close));
    };
}

/// Like `close`, but says the CM's WINDOW closed rather than a person disconnecting this peer.
/// See `ipc::Data::CmWindowClosed`.
#[cfg(target_os = "linux")]
pub fn close_window(id: i32) {
    if let Some(client) = CLIENTS.read().unwrap().get(&id) {
        allow_err!(client.tx.send(Data::CmWindowClosed));
    };
}

#[inline]
pub fn remove(id: i32) {
    CLIENTS.write().unwrap().remove(&id);
}

// server mode send chat to peer
#[inline]
#[cfg(not(any(target_os = "ios")))]
pub fn send_chat(id: i32, text: String) {
    let clients = CLIENTS.read().unwrap();
    if let Some(client) = clients.get(&id) {
        allow_err!(client.tx.send(Data::ChatMessage { text }));
    }
}

#[inline]
#[cfg(not(any(target_os = "ios")))]
pub fn switch_permission(id: i32, name: String, enabled: bool) {
    #[cfg(target_os = "android")]
    let is_keyboard_permission = name == "keyboard";
    #[cfg(not(target_os = "android"))]
    let is_keyboard_permission = false;
    if !option2bool(
        OPTION_ENABLE_PERM_CHANGE_IN_ACCEPT_WINDOW,
        &crate::get_builtin_option(OPTION_ENABLE_PERM_CHANGE_IN_ACCEPT_WINDOW),
    ) && !is_keyboard_permission
    {
        log::info!(
            "blocked cm switch_permission by policy, conn_id={}, permission={}, enabled={}",
            id,
            name,
            enabled
        );
        return;
    }
    if let Some(client) = CLIENTS.read().unwrap().get(&id) {
        allow_err!(client.tx.send(Data::SwitchPermission { name, enabled }));
    };
}

#[inline]
#[cfg(target_os = "android")]
pub fn switch_permission_all(name: String, enabled: bool) {
    if name != "keyboard"
        && !option2bool(
            OPTION_ENABLE_PERM_CHANGE_IN_ACCEPT_WINDOW,
            &crate::get_builtin_option(OPTION_ENABLE_PERM_CHANGE_IN_ACCEPT_WINDOW),
        )
    {
        log::info!(
            "blocked cm switch_permission_all by policy, permission={}, enabled={}",
            name,
            enabled
        );
        return;
    }
    for (_, client) in CLIENTS.read().unwrap().iter() {
        allow_err!(client.tx.send(Data::SwitchPermission {
            name: name.clone(),
            enabled
        }));
    }
}

#[cfg(any(target_os = "android", target_os = "ios", feature = "flutter"))]
#[inline]
pub fn get_clients_state() -> String {
    let clients = CLIENTS.read().unwrap();
    let res = Vec::from_iter(clients.values().cloned());
    serde_json::to_string(&res).unwrap_or("".into())
}

#[inline]
pub fn get_clients_length() -> usize {
    let clients = CLIENTS.read().unwrap();
    clients.len()
}

#[inline]
#[cfg(target_os = "android")]
pub fn has_active_clients() -> bool {
    let clients = CLIENTS.read().unwrap();
    clients.values().any(|c| !c.disconnected)
}

#[inline]
#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn switch_back(id: i32) {
    if let Some(client) = CLIENTS.read().unwrap().get(&id) {
        allow_err!(client.tx.send(Data::SwitchSidesBack));
    };
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
impl<T: InvokeUiCM> IpcTaskRunner<T> {
    #[cfg(any(windows, feature = "unix-file-copy-paste"))]
    async fn receive_file_drop(
        &mut self,
        target: &mut clipboard::platform::file_drop::Target,
        authorized: bool,
    ) -> ResultType<()> {
        let bytes = self.stream.next_raw().await?.freeze();
        let request = FileDrop::parse_from_tokio_bytes(&bytes)?;
        let id = request.id;
        let tx = self.tx.clone();
        let send = move |msg: Message| {
            tx.send(Data::RawMessage(msg.write_to_bytes()?))?;
            Ok(())
        };
        // A drop may already be in transit when the user revokes permission.
        let result = if authorized && self.keyboard_enabled && self.file_transfer_enabled {
            target.receive(request, Box::new(send))
        } else {
            Err(hbb_common::anyhow::anyhow!("Permission denied"))
        };
        if let Err(error) = result {
            let reply = file_drop::Union::Error(error.to_string());
            send_raw(base::file_drop::packet(id, reply), &self.tx);
        }
        Ok(())
    }

    async fn run(&mut self) {
        use hbb_common::config::LocalConfig;
        use hbb_common::tokio::time::{self, Duration, Instant};

        const MILLI5: Duration = Duration::from_millis(5);
        // Bound both IPC queues together to 2 MiB of 128 KiB blocks per connection.
        const MAX_BLOCKS_IN_FLIGHT: usize = 16;

        // for tmp use, without real conn id
        let mut write_jobs: Vec<fs::TransferJob> = Vec::new();
        let mut file_timer = crate::rustdesk_interval(time::interval(MILLI5));
        let mut last_progress = Instant::now();

        #[cfg(any(windows, feature = "unix-file-copy-paste"))]
        let is_authorized = self.cm.is_authorized(self.conn_id);
        #[cfg(any(windows, feature = "unix-file-copy-paste"))]
        let mut drop_target = clipboard::platform::file_drop::Target::default();

        #[cfg(target_os = "windows")]
        let rx_clip_holder;
        let mut rx_clip;
        let _tx_clip;
        #[cfg(target_os = "windows")]
        if self.conn_id > 0 && is_authorized {
            log::debug!("Clipboard is enabled from client peer: type 1");
            let conn_id = self.conn_id;
            rx_clip_holder = (
                clipboard::get_rx_cliprdr_server(conn_id),
                Some(crate::SimpleCallOnReturn {
                    b: true,
                    f: Box::new(move || {
                        clipboard::remove_channel_by_conn_id(conn_id);
                    }),
                }),
            );
            rx_clip = rx_clip_holder.0.lock().await;
        } else {
            log::debug!("Clipboard is enabled from client peer, actually useless: type 2");
            let rx_clip2;
            (_tx_clip, rx_clip2) = unbounded_channel::<clipboard::ClipboardFile>();
            rx_clip_holder = (Arc::new(TokioMutex::new(rx_clip2)), None);
            rx_clip = rx_clip_holder.0.lock().await;
        }
        #[cfg(not(target_os = "windows"))]
        {
            (_tx_clip, rx_clip) = unbounded_channel::<i32>();
        }

        #[cfg(target_os = "windows")]
        {
            if ContextSend::is_enabled() {
                log::debug!("Clipboard is enabled");
                allow_err!(
                    self.stream
                        .send(&Data::ClipboardFile(clipboard::ClipboardFile::MonitorReady))
                        .await
                );
            }
        }
        let (tx_log, mut rx_log) = mpsc::unbounded_channel::<String>();

        self.running = false;
        loop {
            // A digest needs a peer decision before the next read can make progress.
            let can_read = self
                .read_jobs
                .iter()
                .find(|job| !job.is_last_job)
                .is_some_and(|job| !job.file_is_waiting() || job.file_confirmed());
            tokio::select! {
                res = self.stream.next() => {
                    match res {
                        Err(err) => {
                            log::info!("cm ipc connection closed: {}", err);
                            break;
                        }
                        Ok(Some(data)) => {
                            match data {
                                Data::Login{id, is_file_transfer, is_view_camera, is_terminal, port_forward, peer_id, name, avatar, authorized, keyboard, clipboard, audio, file, file_transfer_enabled: _file_transfer_enabled, restart, recording, block_input, privacy_mode, from_switch} => {
                                    log::debug!("conn_id: {}", id);
                                    self.cm.add_connection(id, is_file_transfer, is_view_camera, is_terminal, port_forward, peer_id, name, avatar, authorized, keyboard, clipboard, audio, file, restart, recording, block_input, privacy_mode, from_switch, self.tx.clone());
                                    self.conn_id = id;
                                    #[cfg(any(windows, feature = "unix-file-copy-paste"))]
                                    {
                                        self.keyboard_enabled = keyboard;
                                        self.file_transfer_enabled = _file_transfer_enabled;
                                    }
                                    self.attaching = None;
                                    self.running = true;
                                    break;
                                }
                                Data::Close => {
                                    log::info!("cm ipc connection closed from connection request");
                                    break;
                                }
                                Data::Disconnected => {
                                    self.close = false;
                                    log::info!("cm ipc connection disconnect");
                                    break;
                                }
                                Data::PrivacyModeState((_id, _, _)) => {
                                    #[cfg(windows)]
                                    cm_inner_send(_id, data);
                                }
                                Data::ClickTime(ms) => {
                                    CLICK_TIME.store(ms, Ordering::SeqCst);
                                }
                                Data::ChatMessage { text } => {
                                    self.cm.new_message(self.conn_id, text);
                                }
                                Data::SwitchPermission { name, enabled } => {
                                    // Keep this branch scoped to privacy mode rollback.
                                    // Other CM permission toggles are updated optimistically by the UI itself.
                                    // The backend currently sends SwitchPermission back to CM only when
                                    // privacy-mode turn-off fails and the UI state must be restored.
                                    if name == "privacy_mode" {
                                        let client = {
                                            let mut clients = CLIENTS.write().unwrap();
                                            clients.get_mut(&self.conn_id).map(|c| {
                                                c.privacy_mode = enabled;
                                                c.clone()
                                            })
                                        };
                                        if let Some(client) = client {
                                            // This reuses add_connection(), and cm.tis only selectively updates
                                            // existing rows (authorized/privacy_mode) for this fallback path.
                                            self.cm.ui_handler.add_connection(&client);
                                        }
                                    }
                                }
                                Data::FileBlockConsumed => {
                                    self.blocks_in_flight = self.blocks_in_flight.saturating_sub(1);
                                }
                                Data::FS(mut fs) => {
                                    if let ipc::FS::ReadFile { pipelined, .. } = &fs {
                                        self.pipelined = *pipelined;
                                    }
                                    if let ipc::FS::WriteBlock { id, file_num, data: _, compressed } = fs {
                                        if let Ok(bytes) = self.stream.next_raw().await {
                                            fs = ipc::FS::WriteBlock{id, file_num, data:bytes.into(), compressed};
                                            handle_fs(fs, &mut write_jobs, &mut self.read_jobs, &self.tx, Some(&tx_log), self.conn_id).await;
                                        }
                                    } else {
                                        handle_fs(fs, &mut write_jobs, &mut self.read_jobs, &self.tx, Some(&tx_log), self.conn_id).await;
                                    }
                                    if !self.pipelined && !self.read_jobs.is_empty() {
                                        file_timer = crate::rustdesk_interval(time::interval(MILLI5));
                                    }
                                    let log = fs::serialize_transfer_jobs(&write_jobs);
                                    self.cm.ui_handler.file_transfer_log("transfer", &log);
                                }
                                Data::FileTransferLog((action, log)) => {
                                    self.cm.ui_handler.file_transfer_log(&action, &log);
                                }
                                #[cfg(any(windows, feature = "unix-file-copy-paste"))]
                                Data::FileDrop { .. } => {
                                    if let Err(error) = self.receive_file_drop(&mut drop_target, is_authorized).await {
                                        log::error!("File drop IPC failed: {error}");
                                        break;
                                    }
                                }
                                #[cfg(target_os = "windows")]
                                Data::ClipboardFile(_clip) => {
                                    let is_stopping_allowed = _clip.is_beginning_message();
                                    let is_clipboard_enabled = ContextSend::is_enabled();
                                    let file_transfer_enabled = self.file_transfer_enabled;
                                    let stop = !is_stopping_allowed && !(is_clipboard_enabled && file_transfer_enabled);
                                    log::debug!(
                                        "Process clipboard message from client peer, stop: {}, is_stopping_allowed: {}, is_clipboard_enabled: {}, file_transfer_enabled: {}",
                                        stop, is_stopping_allowed, is_clipboard_enabled, file_transfer_enabled);
                                    if stop {
                                        ContextSend::set_is_stopped();
                                    } else {
                                        if !is_authorized {
                                            log::debug!("Clipboard message from client peer, but not authorized");
                                            continue;
                                        }
                                        let conn_id = self.conn_id;
                                        let _ = ContextSend::proc(|context| -> ResultType<()> {
                                            context.server_clip_file(conn_id, _clip)
                                                .map_err(|e| e.into())
                                        });
                                    }
                                }
                                Data::ClipboardFileEnabled(_enabled) => {
                                    #[cfg(target_os = "windows")]
                                    {
                                        self.file_transfer_enabled_peer = _enabled;
                                    }
                                    #[cfg(any(windows, feature = "unix-file-copy-paste"))]
                                    if !_enabled {
                                        drop_target.cancel();
                                    }
                                }
                                Data::Theme(dark) => {
                                    self.cm.change_theme(dark);
                                }
                                Data::Language(lang) => {
                                    LocalConfig::set_option("lang".to_owned(), lang);
                                    self.cm.change_language();
                                }
                                Data::DataPortableService(ipc::DataPortableService::CmShowElevation(show)) => {
                                    self.cm.show_elevation(show);
                                }
                                Data::StartVoiceCall => {
                                    self.cm.voice_call_started(self.conn_id);
                                }
                                Data::VoiceCallIncoming => {
                                    self.cm.voice_call_incoming(self.conn_id);
                                }
                                Data::CloseVoiceCall(reason) => {
                                    self.cm.voice_call_closed(self.conn_id, reason.as_str());
                                }
                                #[cfg(target_os = "windows")]
                                Data::ClipboardNonFile(_) => {
                                    self.attaching = None;
                                    match crate::clipboard::check_clipboard_cm() {
                                        Ok(multi_clipoards) => {
                                            let mut raw_contents = bytes::BytesMut::new();
                                            let mut main_data = vec![];
                                            for c in multi_clipoards.clipboards.into_iter() {
                                                let content_len = c.content.len();
                                                let (content, next_raw) = {
                                                    // TODO: find out a better threshold
                                                    if content_len > 1024 * 3 {
                                                        raw_contents.extend(c.content);
                                                        (bytes::Bytes::new(), true)
                                                    } else {
                                                        (c.content, false)
                                                    }
                                                };
                                                main_data.push(ClipboardNonFile {
                                                    compress: c.compress,
                                                    content,
                                                    content_len,
                                                    next_raw,
                                                    width: c.width,
                                                    height: c.height,
                                                    format: c.format.value(),
                                                    special_name: c.special_name,
                                                });
                                            }
                                            allow_err!(self.stream.send(&Data::ClipboardNonFile(Some(("".to_owned(), main_data)))).await);
                                            if !raw_contents.is_empty() {
                                                allow_err!(self.stream.send_raw(raw_contents.into()).await);
                                            }
                                        }
                                        Err(e) => {
                                            log::debug!("Failed to get clipboard content. {}", e);
                                            allow_err!(self.stream.send(&Data::ClipboardNonFile(Some((format!("{}", e), vec![])))).await);
                                        }
                                    }
                                }
                                _ => {

                                }
                            }
                        }
                        _ => {}
                    }
                }
                Some(data) = self.rx.recv() => {
                    // For FileBlockFromCM, data is sent separately via send_raw (data field has #[serde(skip)]).
                    // This avoids JSON encoding overhead for large binary data.
                    // This mirrors the WriteBlock pattern in start_ipc (see rx_to_cm handler).
                    //
                    // Note: Empty data (for empty files) is correctly handled. BytesCodec with raw=false
                    // (the default for IPC connections) adds a length prefix, so send_raw(Bytes::new())
                    // sends a 1-byte frame that next_raw() can correctly receive as empty data.
                    if let Data::FileBlockFromCM { id, file_num, ref data, compressed, conn_id } = data {
                        // Send metadata first (data field is skipped by serde), then raw data bytes
                        if let Err(e) = self.stream.send(&Data::FileBlockFromCM {
                            id,
                            file_num,
                            data: bytes::Bytes::new(), // placeholder, skipped by serde
                            compressed,
                            conn_id,
                        }).await {
                            log::error!("error sending FileBlockFromCM metadata: {}", e);
                            break;
                        }
                        if let Err(e) = self.stream.send_raw(data.clone()).await {
                            log::error!("error sending FileBlockFromCM data: {}", e);
                            break;
                        }
                        continue;
                    }
                    if let Err(e) = self.stream.send(&data).await {
                        log::error!("error encountered in IPC task, quitting: {}", e);
                        break;
                    }
                    match &data {
                        Data::SwitchPermission{name: _name, enabled: _enabled} => {
                            #[cfg(any(windows, feature = "unix-file-copy-paste"))]
                            if _name == "file" {
                                self.file_transfer_enabled = *_enabled;
                            } else if _name == "keyboard" {
                                self.keyboard_enabled = *_enabled;
                            }
                            #[cfg(any(windows, feature = "unix-file-copy-paste"))]
                            if !*_enabled && (_name == "file" || _name == "keyboard") {
                                drop_target.cancel();
                            }
                        }
                        Data::Authorize => {
                            self.running = true;
                            break;
                        }
                        _ => {
                        }
                    }
                },
                clip_file = rx_clip.recv() => match clip_file {
                    Some(_clip) => {
                        #[cfg(target_os = "windows")]
                        {
                            let is_stopping_allowed = _clip.is_stopping_allowed();
                            let is_clipboard_enabled = ContextSend::is_enabled();
                            let file_transfer_enabled = self.file_transfer_enabled;
                            let file_transfer_enabled_peer = self.file_transfer_enabled_peer;
                            let stop = is_stopping_allowed && !(is_clipboard_enabled && file_transfer_enabled && file_transfer_enabled_peer);
                            log::debug!(
                                "Process clipboard message from clip, stop: {}, is_stopping_allowed: {}, is_clipboard_enabled: {}, file_transfer_enabled: {}, file_transfer_enabled_peer: {}",
                                stop, is_stopping_allowed, is_clipboard_enabled, file_transfer_enabled, file_transfer_enabled_peer);
                            if stop {
                                ContextSend::set_is_stopped();
                            } else {
                                if _clip.is_beginning_message() && crate::get_builtin_option(OPTION_ONE_WAY_FILE_TRANSFER) == "Y" {
                                    // If one way file transfer is enabled, don't send clipboard file to client
                                    // Don't call `ContextSend::set_is_stopped()`, because it will stop bidirectional file copy&paste.
                                } else {
                                    allow_err!(self.tx.send(Data::ClipboardFile(_clip)));
                                }
                            }
                        }
                    }
                    None => {
                        //
                    }
                },
                Some(job_log) = rx_log.recv() => {
                    self.cm.ui_handler.file_transfer_log("transfer", &job_log);
                }
                _ = async {
                    if !self.pipelined {
                        file_timer.tick().await;
                    }
                }, if can_read && self.blocks_in_flight < MAX_BLOCKS_IN_FLIGHT => {
                    // Read only after select! chooses this branch, so a control
                    // message cannot cancel a partially completed file read.
                    let (sent, final_log) = handle_read_jobs_tick(&mut self.read_jobs, &self.tx, self.conn_id).await;
                    if sent && self.pipelined {
                        self.blocks_in_flight += 1;
                    }
                    if !sent || last_progress.elapsed() >= Duration::from_millis(100) {
                        last_progress = Instant::now();
                        let log = final_log.unwrap_or_else(|| fs::serialize_transfer_jobs(&self.read_jobs));
                        self.cm.ui_handler.file_transfer_log("transfer", &log);
                    }
                }
            }
        }
    }

    async fn ipc_task(stream: Connection, cm: ConnectionManager<T>, attaching: std::sync::Arc<()>) {
        log::debug!("ipc task begin");
        let (tx, rx) = mpsc::unbounded_channel::<Data>();
        let mut task_runner = Self {
            stream,
            cm,
            tx,
            rx,
            close: true,
            running: true,
            conn_id: 0,
            #[cfg(any(windows, feature = "unix-file-copy-paste"))]
            keyboard_enabled: false,
            #[cfg(any(windows, feature = "unix-file-copy-paste"))]
            file_transfer_enabled: false,
            #[cfg(target_os = "windows")]
            file_transfer_enabled_peer: false,
            read_jobs: Vec::new(),
            pipelined: false,
            blocks_in_flight: 0,
            attaching: Some(attaching),
        };

        while task_runner.running {
            task_runner.run().await;
        }
        if task_runner.conn_id > 0 {
            task_runner
                .cm
                .remove_connection(task_runner.conn_id, task_runner.close);
        }
        log::debug!("ipc task end");
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
type StopRequest = tokio::sync::oneshot::Sender<bool>;

#[cfg(not(any(target_os = "android", target_os = "ios")))]
lazy_static::lazy_static! {
    static ref STOP_IPC: std::sync::Mutex<Option<UnboundedSender<StopRequest>>> = Default::default();
}

/// Has to be asked before the window closes because no session is left. False if one has come in
/// meanwhile: the window stays. After true no session can attach any more, so that the server
/// starts a new connection manager for the next one instead of losing it with this process.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn stop_ipc_if_idle() -> bool {
    let Some(stop) = STOP_IPC.lock().unwrap().clone() else {
        return true;
    };
    let (tx, rx) = tokio::sync::oneshot::channel();
    stop.send(tx).ok();
    // Without an answer nobody is listening any more.
    rx.blocking_recv().unwrap_or(true)
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
#[tokio::main(flavor = "current_thread")]
pub async fn start_ipc<T: InvokeUiCM>(cm: ConnectionManager<T>) {
    #[cfg(target_os = "windows")]
    {
        let enabled = crate::Connection::is_permission_enabled_locally(OPTION_ENABLE_FILE_TRANSFER);
        let mut lock = crate::ui_interface::IS_FILE_TRANSFER_ENABLED
            .lock()
            .unwrap();
        ContextSend::enable(enabled);
        *lock = Some(enabled);
    }
    match ipc::new_listener("_cm").await {
        Ok(incoming) => {
            // The window closes then, which ends the process.
            return accept_sessions(incoming, cm).await;
        }
        Err(err) => {
            log::error!("Failed to start cm ipc server: {}", err);
        }
    }
    quit_cm();
}

/// Returns when `stop_ipc_if_idle` has been answered with true.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
async fn accept_sessions<T: InvokeUiCM>(
    mut incoming: parity_tokio_ipc::Incoming,
    cm: ConnectionManager<T>,
) {
    let (tx_stop, mut rx_stop) = mpsc::unbounded_channel::<StopRequest>();
    *STOP_IPC.lock().unwrap() = Some(tx_stop);
    let attaching = std::sync::Arc::new(());
    loop {
        tokio::select! {
            biased;
            Some(result) = incoming.next() => match result {
                Ok(stream) => {
                    log::debug!("Got new connection");
                    tokio::spawn(IpcTaskRunner::<T>::ipc_task(
                        Connection::new(stream),
                        cm.clone(),
                        attaching.clone(),
                    ));
                }
                Err(err) => {
                    log::error!("Couldn't get cm client: {:?}", err);
                }
            },
            Some(reply) = rx_stop.recv() => {
                let idle = std::sync::Arc::strong_count(&attaching) == 1
                    && CLIENTS.read().unwrap().values().all(|c| c.disconnected);
                // The last X11 connection can close before its FUSE worker has unmounted.
                #[cfg(all(target_os = "linux", feature = "unix-file-copy-paste"))]
                let idle = idle && !clipboard::platform::file_drop::drop_in_progress();
                if idle {
                    drop(incoming);
                    reply.send(true).ok();
                    return;
                }
                reply.send(false).ok();
            }
        }
    }
}

#[cfg(target_os = "android")]
#[tokio::main(flavor = "current_thread")]
pub async fn start_listen<T: InvokeUiCM>(
    cm: ConnectionManager<T>,
    mut rx: mpsc::UnboundedReceiver<Data>,
    tx: mpsc::UnboundedSender<Data>,
) {
    let mut current_id = 0;
    let mut write_jobs: Vec<fs::TransferJob> = Vec::new();
    loop {
        match rx.recv().await {
            Some(Data::Login {
                id,
                is_file_transfer,
                is_view_camera,
                is_terminal,
                port_forward,
                peer_id,
                name,
                avatar,
                authorized,
                keyboard,
                clipboard,
                audio,
                file,
                restart,
                recording,
                block_input,
                privacy_mode,
                from_switch,
                ..
            }) => {
                current_id = id;
                cm.add_connection(
                    id,
                    is_file_transfer,
                    is_view_camera,
                    is_terminal,
                    port_forward,
                    peer_id,
                    name,
                    avatar,
                    authorized,
                    keyboard,
                    clipboard,
                    audio,
                    file,
                    restart,
                    recording,
                    block_input,
                    privacy_mode,
                    from_switch,
                    tx.clone(),
                );
            }
            Some(Data::ChatMessage { text }) => {
                cm.new_message(current_id, text);
            }
            Some(Data::FS(fs)) => {
                // Android doesn't need CM-side file reading (no need_validate_file_read_access)
                let mut read_jobs_placeholder: Vec<fs::TransferJob> = Vec::new();
                handle_fs(
                    fs,
                    &mut write_jobs,
                    &mut read_jobs_placeholder,
                    &tx,
                    None,
                    current_id,
                )
                .await;
            }
            Some(Data::Close) => {
                break;
            }
            Some(Data::StartVoiceCall) => {
                cm.voice_call_started(current_id);
            }
            Some(Data::VoiceCallIncoming) => {
                cm.voice_call_incoming(current_id);
            }
            Some(Data::CloseVoiceCall(reason)) => {
                cm.voice_call_closed(current_id, reason.as_str());
            }
            None => {
                break;
            }
            _ => {}
        }
    }
    cm.remove_connection(current_id, true);
    for job in &mut write_jobs {
        if let Err(error) = job.cancel_document().await {
            const CLEANUP_ERROR_LOG_INTERVAL: std::time::Duration =
                std::time::Duration::from_secs(60);
            hbb_common::throttled_log!(
                CLEANUP_ERROR_LOG_INTERVAL,
                warn,
                "Failed to clean up document transfer {} on disconnect: {}",
                job.id(),
                error
            );
        }
    }
}

#[cfg(not(any(target_os = "ios")))]
async fn handle_fs(
    fs: ipc::FS,
    write_jobs: &mut Vec<fs::TransferJob>,
    read_jobs: &mut Vec<fs::TransferJob>,
    tx: &UnboundedSender<Data>,
    tx_log: Option<&UnboundedSender<String>>,
    _conn_id: i32,
) {
    // Android is scoped-storage only, so every peer supplied path has to stay inside the
    // app workspace. This is the filesystem boundary, keep it enforced here even though
    // `Connection` rejects out-of-workspace requests earlier as well.
    #[cfg(target_os = "android")]
    {
        // (path, job id, file num, allow empty) of the peer supplied path this message
        // acts on.
        let checked: Option<(&str, i32, i32, bool)> = match &fs {
            ipc::FS::ReadEmptyDirs { dir, .. } => Some((dir.as_str(), -1, -1, false)),
            ipc::FS::ReadDir { dir, .. } => Some((dir.as_str(), -1, -1, true)),
            ipc::FS::RemoveDir { path, id, .. } | ipc::FS::CreateDir { path, id } => {
                Some((path.as_str(), *id, 0, false))
            }
            ipc::FS::Rename { path, id, .. } => Some((path.as_str(), *id, 0, false)),
            ipc::FS::RemoveFile { path, id, file_num } => {
                Some((path.as_str(), *id, *file_num, false))
            }
            ipc::FS::ReadAllFiles { path, id, .. } => Some((path.as_str(), *id, -1, false)),
            ipc::FS::NewWrite {
                path, id, file_num, ..
            }
            | ipc::FS::ReadFile {
                path, id, file_num, ..
            } => Some((path.as_str(), *id, *file_num, false)),
            _ => None,
        };
        if let Some((path, id, file_num, allow_empty)) = checked {
            if !crate::common::is_peer_path_allowed_async(path, allow_empty).await {
                log::warn!("Reject file operation outside the app workspace: {}", path);
                if id >= 0 {
                    send_raw(fs::new_error(id, "Permission denied", file_num), tx);
                }
                return;
            }
        }
        if let ipc::FS::Rename { path, new_name, id } = &fs {
            let destination = std::path::Path::new(path)
                .parent()
                .map(|parent| parent.join(new_name));
            let allowed = match destination.as_deref().and_then(std::path::Path::to_str) {
                Some(path) => crate::common::is_peer_path_allowed_async(path, false).await,
                None => false,
            };
            if !allowed {
                log::warn!(
                    "Reject rename destination outside the app workspace: {:?}",
                    destination
                );
                send_raw(fs::new_error(*id, "Permission denied", 0), tx);
                return;
            }
        }
    }
    match fs {
        ipc::FS::ReadEmptyDirs {
            dir,
            include_hidden,
        } => {
            read_empty_dirs(&dir, include_hidden, tx).await;
        }
        ipc::FS::ReadDir {
            dir,
            include_hidden,
        } => {
            read_dir(&dir, include_hidden, tx).await;
        }
        ipc::FS::RemoveDir {
            path,
            id,
            recursive,
        } => {
            remove_dir(path, id, recursive, tx).await;
        }
        ipc::FS::RemoveFile { path, id, file_num } => {
            remove_file(path, id, file_num, tx).await;
        }
        ipc::FS::CreateDir { path, id } => {
            create_dir(path, id, tx).await;
        }
        ipc::FS::NewWrite {
            path,
            id,
            file_num,
            mut files,
            overwrite_detection,
            total_size,
            conn_id,
        } => {
            // Convert files to FileEntry
            let file_entries: Vec<FileEntry> = files
                .drain(..)
                .map(|f| FileEntry {
                    name: f.0,
                    modified_time: f.1,
                    ..Default::default()
                })
                .collect();

            // cm has no show_hidden context
            // dummy remote, show_hidden, is_remote
            let mut job = fs::TransferJob::new_write(
                id,
                fs::JobType::Generic,
                "".to_string(),
                fs::DataSource::FilePath(PathBuf::from(&path)),
                file_num,
                false,
                false,
                overwrite_detection,
            );
            if let Err(e) = job.set_files(file_entries) {
                log::warn!("Reject unsafe transfer file list for {}: {}", path, e);
                send_raw(fs::new_error(id, e, file_num), tx);
                return;
            }
            job.total_size = total_size;
            job.conn_id = conn_id;
            write_jobs.push(job);
        }
        ipc::FS::CancelWrite { id } => {
            if let Some(job) = fs::remove_job(id, write_jobs) {
                #[cfg(target_os = "android")]
                let mut job = job;
                #[cfg(target_os = "android")]
                if let Err(error) = job.cancel_document().await {
                    send_raw(fs::new_error(id, error, job.file_num()), tx);
                }
                job.remove_download_file();
                if let Some(tx) = tx_log {
                    if let Err(e) = tx.send(serialize_transfer_job(&job, false, true, "")) {
                        log::error!("error sending transfer job log via IPC: {}", e);
                    }
                }
            }
        }
        ipc::FS::WriteDone { id, file_num } => {
            if let Some(job) = fs::remove_job(id, write_jobs) {
                #[cfg(target_os = "android")]
                let mut job = job;
                #[cfg(target_os = "android")]
                if let Err(error) = job.finish_document().await {
                    send_raw(fs::new_error(id, error, file_num), tx);
                    return;
                }
                if let Err(err) = job.finish_upload_file() {
                    let err = err.to_string();
                    tx_log.map(|tx| tx.send(serialize_transfer_job(&job, false, false, &err)));
                    send_raw(fs::new_error(id, err, file_num), tx);
                    return;
                }
                send_raw(fs::new_done(id, file_num), tx);
                tx_log.map(|tx| tx.send(serialize_transfer_job(&job, true, false, "")));
            }
        }
        ipc::FS::WriteError { id, file_num, err } => {
            if let Some(job) = fs::remove_job(id, write_jobs) {
                #[cfg(target_os = "android")]
                let mut job = job;
                #[cfg(target_os = "android")]
                if let Err(error) = job.cancel_document().await {
                    const CLEANUP_ERROR_LOG_INTERVAL: std::time::Duration =
                        std::time::Duration::from_secs(60);
                    hbb_common::throttled_log!(
                        CLEANUP_ERROR_LOG_INTERVAL,
                        warn,
                        "Failed to clean up document transfer {}: {}",
                        id,
                        error
                    );
                }
                tx_log.map(|tx| tx.send(serialize_transfer_job(&job, false, false, &err)));
                send_raw(fs::new_error(job.id(), err, file_num), tx);
            }
        }
        ipc::FS::WriteBlock {
            id,
            file_num,
            data,
            compressed,
        } => {
            if let Some(job) = fs::get_job(id, write_jobs) {
                if let Err(err) = job
                    .write(FileTransferBlock {
                        id,
                        file_num,
                        data,
                        compressed,
                        ..Default::default()
                    })
                    .await
                {
                    send_raw(fs::new_error(id, err, file_num), &tx);
                }
            }
        }
        ipc::FS::CheckDigest {
            id,
            file_num,
            file_size,
            last_modified,
            is_upload,
            is_resume,
        } => {
            if let Some(job) = fs::get_job(id, write_jobs) {
                let mut req = FileTransferSendConfirmRequest {
                    id,
                    file_num,
                    union: Some(file_transfer_send_confirm_request::Union::OffsetBlk(0)),
                    ..Default::default()
                };
                let digest = FileTransferDigest {
                    id,
                    file_num,
                    last_modified,
                    file_size,
                    ..Default::default()
                };
                if let Some(file) = job.files().get(file_num as usize) {
                    if let fs::DataSource::FilePath(p) = &job.data_source {
                        let path = get_string(&fs::TransferJob::join(p, &file.name));
                        #[cfg(target_os = "android")]
                        let digest_result = if fs::android::is_path(path.as_ref()) {
                            spawn_blocking(move || {
                                is_write_need_confirmation(is_resume, &path, &digest)
                            })
                            .await
                            .map_err(hbb_common::anyhow::Error::from)
                            .and_then(|result| result)
                        } else {
                            is_write_need_confirmation(is_resume, &path, &digest)
                        };
                        #[cfg(not(target_os = "android"))]
                        let digest_result = is_write_need_confirmation(is_resume, &path, &digest);
                        match digest_result {
                            Ok(digest_result) => {
                                job.set_digest(file_size, last_modified);
                                match digest_result {
                                    DigestCheckResult::IsSame => {
                                        req.set_skip(true);
                                        let msg_out = new_send_confirm(req);
                                        send_raw(msg_out, &tx);
                                    }
                                    DigestCheckResult::NeedConfirm(mut digest) => {
                                        // upload to server, but server has the same file, request
                                        digest.is_upload = is_upload;
                                        let mut msg_out = Message::new();
                                        let mut fr = FileResponse::new();
                                        fr.set_digest(digest);
                                        msg_out.set_file_response(fr);
                                        send_raw(msg_out, &tx);
                                    }
                                    DigestCheckResult::NoSuchFile => {
                                        let msg_out = new_send_confirm(req);
                                        send_raw(msg_out, &tx);
                                    }
                                }
                            }
                            Err(err) => {
                                send_raw(fs::new_error(id, err, file_num), &tx);
                            }
                        }
                    }
                }
            }
        }
        ipc::FS::SendConfirm(bytes) => {
            if let Ok(r) = FileTransferSendConfirmRequest::parse_from_bytes(&bytes) {
                if let Some(job) = fs::get_job(r.id, write_jobs) {
                    job.confirm(&r).await;
                }
            }
        }
        ipc::FS::Rename { id, path, new_name } => {
            rename_file(path, new_name, id, tx).await;
        }
        ipc::FS::ReadFile {
            path,
            id,
            file_num,
            include_hidden,
            conn_id,
            overwrite_detection,
            skip_unreadable,
            ..
        } => {
            start_read_job(
                path,
                file_num,
                include_hidden,
                id,
                conn_id,
                overwrite_detection,
                read_jobs,
                tx,
            )
            .await;
            if let Some(job) = fs::get_job(id, read_jobs) {
                job.skip_unreadable = skip_unreadable;
            }
        }
        // Cancel an ongoing read job (file transfer from server to client).
        // Note: This only cancels jobs in `read_jobs`. It does NOT cancel `ReadAllFiles`
        // operations, which are one-shot directory scans that complete quickly and don't
        // have persistent job tracking.
        ipc::FS::CancelRead { id, conn_id: _ } => {
            if let Some(job) = fs::remove_job(id, read_jobs) {
                if let Some(tx) = tx_log {
                    if let Err(e) = tx.send(serialize_transfer_job(&job, false, true, "")) {
                        log::error!("error sending transfer job log via IPC: {}", e);
                    }
                }
            }
        }
        ipc::FS::SendConfirmForRead {
            id,
            file_num,
            skip,
            offset_blk,
            conn_id: _,
        } => {
            if let Some(job) = fs::get_job(id, read_jobs) {
                // Accept only the first reply to a pending file digest.
                if !job.file_is_waiting() || job.file_confirmed() {
                    return;
                }
                let req = FileTransferSendConfirmRequest {
                    id,
                    file_num,
                    union: if skip {
                        Some(file_transfer_send_confirm_request::Union::Skip(true))
                    } else {
                        Some(file_transfer_send_confirm_request::Union::OffsetBlk(
                            offset_blk,
                        ))
                    },
                    ..Default::default()
                };
                job.confirm(&req).await;
            }
        }
        // Recursively list all files in a directory.
        // This is a one-shot operation that cannot be cancelled via CancelRead.
        // The operation typically completes quickly as it only reads directory metadata,
        // not file contents. File count is limited by `check_file_count_limit()`.
        ipc::FS::ReadAllFiles {
            path,
            id,
            include_hidden,
            conn_id,
        } => {
            read_all_files(path, include_hidden, id, conn_id, tx).await;
        }
        _ => {}
    }
}

/// Start a read job in CM for file transfer from server to client (Windows only).
///
/// This creates a `TransferJob` using `new_read()`, validates it, and sends the
/// initial file list back to Connection via IPC.
///
/// NOTE: This is the CM-side equivalent of `create_and_start_read_job()` in
/// `src/server/connection.rs`. On non-Windows platforms, Connection handles
/// read jobs directly. Both use `TransferJob::new_read()` with similar logic.
/// When modifying job creation or validation, ensure both paths stay in sync.
#[cfg(not(any(target_os = "ios")))]
async fn start_read_job(
    path: String,
    file_num: i32,
    include_hidden: bool,
    id: i32,
    conn_id: i32,
    overwrite_detection: bool,
    read_jobs: &mut Vec<fs::TransferJob>,
    tx: &UnboundedSender<Data>,
) {
    let path_clone = path.clone();
    let result = spawn_blocking(move || -> ResultType<fs::TransferJob> {
        let data_source = fs::DataSource::FilePath(PathBuf::from(&path));
        fs::TransferJob::new_read(
            id,
            fs::JobType::Generic,
            "".to_string(),
            data_source,
            file_num,
            include_hidden,
            true,
            overwrite_detection,
        )
    })
    .await;

    match result {
        Ok(Ok(mut job)) => {
            // Optional: enforce file count limit for CM-side jobs to avoid
            // excessive I/O. This is applied on the job's file list produced
            // by `new_read`, similar to how AllFiles uses the same helper.
            if let Err(msg) = check_file_count_limit(job.files().len()) {
                if let Err(e) = tx.send(Data::ReadJobInitResult {
                    id,
                    file_num,
                    include_hidden,
                    conn_id,
                    result: Err(msg),
                }) {
                    log::error!("error sending ReadJobInitResult via IPC: {}", e);
                }
                return;
            }

            // Build FileDirectory from the job's file list and serialize
            let files = job.files().to_owned();
            let mut dir = FileDirectory::new();
            dir.id = id;
            dir.path = path_clone.clone();
            dir.entries = files.clone().into();

            let dir_bytes = match dir.write_to_bytes() {
                Ok(bytes) => bytes,
                Err(e) => {
                    if let Err(e) = tx.send(Data::ReadJobInitResult {
                        id,
                        file_num,
                        include_hidden,
                        conn_id,
                        result: Err(format!("serialize failed: {}", e)),
                    }) {
                        log::error!("error sending ReadJobInitResult via IPC: {}", e);
                    }
                    return;
                }
            };

            if let Err(e) = tx.send(Data::ReadJobInitResult {
                id,
                file_num,
                include_hidden,
                conn_id,
                result: Ok(dir_bytes),
            }) {
                log::error!("error sending ReadJobInitResult via IPC: {}", e);
            }

            // Attach connection id so CM can route read blocks back correctly
            job.conn_id = conn_id;
            read_jobs.push(job);
        }
        Ok(Err(e)) => {
            if let Err(e) = tx.send(Data::ReadJobInitResult {
                id,
                file_num,
                include_hidden,
                conn_id,
                result: Err(format!("validation failed: {}", e)),
            }) {
                log::error!("error sending ReadJobInitResult via IPC: {}", e);
            }
        }
        Err(e) => {
            if let Err(e) = tx.send(Data::ReadJobInitResult {
                id,
                file_num,
                include_hidden,
                conn_id,
                result: Err(format!("validation task failed: {}", e)),
            }) {
                log::error!("error sending ReadJobInitResult via IPC: {}", e);
            }
        }
    }
}

/// Return whether a block was queued for IPC and any final progress update.
///
/// NOTE: This is the CM-side equivalent of `handle_read_jobs()` in
/// `libs/base/src/fs.rs`. The logic mirrors that implementation
/// but communicates via IPC instead of direct network stream.
/// When modifying job processing logic, ensure both implementations stay in sync.
#[cfg(not(any(target_os = "ios")))]
async fn handle_read_jobs_tick(
    jobs: &mut Vec<fs::TransferJob>,
    tx: &UnboundedSender<Data>,
    conn_id: i32,
) -> (bool, Option<String>) {
    let mut finished = Vec::new();
    let mut sent = false;
    let mut final_log = None;

    for job in jobs.iter_mut() {
        if job.is_last_job {
            continue;
        }

        if job.skip_unreadable {
            for (file_num, err) in job.skip_unreadable_files().await {
                if let Err(e) = tx.send(Data::FileReadSkipped {
                    id: job.id,
                    file_num,
                    err,
                    conn_id,
                }) {
                    log::error!("error sending FileReadSkipped via IPC: {}", e);
                }
            }
        }
        // Initialize data stream if needed (opens file, sends digest for overwrite detection)
        if let Err(err) = init_read_job_for_cm(job, tx, conn_id).await {
            // The job leaves the list, so its row would never get a final state.
            final_log = Some(serialize_transfer_job(job, false, false, &err.to_string()));
            if let Err(e) = tx.send(Data::FileReadError {
                id: job.id,
                file_num: job.file_num(),
                err: format!("{}", err),
                conn_id,
            }) {
                log::error!("error sending FileReadError via IPC: {}", e);
            }
            finished.push(job.id);
            // The caller forwards the log only on a tick that sent no block.
            break;
        }

        // Read a block from the file
        match job.read().await {
            Err(err) => {
                final_log = Some(serialize_transfer_job(job, false, false, &err.to_string()));
                if let Err(e) = tx.send(Data::FileReadError {
                    id: job.id,
                    file_num: job.file_num(),
                    err: format!("{}", err),
                    conn_id,
                }) {
                    log::error!("error sending FileReadError via IPC: {}", e);
                }
                // Mark job as finished to prevent infinite retries.
                // Connection side will have already removed cm_read_job_ids
                // after receiving FileReadError, so continuing would be pointless.
                finished.push(job.id);
            }
            Ok(Some(block)) => {
                if let Err(e) = tx.send(Data::FileBlockFromCM {
                    id: block.id,
                    file_num: block.file_num,
                    data: block.data,
                    compressed: block.compressed,
                    conn_id,
                }) {
                    log::error!("error sending FileBlockFromCM via IPC: {}", e);
                } else {
                    sent = true;
                }
            }
            Ok(None) => {
                if job.job_completed() {
                    finished.push(job.id);
                    // A throttled snapshot may have missed the last block. Capture
                    // the job here, before it disappears from the active list.
                    match job.job_error() {
                        Some(err) => {
                            final_log = Some(serialize_transfer_job(job, false, false, &err));
                            if let Err(e) = tx.send(Data::FileReadError {
                                id: job.id,
                                file_num: job.file_num(),
                                err,
                                conn_id,
                            }) {
                                log::error!("error sending FileReadError via IPC: {}", e);
                            }
                        }
                        None => {
                            final_log = Some(serialize_transfer_job(job, true, false, ""));
                            if let Err(e) = tx.send(Data::FileReadDone {
                                id: job.id,
                                file_num: job.file_num(),
                                conn_id,
                            }) {
                                log::error!("error sending FileReadDone via IPC: {}", e);
                            }
                        }
                    }
                }
                // else: waiting for confirmation from peer
            }
        }
        // Break to handle jobs one by one.
        break;
    }

    for id in finished {
        let _ = fs::remove_job(id, jobs);
    }

    (sent, final_log)
}

/// Initialize a read job's data stream and handle digest sending for overwrite detection.
///
/// NOTE: This is the CM-side equivalent of `TransferJob::init_data_stream()` in
/// `libs/base/src/fs.rs`. It calls `init_data_stream_for_cm()` and sends
/// digest via IPC instead of direct network stream.
/// When modifying initialization or digest logic, ensure both paths stay in sync.
#[cfg(not(any(target_os = "ios")))]
async fn init_read_job_for_cm(
    job: &mut fs::TransferJob,
    tx: &UnboundedSender<Data>,
    conn_id: i32,
) -> ResultType<()> {
    // Initialize data stream and get digest info if overwrite detection is needed
    match job.init_data_stream_for_cm().await? {
        Some((last_modified, file_size)) => {
            // Send digest via IPC for overwrite detection
            if let Err(e) = tx.send(Data::FileDigestFromCM {
                id: job.id,
                file_num: job.file_num(),
                last_modified,
                file_size,
                is_resume: job.is_resume,
                conn_id,
            }) {
                log::error!("error sending FileDigestFromCM via IPC: {}", e);
            }
        }
        None => {
            // Job done or already initialized, nothing to do
        }
    }
    Ok(())
}

#[cfg(not(any(target_os = "ios")))]
async fn read_all_files(
    path: String,
    include_hidden: bool,
    id: i32,
    conn_id: i32,
    tx: &UnboundedSender<Data>,
) {
    let path_clone = path.clone();
    let result = spawn_blocking(move || fs::get_recursive_files(&path, include_hidden)).await;

    let result = match result {
        Ok(Ok(files)) => {
            // Check file count limit to prevent excessive I/O and resource usage
            if let Err(msg) = check_file_count_limit(files.len()) {
                Err(msg)
            } else {
                // Serialize FileDirectory to protobuf bytes
                let mut fd = FileDirectory::new();
                fd.id = id;
                fd.path = path_clone.clone();
                fd.entries = files.into();
                match fd.write_to_bytes() {
                    Ok(bytes) => Ok(bytes),
                    Err(e) => Err(format!("serialize failed: {}", e)),
                }
            }
        }
        Ok(Err(e)) => Err(format!("{}", e)),
        Err(e) => Err(format!("task failed: {}", e)),
    };

    if let Err(e) = tx.send(Data::AllFilesResult {
        id,
        conn_id,
        path: path_clone,
        result,
    }) {
        log::error!("error sending AllFilesResult via IPC: {}", e);
    }
}

#[cfg(not(any(target_os = "ios")))]
async fn read_empty_dirs(dir: &str, include_hidden: bool, tx: &UnboundedSender<Data>) {
    let path = dir.to_owned();
    let path_clone = dir.to_owned();

    if let Ok(Ok(fds)) =
        spawn_blocking(move || fs::get_empty_dirs_recursive(&path, include_hidden)).await
    {
        let mut msg_out = Message::new();
        let mut file_response = FileResponse::new();
        file_response.set_empty_dirs(ReadEmptyDirsResponse {
            path: path_clone,
            empty_dirs: fds,
            ..Default::default()
        });
        msg_out.set_file_response(file_response);
        send_raw(msg_out, tx);
    }
}

#[cfg(not(any(target_os = "ios")))]
async fn read_dir(dir: &str, include_hidden: bool, tx: &UnboundedSender<Data>) {
    let path = {
        if dir.is_empty() {
            #[cfg(target_os = "android")]
            let home = fs::get_path(&fs::get_home_as_string());
            #[cfg(not(target_os = "android"))]
            let home = Config::get_home();
            home
        } else {
            fs::get_path(dir)
        }
    };
    let result = spawn_blocking(move || fs::read_dir(&path, include_hidden)).await;
    let msg_out = match result {
        Ok(Ok(fd)) => {
            let mut msg_out = Message::new();
            let mut file_response = FileResponse::new();
            file_response.set_dir(fd);
            msg_out.set_file_response(file_response);
            msg_out
        }
        Ok(Err(err)) => fs::new_error(0, err, -1),
        Err(err) => fs::new_error(0, err, -1),
    };
    send_raw(msg_out, tx);
}

#[cfg(not(any(target_os = "ios")))]
async fn handle_result<F: std::fmt::Display, S: std::fmt::Display>(
    res: std::result::Result<std::result::Result<(), F>, S>,
    id: i32,
    file_num: i32,
    tx: &UnboundedSender<Data>,
) {
    match res {
        Err(err) => {
            send_raw(fs::new_error(id, err, file_num), tx);
        }
        Ok(Err(err)) => {
            send_raw(fs::new_error(id, err, file_num), tx);
        }
        Ok(Ok(())) => {
            send_raw(fs::new_done(id, file_num), tx);
        }
    }
}

#[cfg(not(any(target_os = "ios")))]
async fn remove_file(path: String, id: i32, file_num: i32, tx: &UnboundedSender<Data>) {
    handle_result(
        spawn_blocking(move || fs::remove_file(&path)).await,
        id,
        file_num,
        tx,
    )
    .await;
}

#[cfg(not(any(target_os = "ios")))]
async fn create_dir(path: String, id: i32, tx: &UnboundedSender<Data>) {
    handle_result(
        spawn_blocking(move || fs::create_dir(&path)).await,
        id,
        0,
        tx,
    )
    .await;
}

#[cfg(not(any(target_os = "ios")))]
async fn rename_file(path: String, new_name: String, id: i32, tx: &UnboundedSender<Data>) {
    handle_result(
        spawn_blocking(move || fs::rename_file(&path, &new_name)).await,
        id,
        0,
        tx,
    )
    .await;
}

#[cfg(not(any(target_os = "ios")))]
async fn remove_dir(path: String, id: i32, recursive: bool, tx: &UnboundedSender<Data>) {
    let path = fs::get_path(&path);
    handle_result(
        spawn_blocking(move || {
            #[cfg(target_os = "android")]
            if fs::android::is_path(&path) {
                return if recursive {
                    fs::android::remove_empty_tree(&fs::get_string(&path))
                } else {
                    fs::android::remove_empty_dir(&fs::get_string(&path))
                };
            }
            if recursive {
                fs::remove_all_empty_dir(&path)
            } else {
                std::fs::remove_dir(&path).map_err(|err| err.into())
            }
        })
        .await,
        id,
        0,
        tx,
    )
    .await;
}

#[cfg(not(any(target_os = "ios")))]
fn send_raw(msg: Message, tx: &UnboundedSender<Data>) {
    match msg.write_to_bytes() {
        Ok(bytes) => {
            allow_err!(tx.send(Data::RawMessage(bytes)));
        }
        err => allow_err!(err),
    }
}

#[cfg(windows)]
fn cm_inner_send(id: i32, data: Data) {
    let lock = CLIENTS.read().unwrap();
    if id != 0 {
        if let Some(s) = lock.get(&id) {
            allow_err!(s.tx.send(data));
        }
    } else {
        for s in lock.values() {
            allow_err!(s.tx.send(data.clone()));
        }
    }
}

pub fn can_elevate() -> bool {
    #[cfg(windows)]
    return !crate::platform::is_installed();
    #[cfg(not(windows))]
    return false;
}

pub fn elevate_portable(_id: i32) {
    #[cfg(windows)]
    {
        let lock = CLIENTS.read().unwrap();
        if let Some(s) = lock.get(&_id) {
            allow_err!(s.tx.send(ipc::Data::DataPortableService(
                ipc::DataPortableService::RequestStart
            )));
        }
    }
}

#[cfg(any(target_os = "android", target_os = "ios", feature = "flutter"))]
#[inline]
pub fn handle_incoming_voice_call(id: i32, accept: bool) {
    if let Some(client) = CLIENTS.read().unwrap().get(&id) {
        // Not handled in iOS yet.
        #[cfg(not(any(target_os = "ios")))]
        allow_err!(client.tx.send(Data::VoiceCallResponse(accept)));
    };
}

#[cfg(any(target_os = "android", target_os = "ios", feature = "flutter"))]
#[inline]
pub fn close_voice_call(id: i32) {
    if let Some(client) = CLIENTS.read().unwrap().get(&id) {
        // Not handled in iOS yet.
        #[cfg(not(any(target_os = "ios")))]
        allow_err!(client.tx.send(Data::CloseVoiceCall("".to_owned())));
    };
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn quit_cm() {
    // in case of std::process::exit not work
    log::info!("quit cm");
    CLIENTS.write().unwrap().clear();
    // `quit_gui()` ends the process on Windows and macOS, but on Linux it calls
    // `gtk_main_quit()`, which has no effect in the Flutter connection manager:
    // `flutter/linux/main.cc` runs `g_application_run()` (GtkApplication), so
    // `gtk_main()` is never called. Exit directly instead, otherwise this
    // process keeps running while no longer serving the `_cm` ipc endpoint, so
    // the server can't reuse it and spawns one more connection manager.
    //
    // NOTE: a client merely disconnecting does not come here, the Flutter side
    // closes the window then, so this is a fallback rather than an explanation
    // for the stale processes of #15698.
    #[cfg(all(target_os = "linux", feature = "flutter"))]
    std::process::exit(0);
    #[cfg(not(all(target_os = "linux", feature = "flutter")))]
    crate::platform::quit_gui();
}

#[cfg(test)]
mod tests {
    use super::*;

    use crate::ipc::Data;
    use base::message_proto::{FileDirectory, Message};
    use hbb_common::tokio::{runtime::Runtime, sync::mpsc::unbounded_channel, time};
    use std::fs;

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[tokio::test]
    async fn pipelined_reads_wait_for_credit_and_report_completion() -> ResultType<()> {
        use hbb_common::timeout;
        use parity_tokio_ipc::{dummy_endpoint, Endpoint};

        #[derive(Clone)]
        struct Progress(std::sync::mpsc::Sender<String>);
        impl InvokeUiCM for Progress {
            fn add_connection(&self, _: &Client) {}
            fn remove_connection(&self, _: i32, _: bool) {}
            fn new_message(&self, _: i32, _: String) {}
            fn change_theme(&self, _: String) {}
            fn change_language(&self) {}
            fn show_elevation(&self, _: bool) {}
            fn update_voice_call_state(&self, _: &Client) {}
            fn file_transfer_log(&self, _: &str, log: &str) {
                self.0.send(log.to_owned()).unwrap();
            }
        }

        let endpoint = dummy_endpoint();
        let mut listener = Endpoint::new(endpoint.clone()).incoming()?;
        let mut peer = ipc::ConnectionTmpl::new(Endpoint::connect(&endpoint).await?);
        let stream = Connection::new(listener.next().await.unwrap()?);
        #[cfg(unix)]
        fs::remove_file(endpoint)?;
        let (tx, logs) = std::sync::mpsc::channel();
        let cm = ConnectionManager {
            ui_handler: Progress(tx),
        };
        let task = tokio::spawn(IpcTaskRunner::ipc_task(stream, cm, Default::default()));
        let path = std::env::temp_dir().join(format!("{}.7z", uuid::Uuid::new_v4()));
        let size = 16 * 128 * 1024;
        fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)?
            .set_len(size)?;
        peer.send(&Data::FS(ipc::FS::ReadFile {
            path: path.to_string_lossy().into_owned(),
            id: 1,
            file_num: 0,
            include_hidden: false,
            conn_id: 0,
            overwrite_detection: false,
            pipelined: true,
            skip_unreadable: false,
        }))
        .await?;
        assert!(matches!(
            peer.next_timeout(5000).await?,
            Some(Data::ReadJobInitResult { result: Ok(_), .. })
        ));
        for _ in 0..16 {
            assert!(matches!(
                peer.next_timeout(5000).await?,
                Some(Data::FileBlockFromCM { .. })
            ));
            assert_eq!(timeout(5000, peer.next_raw()).await??.len(), 128 * 1024);
        }
        // Even the empty EOF block must wait for a free slot.
        assert!(peer.next_timeout2(100).await.is_none());
        peer.send(&Data::FileBlockConsumed).await?;
        assert!(matches!(
            peer.next_timeout(5000).await?,
            Some(Data::FileBlockFromCM { .. })
        ));
        assert!(timeout(5000, peer.next_raw()).await??.is_empty());
        peer.send(&Data::FileBlockConsumed).await?;
        assert!(matches!(
            peer.next_timeout(5000).await?,
            Some(Data::FileReadDone { id: 1, .. })
        ));
        peer.send(&Data::Close).await?;
        timeout(5000, task).await??;
        fs::remove_file(path)?;

        let last: serde_json::Value = serde_json::from_str(&logs.try_iter().last().unwrap())?;
        assert_eq!(last["id"], 1);
        assert_eq!(last["finishedSize"], size);
        assert_eq!(last["done"], true);
        Ok(())
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[tokio::test(flavor = "multi_thread")]
    async fn manager_closes_only_without_a_session() -> ResultType<()> {
        use parity_tokio_ipc::{dummy_endpoint, Endpoint};

        #[derive(Clone)]
        struct NoUi;
        impl InvokeUiCM for NoUi {
            fn add_connection(&self, _: &Client) {}
            fn remove_connection(&self, _: i32, _: bool) {}
            fn new_message(&self, _: i32, _: String) {}
            fn change_theme(&self, _: String) {}
            fn change_language(&self) {}
            fn show_elevation(&self, _: bool) {}
            fn update_voice_call_state(&self, _: &Client) {}
            fn file_transfer_log(&self, _: &str, _: &str) {}
        }
        async fn window_closes() -> bool {
            spawn_blocking(stop_ipc_if_idle).await.unwrap()
        }

        let endpoint = dummy_endpoint();
        let incoming = Endpoint::new(endpoint.clone()).incoming()?;
        let cm = ConnectionManager { ui_handler: NoUi };
        tokio::spawn(accept_sessions(incoming, cm));
        while STOP_IPC.lock().unwrap().is_none() {
            time::sleep(time::Duration::from_millis(1)).await;
        }

        let mut session = ipc::ConnectionTmpl::new(Endpoint::connect(&endpoint).await?);
        time::sleep(time::Duration::from_millis(100)).await; // until the listener has seen it
        assert!(!window_closes().await, "connected, no login yet");
        session
            .send(&Data::Login {
                id: 7,
                is_file_transfer: false,
                is_view_camera: false,
                is_terminal: true,
                peer_id: "".to_owned(),
                name: "".to_owned(),
                avatar: "".to_owned(),
                authorized: true,
                port_forward: "".to_owned(),
                keyboard: false,
                clipboard: false,
                audio: false,
                file: false,
                file_transfer_enabled: false,
                restart: false,
                recording: false,
                block_input: false,
                from_switch: false,
                privacy_mode: false,
            })
            .await?;
        time::timeout(time::Duration::from_secs(10), async {
            while get_clients_length() == 0 {
                time::sleep(time::Duration::from_millis(1)).await;
            }
        })
        .await?;
        assert!(!window_closes().await, "logged in");
        drop(session);
        time::timeout(time::Duration::from_secs(10), async {
            while !window_closes().await {
                time::sleep(time::Duration::from_millis(10)).await;
            }
        })
        .await?;
        // The next session needs another manager. Windows closes the pipe a moment after the answer.
        time::timeout(time::Duration::from_secs(10), async {
            while Endpoint::connect(&endpoint).await.is_ok() {
                time::sleep(time::Duration::from_millis(1)).await;
            }
        })
        .await?;
        #[cfg(unix)]
        fs::remove_file(endpoint)?;
        Ok(())
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[tokio::test]
    async fn folder_read_goes_on_past_a_file_it_cannot_open() -> ResultType<()> {
        use hbb_common::timeout;
        use parity_tokio_ipc::{dummy_endpoint, Endpoint};

        #[derive(Clone)]
        struct NoUi;
        impl InvokeUiCM for NoUi {
            fn add_connection(&self, _: &Client) {}
            fn remove_connection(&self, _: i32, _: bool) {}
            fn new_message(&self, _: i32, _: String) {}
            fn change_theme(&self, _: String) {}
            fn change_language(&self) {}
            fn show_elevation(&self, _: bool) {}
            fn update_voice_call_state(&self, _: &Client) {}
            fn file_transfer_log(&self, _: &str, _: &str) {}
        }

        let dir = std::env::temp_dir().join(format!("rd_locked_{}", uuid::Uuid::new_v4()));
        fs::create_dir(&dir)?;
        for name in ["a", "b", "c"] {
            fs::write(dir.join(name), name)?;
        }
        // What a Windows profile's NTUSER.DAT looks like to the reader.
        #[cfg(windows)]
        let _held = {
            use std::os::windows::fs::OpenOptionsExt;
            fs::OpenOptions::new()
                .read(true)
                .share_mode(0)
                .open(dir.join("b"))?
        };
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(dir.join("b"), fs::Permissions::from_mode(0))?;
            if fs::File::open(dir.join("b")).is_ok() {
                // Running as root, which opens it anyway.
                fs::remove_dir_all(&dir)?;
                return Ok(());
            }
        }

        let endpoint = dummy_endpoint();
        let mut listener = Endpoint::new(endpoint.clone()).incoming()?;
        let mut peer = ipc::ConnectionTmpl::new(Endpoint::connect(&endpoint).await?);
        let stream = Connection::new(listener.next().await.unwrap()?);
        #[cfg(unix)]
        fs::remove_file(endpoint)?;
        let task = tokio::spawn(IpcTaskRunner::ipc_task(
            stream,
            ConnectionManager { ui_handler: NoUi },
            Default::default(),
        ));
        peer.send(&Data::FS(ipc::FS::ReadFile {
            path: dir.to_string_lossy().into_owned(),
            id: 1,
            file_num: 0,
            include_hidden: false,
            conn_id: 0,
            overwrite_detection: false,
            pipelined: true,
            skip_unreadable: true,
        }))
        .await?;
        let Some(Data::ReadJobInitResult {
            result: Ok(listing),
            ..
        }) = peer.next_timeout(5000).await?
        else {
            panic!("the folder was not listed");
        };
        let names: Vec<_> = FileDirectory::parse_from_bytes(&listing)?
            .entries
            .into_iter()
            .map(|entry| entry.name)
            .collect();

        let mut skipped = Vec::new();
        let mut read = Vec::new();
        loop {
            match peer.next_timeout(5000).await? {
                Some(Data::FileBlockFromCM { file_num, .. }) => {
                    if !timeout(5000, peer.next_raw()).await??.is_empty() {
                        read.push(names[file_num as usize].clone());
                    }
                    peer.send(&Data::FileBlockConsumed).await?;
                }
                Some(Data::FileReadSkipped { file_num, .. }) => {
                    skipped.push(names[file_num as usize].clone());
                }
                Some(Data::FileReadDone { id: 1, .. }) => break,
                other => panic!("the read stopped with {:?}", other),
            }
        }
        peer.send(&Data::Close).await?;
        timeout(5000, task).await??;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(dir.join("b"), fs::Permissions::from_mode(0o600))?;
        }
        #[cfg(windows)]
        drop(_held);
        fs::remove_dir_all(&dir)?;

        read.sort();
        assert_eq!(skipped, ["b"]);
        assert_eq!(read, ["a", "c"]);
        Ok(())
    }

    #[test]
    #[cfg(not(any(target_os = "ios")))]
    fn read_all_files_success() {
        let rt = Runtime::new().unwrap();
        rt.block_on(async {
            let (tx, mut rx) = unbounded_channel();
            let dir = std::env::temp_dir().join("rustdesk_read_all_test");
            let _ = fs::remove_dir_all(&dir);
            fs::create_dir_all(&dir).unwrap();
            fs::write(dir.join("test.txt"), b"hello").unwrap();

            let path_str = dir.to_string_lossy().to_string();
            super::read_all_files(path_str.clone(), false, 1, 2, &tx).await;

            match rx.recv().await.unwrap() {
                Data::AllFilesResult { result, .. } => {
                    let bytes = result.unwrap();
                    let fd = FileDirectory::parse_from_bytes(&bytes).unwrap();
                    assert!(!fd.entries.is_empty());
                }
                _ => panic!("unexpected data"),
            }
            let _ = fs::remove_dir_all(&dir);
        });
    }

    #[test]
    #[cfg(not(any(target_os = "ios")))]
    fn read_dir_reports_success_and_error() {
        let rt = Runtime::new().unwrap();
        rt.block_on(async {
            let (tx, mut rx) = unbounded_channel();
            let dir = std::env::temp_dir().join("rustdesk_read_dir_test");
            let _ = fs::remove_dir_all(&dir);
            fs::create_dir_all(&dir).unwrap();

            super::read_dir(&dir.to_string_lossy(), false, &tx).await;

            match rx.recv().await.unwrap() {
                Data::RawMessage(bytes) => {
                    let mut msg = Message::new();
                    msg.merge_from_bytes(&bytes).unwrap();
                    assert!(msg
                        .file_response()
                        .dir()
                        .path
                        .contains("rustdesk_read_dir_test"));
                }
                _ => panic!("unexpected data"),
            }
            let _ = fs::remove_dir_all(&dir);

            super::read_dir(&dir.to_string_lossy(), false, &tx).await;

            match rx.recv().await.unwrap() {
                Data::RawMessage(bytes) => {
                    let mut msg = Message::new();
                    msg.merge_from_bytes(&bytes).unwrap();
                    assert_eq!(msg.file_response().error().id, 0);
                    assert!(!msg.file_response().error().error.is_empty());
                }
                _ => panic!("unexpected data"),
            }
        });
    }

    // A directory sits where the uploaded file has to go, so it cannot be put in place.
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[tokio::test]
    async fn upload_ends_with_an_error_when_its_file_cannot_be_saved() {
        let dest = std::env::temp_dir().join(format!("rd_cm_upload_{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(dest.join("a").join("keep")).unwrap();
        let (tx, mut rx) = unbounded_channel();
        let (tx_log, mut rx_log) = unbounded_channel();
        let (mut write_jobs, mut read_jobs) = (Vec::new(), Vec::new());
        for msg in [
            ipc::FS::NewWrite {
                path: dest.to_string_lossy().into_owned(),
                id: 1,
                file_num: 0,
                files: vec![("a".to_owned(), 0)],
                overwrite_detection: false,
                total_size: 1,
                conn_id: 0,
            },
            ipc::FS::WriteBlock {
                id: 1,
                file_num: 0,
                data: b"a".to_vec().into(),
                compressed: false,
            },
            ipc::FS::WriteDone { id: 1, file_num: 0 },
        ] {
            handle_fs(msg, &mut write_jobs, &mut read_jobs, &tx, Some(&tx_log), 0).await;
        }
        let _ = fs::remove_dir_all(&dest);

        let Ok(Data::RawMessage(bytes)) = rx.try_recv() else {
            panic!("no reply");
        };
        let reply = Message::parse_from_bytes(&bytes).unwrap();
        let response = reply.file_response();
        assert!(!response.has_done());
        assert!(response.error().error.starts_with("Failed to save "));
        let log: serde_json::Value = serde_json::from_str(&rx_log.try_recv().unwrap()).unwrap();
        assert_eq!(log["done"], false);
        assert!(log["error"]
            .as_str()
            .unwrap()
            .starts_with("Failed to save "));
        // A later Done or success entry would replace the error on both sides.
        assert!(rx.try_recv().is_err());
        assert!(rx_log.try_recv().is_err());
    }

    // After the listing, a file of job 1 is replaced by a directory (it fails to read on unix and
    // to open on Windows) and the first file of job 2 is removed, so it fails to open.
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[tokio::test]
    async fn failed_read_job_gets_a_final_log() {
        use base::fs::{DataSource, JobType, TransferJob};

        let root = std::env::temp_dir().join(format!("rd_cm_read_error_{}", uuid::Uuid::new_v4()));
        let mut jobs = Vec::new();
        for (id, dir) in [(1, "one"), (2, "two"), (3, "three")] {
            fs::create_dir_all(root.join(dir)).unwrap();
            for name in ["a", "b", "c"] {
                fs::write(root.join(dir).join(name), name).unwrap();
            }
            let source = DataSource::FilePath(root.join(dir));
            jobs.push(
                TransferJob::new_read(
                    id,
                    JobType::Generic,
                    String::new(),
                    source,
                    0,
                    true,
                    false,
                    false,
                )
                .unwrap(),
            );
        }
        let unreadable = root.join("one").join(&jobs[0].files()[1].name);
        fs::remove_file(&unreadable).unwrap();
        fs::create_dir(&unreadable).unwrap();
        fs::remove_file(root.join("two").join(&jobs[1].files()[0].name)).unwrap();

        let (tx, _rx) = unbounded_channel();
        let mut logged = Vec::new();
        for _ in 0..50 {
            let (sent, final_log) = handle_read_jobs_tick(&mut jobs, &tx, 0).await;
            if let Some(log) = final_log {
                // The IPC loop forwards a final log only on a tick that sent no block.
                assert!(!sent);
                let log: serde_json::Value = serde_json::from_str(&log).unwrap();
                let error = log["error"].as_str().unwrap_or_default();
                // As the host's transfer list (cm_file_model.dart) shows the entry.
                let state = if log["done"] == true {
                    "done"
                } else if log["cancel"] == false && !error.is_empty() {
                    "failed"
                } else {
                    "unfinished"
                };
                logged.push((log["id"].as_i64().unwrap(), state));
            }
        }
        let _ = fs::remove_dir_all(&root);
        assert!(jobs.is_empty());
        assert_eq!(logged, [(1, "failed"), (2, "failed"), (3, "done")]);
    }
}
