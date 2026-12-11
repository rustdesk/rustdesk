use std::sync::Arc;

use hbb_common::base64::{engine::general_purpose::STANDARD, Engine};
use rmcp::{
    handler::server::{router::tool::ToolRouter, wrapper::Parameters},
    model::{CallToolResult, ContentBlock, ServerCapabilities, ServerConfig},
    schemars, tool, tool_handler, tool_router, ServerHandler,
};
use serde::Deserialize;
use serde_json::json;
use tokio::sync::Mutex;

use crate::session::Session;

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
    async fn desktop_connect(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "desktop_disconnect",
        description = "Close the current remote desktop session."
    )]
    async fn desktop_disconnect(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "desktop_state",
        description = "Report connection state, displays and permissions of the remote desktop."
    )]
    async fn desktop_state(&self) -> CallToolResult {
        CallToolResult::success(vec![ContentBlock::text("{\"connected\": false}")])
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
    async fn mouse_move(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "mouse_click",
        description = "Click a mouse button at a point on the remote display."
    )]
    async fn mouse_click(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "mouse_double_click",
        description = "Double-click a mouse button at a point on the remote display."
    )]
    async fn mouse_double_click(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "mouse_drag",
        description = "Drag with a mouse button from one point to another on the remote display."
    )]
    async fn mouse_drag(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "mouse_scroll",
        description = "Scroll the mouse wheel at a point on the remote display."
    )]
    async fn mouse_scroll(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "key_press",
        description = "Press and release a key combination on the remote desktop."
    )]
    async fn key_press(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "key_down",
        description = "Hold down a key on the remote desktop."
    )]
    async fn key_down(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(name = "key_up", description = "Release a key on the remote desktop.")]
    async fn key_up(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(name = "type_text", description = "Type text on the remote desktop.")]
    async fn type_text(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "clipboard_set",
        description = "Send text to the clipboard of the remote desktop."
    )]
    async fn clipboard_set(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "clipboard_get",
        description = "Read the latest text the remote peer pushed to the clipboard."
    )]
    async fn clipboard_get(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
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
}
