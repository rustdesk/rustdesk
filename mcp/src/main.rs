use rmcp::ServiceExt;
use rustdesk_mcp::tools;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    hbb_common::env_logger::Builder::from_env(
        hbb_common::env_logger::Env::default().default_filter_or("info"),
    )
    .target(hbb_common::env_logger::Target::Stderr)
    .init();
    let service = tools::McpServer::new()
        .serve(rmcp::transport::stdio())
        .await?;
    service.waiting().await?;
    Ok(())
}
