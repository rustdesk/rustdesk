use std::{
    collections::HashMap,
    sync::{Arc, Mutex, MutexGuard},
};

use base::message_proto::{
    login_response, message, misc, permission_info::Permission, CaptureDisplays, Clipboard,
    ClipboardFormat, DisplayInfo, KeyEvent, LoginRequest, Message, Misc, MouseEvent, PeerInfo,
    PublicKey, ScreenshotRequest,
};
use hbb_common::{
    anyhow::{anyhow, bail},
    bytes::Bytes,
    compress,
    config::READ_TIMEOUT,
    log,
    protobuf::Message as _,
    rand,
    sodiumoxide::crypto::sign,
    tcp::{kx_version_for, KxTranscript},
    timeout, uuid, whoami, ResultType, Stream,
};
use tokio::sync::{mpsc, oneshot};

use crate::{crypto, rendezvous};

pub struct SessionConfig {
    pub peer_id: String,
    pub password: String,
    pub rendezvous_server: String,
    pub rendezvous_key: String,
    pub force_relay: bool,
}

#[derive(Clone, Debug)]
pub struct SessionState {
    pub peer_id: String,
    pub connected: bool,
    pub via_relay: bool,
    pub peer_info: Option<PeerInfo>,
    pub permissions: HashMap<i32, bool>,
    pub last_clipboard: Option<String>,
    pub last_error: Option<String>,
}

pub struct Session {
    tx: mpsc::Sender<Command>,
    state: Arc<Mutex<SessionState>>,
}

enum Command {
    Mouse {
        mask: i32,
        x: i32,
        y: i32,
        reply: oneshot::Sender<ResultType<()>>,
    },
    Key {
        evt: KeyEvent,
        reply: oneshot::Sender<ResultType<()>>,
    },
    Text {
        text: String,
        reply: oneshot::Sender<ResultType<()>>,
    },
    SetClipboard {
        text: String,
        reply: oneshot::Sender<ResultType<()>>,
    },
    Screenshot {
        display: i32,
        capture: bool,
        reply: oneshot::Sender<ResultType<Bytes>>,
    },
    Close {
        reply: oneshot::Sender<ResultType<()>>,
    },
}

impl Session {
    pub async fn connect(cfg: SessionConfig) -> ResultType<Session> {
        let out = rendezvous::connect(
            &cfg.peer_id,
            &cfg.rendezvous_server,
            &cfg.rendezvous_key,
            cfg.force_relay,
        )
        .await?;
        Self::attach_inner(out.conn, cfg, out.signed_id_pk, out.via_relay).await
    }

    pub async fn attach(
        conn: Stream,
        cfg: SessionConfig,
        signed_id_pk: Vec<u8>,
    ) -> ResultType<Session> {
        Self::attach_inner(conn, cfg, signed_id_pk, false).await
    }

    async fn attach_inner(
        mut conn: Stream,
        cfg: SessionConfig,
        signed_id_pk: Vec<u8>,
        via_relay: bool,
    ) -> ResultType<Session> {
        conn.set_send_timeout(READ_TIMEOUT);
        peer_handshake(&mut conn, &cfg.peer_id, &signed_id_pk, &cfg.rendezvous_key).await?;
        let (peer_info, permissions) = login(&mut conn, &cfg).await?;
        let state = Arc::new(Mutex::new(SessionState {
            peer_id: cfg.peer_id,
            connected: true,
            via_relay,
            peer_info: Some(peer_info),
            permissions,
            last_clipboard: None,
            last_error: None,
        }));
        let (tx, rx) = mpsc::channel(64);
        tokio::spawn(run_actor(conn, state.clone(), rx));
        Ok(Session { tx, state })
    }

    pub fn state(&self) -> SessionState {
        lock_state(&self.state).clone()
    }

    pub fn display_index(&self, index: Option<i32>) -> ResultType<i32> {
        let state = self.state();
        let info = state
            .peer_info
            .as_ref()
            .ok_or_else(|| anyhow!("peer information is not available"))?;
        let index = index.unwrap_or(info.current_display);
        if index < 0 || index as usize >= info.displays.len() {
            bail!("display {index} does not exist");
        }
        let display = &info.displays[index as usize];
        if !display.online {
            bail!("display {index} is offline");
        }
        if display.width == 0 || display.height == 0 {
            bail!("display {index} has no resolution");
        }
        Ok(index)
    }

    pub fn display(&self, index: Option<i32>) -> ResultType<DisplayInfo> {
        let index = self.display_index(index)?;
        let state = self.state();
        state
            .peer_info
            .as_ref()
            .and_then(|info| info.displays.get(index as usize))
            .cloned()
            .ok_or_else(|| anyhow!("display {index} does not exist"))
    }

    pub async fn send_mouse(&self, mask: i32, x: i32, y: i32) -> ResultType<()> {
        self.request(|reply| Command::Mouse { mask, x, y, reply })
            .await
    }

    pub async fn send_key(&self, evt: KeyEvent) -> ResultType<()> {
        self.request(|reply| Command::Key { evt, reply }).await
    }

    pub async fn type_text(&self, text: &str) -> ResultType<()> {
        self.request(|reply| Command::Text {
            text: text.to_owned(),
            reply,
        })
        .await
    }

    pub async fn set_clipboard(&self, text: &str) -> ResultType<()> {
        self.request(|reply| Command::SetClipboard {
            text: text.to_owned(),
            reply,
        })
        .await
    }

    pub async fn screenshot(&self, display: Option<i32>, timeout_ms: u64) -> ResultType<Bytes> {
        let state = self.state();
        if !state.connected {
            bail!("not connected");
        }
        let info = state
            .peer_info
            .as_ref()
            .ok_or_else(|| anyhow!("peer information is not available"))?;
        let index = display.unwrap_or(info.current_display);
        self.display(Some(index))?;
        let capture = index != info.current_display;
        let (reply, rx) = oneshot::channel();
        self.tx
            .send(Command::Screenshot {
                display: index,
                capture,
                reply,
            })
            .await
            .map_err(|_| anyhow!("not connected"))?;
        match timeout(timeout_ms, rx).await {
            Ok(Ok(result)) => result,
            Ok(Err(_)) => Err(anyhow!("not connected")),
            Err(_) => bail!("screenshot timeout after {timeout_ms} ms"),
        }
    }

    pub async fn close(&self) -> ResultType<()> {
        let (reply, rx) = oneshot::channel();
        match self.tx.send(Command::Close { reply }).await {
            Ok(()) => match rx.await {
                Ok(result) => result,
                Err(_) => Ok(()),
            },
            Err(_) => Ok(()),
        }
    }

    async fn request<T>(
        &self,
        make: impl FnOnce(oneshot::Sender<ResultType<T>>) -> Command,
    ) -> ResultType<T> {
        if !lock_state(&self.state).connected {
            bail!("not connected");
        }
        let (reply, rx) = oneshot::channel();
        self.tx
            .send(make(reply))
            .await
            .map_err(|_| anyhow!("not connected"))?;
        match rx.await {
            Ok(result) => result,
            Err(_) => Err(anyhow!("not connected")),
        }
    }
}

fn lock_state(state: &Mutex<SessionState>) -> MutexGuard<'_, SessionState> {
    state
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn mark_disconnected(state: &Mutex<SessionState>, reason: &str) {
    let mut state = lock_state(state);
    state.connected = false;
    state.last_error = Some(reason.to_owned());
}

fn is_connected(state: &Mutex<SessionState>) -> bool {
    lock_state(state).connected
}

fn permission_enabled(state: &Mutex<SessionState>, permission: Permission) -> bool {
    lock_state(state)
        .permissions
        .get(&(permission as i32))
        .copied()
        .unwrap_or(true)
}

fn my_id() -> String {
    match std::env::var("RUSTDESK_MCP_ID") {
        Ok(id) if !id.trim().is_empty() => id,
        _ => "rustdesk-mcp".to_owned(),
    }
}

fn login_error(error: &str) -> anyhow::Error {
    match error {
        "Empty Password" => anyhow!("peer requires a password (Empty Password)"),
        "Wrong Password" => anyhow!("wrong password (Wrong Password)"),
        "2FA Required" | "Wrong 2FA Code" => {
            anyhow!("peer requires 2FA, not supported in P1")
        }
        "No Password Access" => anyhow!(
            "peer requires manual approval (No Password Access); approve on the remote side, then reconnect"
        ),
        "Offline" => anyhow!("peer is offline (Offline)"),
        other => anyhow!("{other}"),
    }
}

async fn peer_handshake(
    conn: &mut Stream,
    peer_id: &str,
    signed_id_pk: &[u8],
    key: &str,
) -> ResultType<()> {
    let rs_pk = crypto::get_rs_pk(key).ok_or_else(|| anyhow!("invalid rendezvous key"))?;
    let sign_pk = if signed_id_pk.is_empty() {
        None
    } else {
        match crypto::decode_id_pk(signed_id_pk, &rs_pk) {
            Ok((id, pk)) if id == peer_id => sign::PublicKey::from_slice(&pk),
            _ => None,
        }
    };
    let Some(sign_pk) = sign_pk else {
        // No verifiable peer identity: continue in the clear, like the official client.
        conn.send(&Message::new()).await?;
        return Ok(());
    };
    let bytes = match timeout(READ_TIMEOUT, conn.next()).await {
        Ok(Some(Ok(bytes))) => bytes,
        Ok(Some(Err(err))) => return Err(err.into()),
        Ok(None) => bail!("Reset by the peer"),
        Err(_) => bail!("peer handshake timeout"),
    };
    let msg = match Message::parse_from_bytes(&bytes) {
        Ok(msg) => msg,
        Err(err) => {
            log::error!("Handshake failed: invalid message format: {err}");
            conn.send(&Message::new()).await?;
            return Ok(());
        }
    };
    let Some(message::Union::SignedId(si)) = msg.union else {
        log::error!("Handshake failed: invalid message type");
        conn.send(&Message::new()).await?;
        return Ok(());
    };
    let (id, their_pk_b, _fingerprint, kx_version) =
        match crypto::decode_id_pk_dtls(&si.id, &sign_pk) {
            Ok(decoded) => decoded,
            Err(err) => {
                log::error!("Handshake failed: {err}");
                conn.send(&Message::new()).await?;
                return Ok(());
            }
        };
    if id != peer_id {
        log::error!("Handshake failed: peer id mismatch");
        conn.send(&Message::new()).await?;
        return Ok(());
    }
    let (asymmetric_value, symmetric_value, key) = crypto::create_symmetric_key_msg(&their_pk_b);
    let picked = kx_version_for(kx_version);
    let mut msg_out = Message::new();
    msg_out.set_public_key(PublicKey {
        asymmetric_value: asymmetric_value.clone(),
        symmetric_value,
        kx_version: picked,
        ..Default::default()
    });
    conn.send(&msg_out).await?;
    conn.set_negotiated_key(
        key,
        true,
        &KxTranscript {
            initiator_pk: &asymmetric_value,
            responder_pk: &their_pk_b,
            advertised: kx_version,
            picked,
        },
    )?;
    Ok(())
}

async fn login(
    conn: &mut Stream,
    cfg: &SessionConfig,
) -> ResultType<(PeerInfo, HashMap<i32, bool>)> {
    let bytes = match timeout(READ_TIMEOUT, conn.next()).await {
        Ok(Some(Ok(bytes))) => bytes,
        Ok(Some(Err(err))) => return Err(err.into()),
        Ok(None) => bail!("connection closed before hash"),
        Err(_) => bail!("hash timeout"),
    };
    let msg =
        Message::parse_from_bytes(&bytes).map_err(|_| anyhow!("invalid message before login"))?;
    let Some(message::Union::Hash(hash)) = msg.union else {
        bail!("expected hash from peer");
    };
    let password = if cfg.password.is_empty() {
        Vec::new()
    } else {
        crypto::hash_password(&cfg.password, &hash.salt, &hash.challenge)
    };
    let mut msg_out = Message::new();
    msg_out.set_login_request(LoginRequest {
        username: cfg.peer_id.clone(),
        password: password.into(),
        my_id: my_id(),
        my_name: "rustdesk-mcp".to_owned(),
        my_platform: whoami::platform().to_string(),
        version: rendezvous::PROTOCOL_VERSION.to_owned(),
        session_id: rand::random::<u64>(),
        ..Default::default()
    });
    conn.send(&msg_out).await?;

    let result = timeout(READ_TIMEOUT, async {
        let mut permissions: HashMap<i32, bool> = HashMap::new();
        loop {
            let bytes = match conn.next().await {
                Some(Ok(bytes)) => bytes,
                Some(Err(err)) => return Err(err.into()),
                None => bail!("connection closed before login response"),
            };
            let msg = Message::parse_from_bytes(&bytes)
                .map_err(|_| anyhow!("invalid message before login response"))?;
            match msg.union {
                Some(message::Union::LoginResponse(lr)) => {
                    return match lr.union {
                        Some(login_response::Union::PeerInfo(info)) => Ok((info, permissions)),
                        Some(login_response::Union::Error(err)) if !err.is_empty() => {
                            Err(login_error(&err))
                        }
                        _ => bail!("empty login response from peer"),
                    };
                }
                Some(message::Union::TestDelay(t)) => {
                    if !t.from_client {
                        let mut msg_out = Message::new();
                        msg_out.set_test_delay(t);
                        conn.send(&msg_out).await?;
                    }
                }
                Some(message::Union::Misc(misc)) => match misc.union {
                    Some(misc::Union::PermissionInfo(info)) => {
                        permissions.insert(info.permission.value(), info.enabled);
                    }
                    Some(misc::Union::CloseReason(reason)) if !reason.is_empty() => {
                        bail!("{reason}")
                    }
                    _ => log::trace!("ignoring misc message before login response"),
                },
                _ => log::trace!("ignoring message before login response"),
            }
        }
    })
    .await;
    match result {
        Ok(result) => result,
        Err(_) => bail!("login response timeout"),
    }
}

async fn run_actor(
    mut conn: Stream,
    state: Arc<Mutex<SessionState>>,
    mut rx: mpsc::Receiver<Command>,
) {
    let mut pending: HashMap<String, oneshot::Sender<ResultType<Bytes>>> = HashMap::new();
    loop {
        pending.retain(|_, reply| !reply.is_closed());
        tokio::select! {
            frame = conn.next() => {
                match frame {
                    Some(Ok(bytes)) => match Message::parse_from_bytes(&bytes) {
                        Ok(msg) => {
                            if !handle_inbound(msg, &mut conn, &state, &mut pending).await {
                                break;
                            }
                        }
                        Err(err) => log::trace!("ignoring malformed peer message: {err}"),
                    },
                    Some(Err(err)) => {
                        log::debug!("session read failed: {err}");
                        mark_disconnected(&state, "connection closed by peer");
                        break;
                    }
                    None => {
                        mark_disconnected(&state, "connection closed by peer");
                        break;
                    }
                }
            }
            cmd = rx.recv() => {
                match cmd {
                    Some(cmd) => {
                        if !handle_command(cmd, &mut conn, &state, &mut pending).await {
                            break;
                        }
                    }
                    None => break,
                }
            }
        }
    }
    for (_, reply) in pending.drain() {
        let _ = reply.send(Err(anyhow!("connection closed")));
    }
}

async fn handle_inbound(
    msg: Message,
    conn: &mut Stream,
    state: &Arc<Mutex<SessionState>>,
    pending: &mut HashMap<String, oneshot::Sender<ResultType<Bytes>>>,
) -> bool {
    match msg.union {
        Some(message::Union::TestDelay(t)) => {
            if t.from_client {
                log::trace!("ignoring client-echoed TestDelay");
                return true;
            }
            let mut msg_out = Message::new();
            msg_out.set_test_delay(t);
            match conn.send(&msg_out).await {
                Ok(()) => true,
                Err(err) => {
                    log::debug!("failed to echo TestDelay: {err}");
                    mark_disconnected(state, "connection closed by peer");
                    false
                }
            }
        }
        Some(message::Union::Misc(misc)) => match misc.union {
            Some(misc::Union::PermissionInfo(info)) => {
                lock_state(state)
                    .permissions
                    .insert(info.permission.value(), info.enabled);
                true
            }
            Some(misc::Union::CloseReason(reason)) => {
                if reason.is_empty() {
                    log::trace!("ignoring empty close reason");
                    true
                } else {
                    mark_disconnected(state, &reason);
                    false
                }
            }
            _ => {
                log::trace!("ignoring misc message from peer");
                true
            }
        },
        Some(message::Union::Clipboard(clipboard)) => {
            apply_clipboard(&clipboard, state);
            true
        }
        Some(message::Union::MultiClipboards(multi)) => {
            for clipboard in &multi.clipboards {
                apply_clipboard(clipboard, state);
            }
            true
        }
        Some(message::Union::ScreenshotResponse(response)) => {
            match pending.remove(&response.sid) {
                Some(reply) => {
                    let result = if response.msg.is_empty() {
                        Ok(response.data.into())
                    } else {
                        Err(anyhow!("screenshot failed: {}", response.msg))
                    };
                    let _ = reply.send(result);
                }
                None => log::trace!("dropping screenshot response for an unknown sid"),
            }
            true
        }
        _ => {
            log::trace!("ignoring peer message");
            true
        }
    }
}

fn apply_clipboard(clipboard: &Clipboard, state: &Mutex<SessionState>) {
    let content = if clipboard.compress {
        compress::decompress(&clipboard.content)
    } else {
        clipboard.content.to_vec()
    };
    if clipboard.format.value() == ClipboardFormat::Text as i32 {
        if let Ok(text) = String::from_utf8(content) {
            lock_state(state).last_clipboard = Some(text);
            return;
        }
    }
    log::trace!(
        "ignoring clipboard with format {}",
        clipboard.format.value()
    );
}

async fn handle_command(
    cmd: Command,
    conn: &mut Stream,
    state: &Arc<Mutex<SessionState>>,
    pending: &mut HashMap<String, oneshot::Sender<ResultType<Bytes>>>,
) -> bool {
    match cmd {
        Command::Screenshot {
            display,
            capture,
            reply,
        } => {
            if !is_connected(state) {
                let _ = reply.send(Err(anyhow!("not connected")));
                return true;
            }
            if capture {
                let mut misc = Misc::new();
                misc.set_capture_displays(CaptureDisplays {
                    add: vec![display],
                    ..Default::default()
                });
                let mut msg = Message::new();
                msg.set_misc(misc);
                if let Err(err) = conn.send(&msg).await {
                    let _ = reply.send(Err(anyhow!("failed to send message: {err}")));
                    mark_disconnected(state, "connection closed by peer");
                    return false;
                }
            }
            let sid = uuid::Uuid::new_v4().to_string();
            let mut msg = Message::new();
            msg.set_screenshot_request(ScreenshotRequest {
                display,
                sid: sid.clone(),
                ..Default::default()
            });
            pending.insert(sid.clone(), reply);
            match conn.send(&msg).await {
                Ok(()) => true,
                Err(err) => {
                    if let Some(reply) = pending.remove(&sid) {
                        let _ = reply.send(Err(anyhow!("failed to send message: {err}")));
                    }
                    mark_disconnected(state, "connection closed by peer");
                    false
                }
            }
        }
        Command::Close { reply } => {
            let _ = reply.send(Ok(()));
            lock_state(state).connected = false;
            false
        }
        Command::Mouse { mask, x, y, reply } => {
            if !is_connected(state) {
                let _ = reply.send(Err(anyhow!("not connected")));
                return true;
            }
            if !permission_enabled(state, Permission::Keyboard) {
                let _ = reply.send(Err(anyhow!("keyboard permission is disabled on the peer")));
                return true;
            }
            let mut msg = Message::new();
            msg.set_mouse_event(MouseEvent {
                mask,
                x,
                y,
                ..Default::default()
            });
            send_message(reply, conn, state, &msg).await
        }
        Command::Key { evt, reply } => {
            if !is_connected(state) {
                let _ = reply.send(Err(anyhow!("not connected")));
                return true;
            }
            if !permission_enabled(state, Permission::Keyboard) {
                let _ = reply.send(Err(anyhow!("keyboard permission is disabled on the peer")));
                return true;
            }
            let mut msg = Message::new();
            msg.set_key_event(evt);
            send_message(reply, conn, state, &msg).await
        }
        Command::Text { text, reply } => {
            if !is_connected(state) {
                let _ = reply.send(Err(anyhow!("not connected")));
                return true;
            }
            if !permission_enabled(state, Permission::Keyboard) {
                let _ = reply.send(Err(anyhow!("keyboard permission is disabled on the peer")));
                return true;
            }
            let mut evt = KeyEvent::new();
            evt.set_seq(text);
            let mut msg = Message::new();
            msg.set_key_event(evt);
            send_message(reply, conn, state, &msg).await
        }
        Command::SetClipboard { text, reply } => {
            if !is_connected(state) {
                let _ = reply.send(Err(anyhow!("not connected")));
                return true;
            }
            if !permission_enabled(state, Permission::Clipboard) {
                let _ = reply.send(Err(anyhow!("clipboard permission is disabled on the peer")));
                return true;
            }
            let mut msg = Message::new();
            msg.set_clipboard(Clipboard {
                compress: false,
                content: text.into_bytes().into(),
                format: ClipboardFormat::Text.into(),
                ..Default::default()
            });
            send_message(reply, conn, state, &msg).await
        }
    }
}

async fn send_message(
    reply: oneshot::Sender<ResultType<()>>,
    conn: &mut Stream,
    state: &Mutex<SessionState>,
    msg: &Message,
) -> bool {
    match conn.send(msg).await {
        Ok(()) => {
            let _ = reply.send(Ok(()));
            true
        }
        Err(err) => {
            let _ = reply.send(Err(anyhow!("failed to send message: {err}")));
            mark_disconnected(state, "connection closed by peer");
            false
        }
    }
}
