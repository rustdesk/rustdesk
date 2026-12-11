use std::sync::Arc;

use base::message_proto::permission_info::Permission;
use base::message_proto::DisplayInfo;
use hbb_common::{
    anyhow::bail,
    base64::{engine::general_purpose::STANDARD, Engine},
};
use rmcp::{
    handler::server::{router::tool::ToolRouter, wrapper::Parameters},
    model::{CallToolResult, ContentBlock, ServerCapabilities, ServerConfig},
    schemars, tool, tool_handler, tool_router, ServerHandler,
};
use serde::Deserialize;
use serde_json::json;
use tokio::sync::Mutex;

use crate::{
    input,
    session::{Session, SessionConfig, SessionState},
};

const INSTRUCTIONS: &str = "RustDesk remote desktop control. Call desktop_connect(id, password) first; every other tool fails with a not-connected error until then. Coordinates are normalized 0.0-1.0 relative to the target display unless normalized=false. desktop_state reports displays, permissions and connection state; check it before acting.";

pub struct McpServer {
    tool_router: ToolRouter<Self>,
    session: Mutex<Option<Arc<Session>>>,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct ScreenshotArgs {
    #[schemars(
        description = "display index from desktop_state; default is the peer's current display"
    )]
    pub display: Option<i32>,
    #[schemars(
        description = "absolute path to also write the PNG to; the image is always returned as content too"
    )]
    pub save_path: Option<String>,
}

fn tool_error(message: impl Into<String>) -> CallToolResult {
    CallToolResult::error(vec![ContentBlock::text(message.into())])
}

impl Default for McpServer {
    fn default() -> Self {
        Self::new()
    }
}

fn default_true() -> bool {
    true
}

fn default_button() -> String {
    "left".to_owned()
}

fn default_amount() -> i32 {
    1
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct MousePointArgs {
    #[schemars(
        description = "0.0-1.0 within the target display when normalized (default), otherwise pixels relative to that display's top-left"
    )]
    pub x: f64,
    #[schemars(
        description = "0.0-1.0 within the target display when normalized (default), otherwise pixels relative to that display's top-left"
    )]
    pub y: f64,
    #[serde(default = "default_true")]
    #[schemars(description = "whether x/y are normalized coordinates; defaults to true")]
    pub normalized: bool,
    #[schemars(
        description = "display index from desktop_state; default is the peer's current display"
    )]
    pub display: Option<i32>,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct MouseClickArgs {
    #[schemars(
        description = "0.0-1.0 within the target display when normalized (default), otherwise pixels relative to that display's top-left"
    )]
    pub x: f64,
    #[schemars(
        description = "0.0-1.0 within the target display when normalized (default), otherwise pixels relative to that display's top-left"
    )]
    pub y: f64,
    #[serde(default = "default_button")]
    #[schemars(description = "mouse button: left, right or middle")]
    pub button: String,
    #[serde(default = "default_true")]
    #[schemars(description = "whether x/y are normalized coordinates; defaults to true")]
    pub normalized: bool,
    #[schemars(
        description = "display index from desktop_state; default is the peer's current display"
    )]
    pub display: Option<i32>,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct MouseDragArgs {
    #[schemars(
        description = "start x: 0.0-1.0 when normalized (default), otherwise pixels relative to the display"
    )]
    pub x1: f64,
    #[schemars(
        description = "start y: 0.0-1.0 when normalized (default), otherwise pixels relative to the display"
    )]
    pub y1: f64,
    #[schemars(
        description = "end x: 0.0-1.0 when normalized (default), otherwise pixels relative to the display"
    )]
    pub x2: f64,
    #[schemars(
        description = "end y: 0.0-1.0 when normalized (default), otherwise pixels relative to the display"
    )]
    pub y2: f64,
    #[serde(default = "default_button")]
    #[schemars(description = "mouse button: left, right or middle")]
    pub button: String,
    #[serde(default = "default_true")]
    #[schemars(description = "whether coordinates are normalized; defaults to true")]
    pub normalized: bool,
    #[schemars(
        description = "display index from desktop_state; default is the peer's current display"
    )]
    pub display: Option<i32>,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct MouseScrollArgs {
    #[schemars(
        description = "pointer x: 0.0-1.0 when normalized (default), otherwise pixels relative to the display"
    )]
    pub x: f64,
    #[schemars(
        description = "pointer y: 0.0-1.0 when normalized (default), otherwise pixels relative to the display"
    )]
    pub y: f64,
    #[schemars(description = "wheel direction: up, down, left or right")]
    pub direction: String,
    #[serde(default = "default_amount")]
    #[schemars(description = "number of wheel notches, >= 1")]
    pub amount: i32,
    #[serde(default = "default_true")]
    #[schemars(description = "whether x/y are normalized coordinates; defaults to true")]
    pub normalized: bool,
    #[schemars(
        description = "display index from desktop_state; default is the peer's current display"
    )]
    pub display: Option<i32>,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct KeyComboArgs {
    #[schemars(
        description = "key combo joined by '+', e.g. \"ctrl+alt+del\", \"ctrl+c\", \"enter\""
    )]
    pub keys: String,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct KeyNameArgs {
    #[schemars(description = "single key name, e.g. \"ctrl\", \"shift\", \"a\", \"f5\"")]
    pub key: String,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct TypeTextArgs {
    #[schemars(
        description = "text to type; for CJK text prefer clipboard_set + key_press(\"ctrl+v\")"
    )]
    pub text: String,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct ConnectArgs {
    #[schemars(description = "remote RustDesk ID")]
    pub id: String,
    #[serde(default)]
    #[schemars(
        description = "remote access password; empty means ask the peer for approval, which is not supported in P1"
    )]
    pub password: String,
    #[serde(default)]
    #[schemars(description = "force relay instead of a direct connection")]
    pub relay: bool,
    #[schemars(
        description = "custom rendezvous server host and its public key; default is the RustDesk public server"
    )]
    pub rendezvous_server: Option<String>,
    #[schemars(
        description = "custom rendezvous server public key; default is the RustDesk public server key"
    )]
    pub rendezvous_key: Option<String>,
}

#[derive(Debug, Deserialize, schemars::JsonSchema)]
pub struct ClipboardSetArgs {
    #[schemars(description = "text to put on the remote clipboard")]
    pub text: String,
}

fn permission(state: &SessionState, permission: Permission) -> bool {
    state
        .permissions
        .get(&(permission as i32))
        .copied()
        .unwrap_or(true)
}

fn state_json(state: &SessionState) -> serde_json::Value {
    let mut value = json!({
        "connected": state.connected,
        "id": state.peer_id,
        "via_relay": state.via_relay,
    });
    if let Some(info) = state.peer_info.as_ref() {
        value["hostname"] = json!(info.hostname);
        value["platform"] = json!(info.platform);
        value["version"] = json!(info.version);
        value["current_display"] = json!(info.current_display);
        value["displays"] = json!(info
            .displays
            .iter()
            .enumerate()
            .map(|(index, display)| json!({
                "index": index,
                "name": display.name,
                "width": display.width,
                "height": display.height,
                "x": display.x,
                "y": display.y,
                "online": display.online,
            }))
            .collect::<Vec<_>>());
        value["permissions"] = json!({
            "keyboard": permission(state, Permission::Keyboard),
            "clipboard": permission(state, Permission::Clipboard),
            "audio": permission(state, Permission::Audio),
            "file": permission(state, Permission::File),
        });
        value["last_clipboard_received"] = json!(state.last_clipboard.is_some());
    }
    if let Some(err) = state.last_error.as_ref() {
        value["last_error"] = json!(err);
    }
    value
}

fn display_of(session: &Session, index: Option<i32>) -> Result<(DisplayInfo, i32), CallToolResult> {
    let resolved = session
        .display_index(index)
        .map_err(|err| tool_error(err.to_string()))?;
    let display = session
        .display(Some(resolved))
        .map_err(|err| tool_error(err.to_string()))?;
    Ok((display, resolved))
}

fn resolve_point(
    x: f64,
    y: f64,
    normalized: bool,
    display: &DisplayInfo,
) -> hbb_common::ResultType<(i32, i32)> {
    if normalized {
        return input::normalized_to_pixels(x, y, display);
    }
    if x.fract() != 0.0 || y.fract() != 0.0 {
        bail!("pixel coordinates must be whole numbers: {x},{y}");
    }
    input::pixel_to_absolute(x as i32, y as i32, display)
}

fn mouse_result(sent: &[&str], x: i32, y: i32, display: i32) -> CallToolResult {
    CallToolResult::success(vec![ContentBlock::text(
        json!({ "sent": sent, "x": x, "y": y, "display": display }).to_string(),
    )])
}

#[tool_router(router = tool_router)]
impl McpServer {
    pub fn new() -> Self {
        Self {
            tool_router: Self::tool_router(),
            session: Mutex::new(None),
        }
    }

    async fn session(&self) -> Result<Arc<Session>, CallToolResult> {
        let mut guard = self.session.lock().await;
        let Some(session) = guard.as_ref().cloned() else {
            return Err(tool_error("not connected: call desktop_connect first"));
        };
        let state = session.state();
        if state.connected {
            return Ok(session);
        }
        *guard = None;
        Err(tool_error(match state.last_error {
            Some(reason) => format!("not connected: {reason}"),
            None => "not connected: call desktop_connect first".to_owned(),
        }))
    }

    pub fn tool_names() -> Vec<String> {
        let mut names: Vec<String> = Self::tool_router()
            .list_all()
            .into_iter()
            .map(|tool| tool.name.to_string())
            .collect();
        names.sort();
        names
    }

    #[tool(
        name = "desktop_connect",
        description = "Connect to a remote RustDesk peer; every other tool requires an open connection."
    )]
    async fn desktop_connect(&self, Parameters(args): Parameters<ConnectArgs>) -> CallToolResult {
        let mut guard = self.session.lock().await;
        if let Some(session) = guard.as_ref() {
            let state = session.state();
            if state.connected {
                return tool_error(format!(
                    "already connected to {}; call desktop_disconnect first",
                    state.peer_id
                ));
            }
        }
        *guard = None;
        drop(guard);

        let rendezvous_server = args.rendezvous_server.unwrap_or_else(|| {
            hbb_common::config::RENDEZVOUS_SERVERS
                .first()
                .copied()
                .unwrap_or_default()
                .to_owned()
        });
        let rendezvous_key = args
            .rendezvous_key
            .unwrap_or_else(|| hbb_common::config::RS_PUB_KEY.to_owned());
        let cfg = SessionConfig {
            peer_id: args.id,
            password: args.password,
            rendezvous_server,
            rendezvous_key,
            force_relay: args.relay,
        };
        let session = match Session::connect(cfg).await {
            Ok(session) => session,
            Err(err) => return tool_error(err.to_string()),
        };
        let value = state_json(&session.state());
        *self.session.lock().await = Some(Arc::new(session));
        CallToolResult::success(vec![ContentBlock::text(value.to_string())])
    }

    #[tool(
        name = "desktop_disconnect",
        description = "Close the current remote desktop session."
    )]
    async fn desktop_disconnect(&self) -> CallToolResult {
        let session = self.session.lock().await.take();
        let Some(session) = session else {
            return tool_error("not connected");
        };
        if let Err(err) = session.close().await {
            return tool_error(err.to_string());
        }
        CallToolResult::success(vec![ContentBlock::text(
            json!({ "disconnected": true }).to_string(),
        )])
    }

    #[tool(
        name = "desktop_state",
        description = "Report connection state, displays and permissions of the remote desktop."
    )]
    async fn desktop_state(&self) -> CallToolResult {
        let mut guard = self.session.lock().await;
        let Some(session) = guard.as_ref().cloned() else {
            return CallToolResult::success(vec![ContentBlock::text(
                json!({ "connected": false }).to_string(),
            )]);
        };
        let state = session.state();
        if !state.connected {
            *guard = None;
        }
        CallToolResult::success(vec![ContentBlock::text(state_json(&state).to_string())])
    }

    #[tool(
        name = "desktop_screenshot",
        description = "Capture a PNG screenshot of a display of the remote desktop."
    )]
    async fn desktop_screenshot(
        &self,
        Parameters(args): Parameters<ScreenshotArgs>,
    ) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let display = match session.display(args.display) {
            Ok(display) => display,
            Err(err) => return tool_error(err.to_string()),
        };
        let png = match session.screenshot(args.display, 15000).await {
            Ok(png) => png,
            Err(err) => return tool_error(err.to_string()),
        };
        if let Some(path) = args.save_path.as_deref() {
            if let Err(err) = std::fs::write(path, &png) {
                return tool_error(format!("failed to write {path}: {err}"));
            }
        }
        let index = match args.display {
            Some(index) => index,
            None => session
                .state()
                .peer_info
                .as_ref()
                .map(|info| info.current_display)
                .unwrap_or(0),
        };
        let meta = json!({
            "display": index,
            "width": display.width,
            "height": display.height,
            "bytes": png.len(),
            "saved_to": args.save_path,
        });
        CallToolResult::success(vec![
            ContentBlock::text(meta.to_string()),
            ContentBlock::image(STANDARD.encode(&png), "image/png"),
        ])
    }

    #[tool(
        name = "mouse_move",
        description = "Move the mouse pointer to a point on the remote display."
    )]
    async fn mouse_move(&self, Parameters(args): Parameters<MousePointArgs>) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let (display, index) = match display_of(&session, args.display) {
            Ok(value) => value,
            Err(error) => return error,
        };
        let (x, y) = match resolve_point(args.x, args.y, args.normalized, &display) {
            Ok(point) => point,
            Err(err) => return tool_error(err.to_string()),
        };
        if let Err(err) = session
            .send_mouse(input::mouse_mask(input::MOUSE_TYPE_MOVE, 0), x, y)
            .await
        {
            return tool_error(err.to_string());
        }
        mouse_result(&["move"], x, y, index)
    }

    #[tool(
        name = "mouse_click",
        description = "Click a mouse button at a point on the remote display."
    )]
    async fn mouse_click(&self, Parameters(args): Parameters<MouseClickArgs>) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let (display, index) = match display_of(&session, args.display) {
            Ok(value) => value,
            Err(error) => return error,
        };
        let (x, y) = match resolve_point(args.x, args.y, args.normalized, &display) {
            Ok(point) => point,
            Err(err) => return tool_error(err.to_string()),
        };
        let button = match input::button_mask(&args.button) {
            Ok(button) => button,
            Err(err) => return tool_error(err.to_string()),
        };
        for mask in [
            input::mouse_mask(input::MOUSE_TYPE_MOVE, 0),
            input::mouse_mask(input::MOUSE_TYPE_DOWN, button),
            input::mouse_mask(input::MOUSE_TYPE_UP, button),
        ] {
            if let Err(err) = session.send_mouse(mask, x, y).await {
                return tool_error(err.to_string());
            }
        }
        mouse_result(&["move", "down", "up"], x, y, index)
    }

    #[tool(
        name = "mouse_double_click",
        description = "Double-click a mouse button at a point on the remote display."
    )]
    async fn mouse_double_click(
        &self,
        Parameters(args): Parameters<MouseClickArgs>,
    ) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let (display, index) = match display_of(&session, args.display) {
            Ok(value) => value,
            Err(error) => return error,
        };
        let (x, y) = match resolve_point(args.x, args.y, args.normalized, &display) {
            Ok(point) => point,
            Err(err) => return tool_error(err.to_string()),
        };
        let button = match input::button_mask(&args.button) {
            Ok(button) => button,
            Err(err) => return tool_error(err.to_string()),
        };
        let down = input::mouse_mask(input::MOUSE_TYPE_DOWN, button);
        let up = input::mouse_mask(input::MOUSE_TYPE_UP, button);
        for mask in [
            input::mouse_mask(input::MOUSE_TYPE_MOVE, 0),
            down,
            up,
            down,
            up,
        ] {
            if let Err(err) = session.send_mouse(mask, x, y).await {
                return tool_error(err.to_string());
            }
        }
        mouse_result(&["move", "down", "up", "down", "up"], x, y, index)
    }

    #[tool(
        name = "mouse_drag",
        description = "Drag with a mouse button from one point to another on the remote display."
    )]
    async fn mouse_drag(&self, Parameters(args): Parameters<MouseDragArgs>) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let (display, index) = match display_of(&session, args.display) {
            Ok(value) => value,
            Err(error) => return error,
        };
        let (from_x, from_y) = match resolve_point(args.x1, args.y1, args.normalized, &display) {
            Ok(point) => point,
            Err(err) => return tool_error(err.to_string()),
        };
        let (to_x, to_y) = match resolve_point(args.x2, args.y2, args.normalized, &display) {
            Ok(point) => point,
            Err(err) => return tool_error(err.to_string()),
        };
        let button = match input::button_mask(&args.button) {
            Ok(button) => button,
            Err(err) => return tool_error(err.to_string()),
        };
        let down = input::mouse_mask(input::MOUSE_TYPE_DOWN, button);
        let up = input::mouse_mask(input::MOUSE_TYPE_UP, button);
        let move_mask = input::mouse_mask(input::MOUSE_TYPE_MOVE, 0);
        for (mask, x, y) in [
            (move_mask, from_x, from_y),
            (down, from_x, from_y),
            (move_mask, to_x, to_y),
            (up, to_x, to_y),
        ] {
            if let Err(err) = session.send_mouse(mask, x, y).await {
                return tool_error(err.to_string());
            }
        }
        mouse_result(&["move", "down", "move", "up"], to_x, to_y, index)
    }

    #[tool(
        name = "mouse_scroll",
        description = "Scroll the mouse wheel at a point on the remote display."
    )]
    async fn mouse_scroll(&self, Parameters(args): Parameters<MouseScrollArgs>) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let (display, index) = match display_of(&session, args.display) {
            Ok(value) => value,
            Err(error) => return error,
        };
        let (x, y) = match resolve_point(args.x, args.y, args.normalized, &display) {
            Ok(point) => point,
            Err(err) => return tool_error(err.to_string()),
        };
        let direction = match args.direction.to_ascii_lowercase().as_str() {
            "up" => input::ScrollDirection::Up,
            "down" => input::ScrollDirection::Down,
            "left" => input::ScrollDirection::Left,
            "right" => input::ScrollDirection::Right,
            other => return tool_error(format!("unknown scroll direction: {other}")),
        };
        let (dx, dy) = match input::scroll_delta(direction, args.amount) {
            Ok(delta) => delta,
            Err(err) => return tool_error(err.to_string()),
        };
        if let Err(err) = session
            .send_mouse(input::mouse_mask(input::MOUSE_TYPE_MOVE, 0), x, y)
            .await
        {
            return tool_error(err.to_string());
        }
        if let Err(err) = session
            .send_mouse(input::mouse_mask(input::MOUSE_TYPE_WHEEL, 0), dx, dy)
            .await
        {
            return tool_error(err.to_string());
        }
        mouse_result(&["move", "wheel"], x, y, index)
    }

    #[tool(
        name = "key_press",
        description = "Press and release a key combination on the remote desktop."
    )]
    async fn key_press(&self, Parameters(args): Parameters<KeyComboArgs>) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let platform = session
            .state()
            .peer_info
            .as_ref()
            .map(|info| info.platform.clone())
            .unwrap_or_else(|| "Windows".to_owned());
        let events = match input::key_events_for_combo(&args.keys, &platform) {
            Ok(events) => events,
            Err(err) => return tool_error(err.to_string()),
        };
        let sent = events.len();
        for event in events {
            if let Err(err) = session.send_key(event).await {
                return tool_error(err.to_string());
            }
        }
        CallToolResult::success(vec![ContentBlock::text(
            json!({ "sent": sent, "keys": args.keys }).to_string(),
        )])
    }

    #[tool(
        name = "key_down",
        description = "Hold down a key on the remote desktop."
    )]
    async fn key_down(&self, Parameters(args): Parameters<KeyNameArgs>) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let events = match input::key_events_for_name(&args.key, input::KeyAction::Down) {
            Ok(events) => events,
            Err(err) => return tool_error(err.to_string()),
        };
        for event in events {
            if let Err(err) = session.send_key(event).await {
                return tool_error(err.to_string());
            }
        }
        CallToolResult::success(vec![ContentBlock::text(
            json!({ "sent": 1, "key": args.key }).to_string(),
        )])
    }

    #[tool(name = "key_up", description = "Release a key on the remote desktop.")]
    async fn key_up(&self, Parameters(args): Parameters<KeyNameArgs>) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let events = match input::key_events_for_name(&args.key, input::KeyAction::Up) {
            Ok(events) => events,
            Err(err) => return tool_error(err.to_string()),
        };
        for event in events {
            if let Err(err) = session.send_key(event).await {
                return tool_error(err.to_string());
            }
        }
        CallToolResult::success(vec![ContentBlock::text(
            json!({ "sent": 1, "key": args.key }).to_string(),
        )])
    }

    #[tool(name = "type_text", description = "Type text on the remote desktop.")]
    async fn type_text(&self, Parameters(args): Parameters<TypeTextArgs>) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let chars = args.text.chars().count();
        if let Err(err) = session.type_text(&args.text).await {
            return tool_error(err.to_string());
        }
        CallToolResult::success(vec![ContentBlock::text(
            json!({ "sent": true, "chars": chars }).to_string(),
        )])
    }

    #[tool(
        name = "clipboard_set",
        description = "Send text to the clipboard of the remote desktop."
    )]
    async fn clipboard_set(
        &self,
        Parameters(args): Parameters<ClipboardSetArgs>,
    ) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        let bytes = args.text.len();
        if let Err(err) = session.set_clipboard(&args.text).await {
            return tool_error(err.to_string());
        }
        CallToolResult::success(vec![ContentBlock::text(
            json!({ "sent": true, "bytes": bytes }).to_string(),
        )])
    }

    #[tool(
        name = "clipboard_get",
        description = "Read the latest text the remote peer pushed to the clipboard."
    )]
    async fn clipboard_get(&self) -> CallToolResult {
        let session = match self.session().await {
            Ok(session) => session,
            Err(error) => return error,
        };
        match session.state().last_clipboard {
            Some(text) => CallToolResult::success(vec![ContentBlock::text(
                json!({ "text": text }).to_string(),
            )]),
            None => tool_error(
                "no clipboard content received yet; the peer pushes clipboard changes automatically",
            ),
        }
    }
}

#[tool_handler(router = self.tool_router)]
impl ServerHandler for McpServer {
    fn get_info(&self) -> ServerConfig {
        ServerConfig::new(ServerCapabilities::builder().enable_tools().build())
            .with_server_info(rmcp::model::Implementation::new(
                "rustdesk-mcp",
                env!("CARGO_PKG_VERSION"),
            ))
            .with_instructions(INSTRUCTIONS)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tool_names_are_the_p1_surface() {
        let names = McpServer::tool_names();
        assert_eq!(
            names,
            vec![
                "clipboard_get",
                "clipboard_set",
                "desktop_connect",
                "desktop_disconnect",
                "desktop_screenshot",
                "desktop_state",
                "key_down",
                "key_press",
                "key_up",
                "mouse_click",
                "mouse_double_click",
                "mouse_drag",
                "mouse_move",
                "mouse_scroll",
                "type_text",
            ]
        );
    }

    #[test]
    fn server_info_reports_this_crate() {
        use rmcp::ServerHandler;
        let info = McpServer::new().get_info();
        assert_eq!(info.server_info.name, "rustdesk-mcp");
        assert_eq!(info.server_info.version, env!("CARGO_PKG_VERSION"));
    }

    fn text_of(result: &CallToolResult) -> String {
        match &result.content[0] {
            ContentBlock::Text(text) => text.text.clone(),
            other => panic!("expected text content, got {other:?}"),
        }
    }

    #[tokio::test]
    async fn desktop_state_reports_disconnected_without_session() {
        let result = McpServer::new().desktop_state().await;
        assert_eq!(result.is_error, Some(false));
        assert_eq!(text_of(&result), "{\"connected\":false}");
    }

    #[tokio::test]
    async fn clipboard_get_without_session_reports_not_connected() {
        let result = McpServer::new().clipboard_get().await;
        assert!(text_of(&result).contains("not connected: call desktop_connect first"));
    }

    #[tokio::test]
    async fn clipboard_set_without_session_reports_not_connected() {
        let result = McpServer::new()
            .clipboard_set(Parameters(ClipboardSetArgs {
                text: "hello".to_owned(),
            }))
            .await;
        assert!(text_of(&result).contains("not connected: call desktop_connect first"));
    }

    #[tokio::test]
    async fn desktop_disconnect_without_session_reports_not_connected() {
        let result = McpServer::new().desktop_disconnect().await;
        assert_eq!(text_of(&result), "not connected");
    }
}
