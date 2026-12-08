use rmcp::{
    handler::server::router::tool::ToolRouter,
    model::{CallToolResult, ContentBlock, ServerCapabilities, ServerConfig},
    tool, tool_handler, tool_router, ServerHandler,
};

const INSTRUCTIONS: &str = "RustDesk remote desktop control. Call desktop_connect(id, password) first; every other tool fails with a not-connected error until then. Coordinates are normalized 0.0-1.0 relative to the target display unless normalized=false. desktop_state reports displays, permissions and connection state; check it before acting.";

pub struct McpServer {
    tool_router: ToolRouter<Self>,
}

#[tool_router(router = tool_router)]
impl McpServer {
    pub fn new() -> Self {
        Self {
            tool_router: Self::tool_router(),
        }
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
    async fn desktop_screenshot(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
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

    #[tool(
        name = "key_up",
        description = "Release a key on the remote desktop."
    )]
    async fn key_up(&self) -> CallToolResult {
        CallToolResult::error(vec![ContentBlock::text("not implemented yet")])
    }

    #[tool(
        name = "type_text",
        description = "Type text on the remote desktop."
    )]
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
        assert_eq!(names, vec![
            "clipboard_get", "clipboard_set", "desktop_connect", "desktop_disconnect",
            "desktop_screenshot", "desktop_state", "key_down", "key_press", "key_up",
            "mouse_click", "mouse_double_click", "mouse_drag", "mouse_move", "mouse_scroll",
            "type_text",
        ]);
    }

    #[test]
    fn server_info_reports_this_crate() {
        use rmcp::ServerHandler;
        let info = McpServer::new().get_info();
        assert_eq!(info.server_info.name, "rustdesk-mcp");
        assert_eq!(info.server_info.version, env!("CARGO_PKG_VERSION"));
    }
}
