//! MCP over stdio. An MCP client starts `rustdesk --mcp`, which relays each
//! message between its stdin/stdout and this user's RustDesk window over local
//! IPC. The window's Dart dispatcher answers. No network port is opened.

use crate::ipc::{self, Connection, ConnectionTmpl};
use hbb_common::{
    bail,
    bytes::{Bytes, BytesMut},
    futures::{SinkExt, StreamExt},
    log, throttled_log,
    tokio::{
        self,
        io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
        sync::{mpsc, oneshot},
    },
    ResultType,
};
use parity_tokio_ipc::ConnectionClient;
use serde::de::IgnoredAny;
use serde_derive::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicI32, Ordering},
        Mutex,
    },
    thread::JoinHandle,
    time::Duration,
};

const CONNECT_TIMEOUT_MS: u64 = 1_000;
const LOG_INTERVAL: Duration = Duration::from_secs(5);
// JSON-RPC implementation-defined server error.
const SERVER_ERROR: i32 = -32000;
const UNAVAILABLE: &str = "RustDesk is not running, or its MCP server is turned off. Start \
    RustDesk, turn on \"Enable MCP server\" in Settings > General, then retry.";
const CLOSED: &str = "RustDesk closed the MCP connection before answering. The call may \
    have run: check the session before you retry it.";

lazy_static::lazy_static! {
    static ref LISTENER: Mutex<Option<(oneshot::Sender<()>, JoinHandle<()>)>> = Default::default();
    static ref CLIENTS: Mutex<HashMap<i32, mpsc::UnboundedSender<String>>> = Default::default();
}
static NEXT_CLIENT: AtomicI32 = AtomicI32::new(0);

// Pipe names are global on Windows, so each session gets its own.
fn postfix() -> String {
    #[cfg(windows)]
    if let Some(session) = crate::platform::windows::get_current_process_session_id() {
        return format!("{}{session}", crate::POSTFIX_MCP);
    }
    crate::POSTFIX_MCP.to_owned()
}

/// Starts accepting `rustdesk --mcp` processes of this user, unless it already does.
pub fn start() -> ResultType<()> {
    let mut listener = LISTENER.lock().unwrap();
    if listener.is_some() {
        return Ok(());
    }
    let (stop, stopped) = oneshot::channel();
    let (ready_tx, ready_rx) = std::sync::mpsc::channel();
    let thread = std::thread::spawn(move || serve(stopped, ready_tx));
    let ready = ready_rx.recv();
    if !matches!(ready, Ok(Ok(()))) {
        thread.join().ok();
        return match ready {
            Ok(Err(err)) => Err(err),
            _ => bail!("The MCP listener stopped"),
        };
    }
    *listener = Some((stop, thread));
    Ok(())
}

/// Stops accepting and closes the connections of running `rustdesk --mcp` processes.
pub fn stop() {
    // Held until the old listener has gone, so a new one cannot start meanwhile.
    let mut listener = LISTENER.lock().unwrap();
    if let Some((stop, thread)) = listener.take() {
        stop.send(()).ok();
        thread.join().ok();
    }
}

/// Sends the dispatcher's answer to the `rustdesk --mcp` process that asked.
pub fn reply(client: i32, body: String) {
    if let Some(tx) = CLIENTS.lock().unwrap().get(&client) {
        tx.send(body).ok();
    }
}

#[tokio::main(flavor = "current_thread")]
async fn serve(mut stop: oneshot::Receiver<()>, ready: std::sync::mpsc::Sender<ResultType<()>>) {
    let postfix = postfix();
    let mut incoming = match ipc::new_listener(&postfix).await {
        Ok(incoming) => incoming,
        Err(err) => {
            ready.send(Err(err)).ok();
            return;
        }
    };
    ready.send(Ok(())).ok();
    loop {
        tokio::select! {
            _ = &mut stop => break,
            res = incoming.next() => match res {
                Some(Ok(stream)) => {
                    let stream = Connection::new(stream);
                    if ipc::authorize_mcp_client(&stream, &postfix) {
                        tokio::spawn(relay(stream));
                    }
                }
                Some(Err(err)) => {
                    throttled_log!(LOG_INTERVAL, error, "Failed to accept an MCP client: {err}")
                }
                None => {
                    log::error!("The MCP listener ended");
                    break;
                }
            },
        }
    }
    // The runtime drops the relays with this function, so they cannot remove themselves.
    CLIENTS.lock().unwrap().clear();
}

async fn relay(stream: Connection) {
    let client = NEXT_CLIENT.fetch_add(1, Ordering::Relaxed);
    let (tx, mut rx) = mpsc::unbounded_channel::<String>();
    CLIENTS.lock().unwrap().insert(client, tx);
    // Reading goes on while a reply is written: `rustdesk --mcp` may be blocked
    // writing a large request at the same time, and neither write would finish.
    let (mut sink, mut source) = stream.into_framed().split();
    let read = async {
        while let Some(Ok(bytes)) = source.next().await {
            forward(client, &bytes);
        }
    };
    let write = async {
        while let Some(reply) = rx.recv().await {
            if sink.send(Bytes::from(reply)).await.is_err() {
                break;
            }
        }
    };
    tokio::select! {
        _ = read => {}
        _ = write => {}
    }
    CLIENTS.lock().unwrap().remove(&client);
}

fn forward(client: i32, bytes: &[u8]) {
    let event = json!({
        "name": "mcp_request",
        "client": client,
        "body": String::from_utf8_lossy(bytes),
    });
    if crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, event.to_string())
        != Some(true)
    {
        throttled_log!(LOG_INTERVAL, warn, "No main window takes MCP requests");
        for id in request_ids(bytes) {
            reply(client, error_reply(id, UNAVAILABLE));
        }
    }
}

/// `rustdesk --mcp`: relays MCP messages between stdin/stdout and this user's
/// RustDesk window, and connects again after RustDesk restarts. Requests made
/// while RustDesk cannot be reached, or left unanswered when it closes the
/// connection, get an error response.
#[tokio::main(flavor = "current_thread")]
pub async fn run_stdio() {
    let mut lines = BufReader::new(tokio::io::stdin()).lines();
    let mut stdout = tokio::io::stdout();
    let mut conn: Option<ConnectionTmpl<ConnectionClient>> = None;
    // Requests sent to RustDesk and not yet answered, by their JSON-encoded id.
    let mut pending = HashMap::new();
    loop {
        tokio::select! {
            line = lines.next_line() => {
                let Ok(Some(line)) = line else { break };
                if line.trim().is_empty() {
                    continue;
                }
                if conn.is_none() {
                    conn = ipc::connect_mcp(CONNECT_TIMEOUT_MS, &postfix())
                        .await
                        .map_err(|err| {
                            throttled_log!(LOG_INTERVAL, warn, "Failed to reach RustDesk: {err}")
                        })
                        .ok();
                }
                let ids = request_ids(line.as_bytes());
                let sent = match conn.as_mut() {
                    Some(c) => c.send_raw(line.into_bytes().into()).await.is_ok(),
                    None => false,
                };
                if sent {
                    pending.extend(ids.into_iter().map(|id| (id.to_string(), id)));
                } else {
                    conn = None;
                    let closed = pending.drain().map(|(_, id)| (id, CLOSED));
                    for (id, message) in closed.chain(ids.into_iter().map(|id| (id, UNAVAILABLE))) {
                        if write_line(&mut stdout, error_reply(id, message).as_bytes()).await.is_err() {
                            return;
                        }
                    }
                }
            }
            res = next_message(&mut conn) => match res {
                Ok(bytes) => {
                    for id in response_ids(&bytes) {
                        pending.remove(&id.to_string());
                    }
                    if write_line(&mut stdout, &bytes).await.is_err() {
                        return;
                    }
                }
                Err(_) => {
                    conn = None;
                    for (_, id) in pending.drain() {
                        if write_line(&mut stdout, error_reply(id, CLOSED).as_bytes()).await.is_err() {
                            return;
                        }
                    }
                }
            }
        }
    }
}

async fn next_message(
    conn: &mut Option<ConnectionTmpl<ConnectionClient>>,
) -> ResultType<BytesMut> {
    match conn {
        Some(conn) => conn.next_raw().await,
        None => std::future::pending().await,
    }
}

// The MCP stdio transport delimits messages by newlines; JSON encoders escape
// those inside strings.
async fn write_line(stdout: &mut tokio::io::Stdout, message: &[u8]) -> std::io::Result<()> {
    stdout.write_all(message).await?;
    stdout.write_all(b"\n").await?;
    stdout.flush().await
}

#[derive(Deserialize)]
struct Envelope {
    #[serde(default)]
    id: Option<Value>,
    #[serde(default)]
    method: Option<IgnoredAny>,
}

// Reads only the ids: a screenshot result is megabytes of base64.
fn envelopes(message: &[u8]) -> Vec<Envelope> {
    if message.iter().find(|b| !b.is_ascii_whitespace()) == Some(&b'[') {
        serde_json::from_slice(message).unwrap_or_default()
    } else {
        serde_json::from_slice(message).map(|e| vec![e]).unwrap_or_default()
    }
}

/// Ids of the requests in a client message; notifications and responses have none.
fn request_ids(message: &[u8]) -> Vec<Value> {
    envelopes(message)
        .into_iter()
        .filter(|e| e.method.is_some())
        .filter_map(|e| e.id)
        .collect()
}

fn response_ids(message: &[u8]) -> Vec<Value> {
    envelopes(message)
        .into_iter()
        .filter(|e| e.method.is_none())
        .filter_map(|e| e.id)
        .collect()
}

fn error_reply(id: Value, message: &str) -> String {
    json!({
        "jsonrpc": "2.0",
        "id": id,
        "error": {"code": SERVER_ERROR, "message": message},
    })
    .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests_unanswered_by_rustdesk_get_an_error_with_their_id() {
        let batch = br#"[{"jsonrpc":"2.0","id":7,"method":"tools/list"},
            {"jsonrpc":"2.0","method":"notifications/initialized"},
            {"jsonrpc":"2.0","id":"a","result":{}}]"#;
        assert_eq!(request_ids(batch), vec![json!(7)]);
        assert_eq!(
            response_ids(br#"{"jsonrpc":"2.0","id":"x","result":{"content":[]}}"#),
            vec![json!("x")]
        );
        assert!(request_ids(b"not json").is_empty());
        let reply: Value = serde_json::from_str(&error_reply(json!(7), CLOSED)).unwrap();
        assert_eq!(reply["id"], 7);
        assert_eq!(reply["error"]["code"], SERVER_ERROR);
    }

    #[test]
    fn a_large_reply_does_not_stall_a_large_request() {
        // Without a main window, each request is answered with an error that
        // carries its id, so a long id makes a long reply.
        let request = |c: char| {
            json!({"jsonrpc": "2.0", "id": c.to_string().repeat(4 << 20), "method": "ping"})
                .to_string()
        };
        start().unwrap();
        let replies: ResultType<Vec<Value>> = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(async {
                let wait = Duration::from_secs(10);
                let mut conn = ipc::connect_mcp(CONNECT_TIMEOUT_MS, &postfix()).await?;
                conn.send_raw(request('x').into()).await?;
                tokio::time::timeout(wait, conn.send_raw(request('y').into())).await??;
                let mut replies = vec![];
                for _ in 0..2 {
                    let reply = tokio::time::timeout(wait, conn.next_raw()).await??;
                    replies.push(serde_json::from_slice::<Value>(&reply)?);
                }
                Ok(replies)
            });
        stop();
        let replies = replies.unwrap();
        for (reply, c) in replies.iter().zip(['x', 'y']) {
            assert_eq!(reply["id"].as_str().and_then(|id| id.chars().next()), Some(c));
            assert_eq!(reply["error"]["message"], UNAVAILABLE);
        }
    }
}
