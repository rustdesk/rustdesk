use super::{
    ensure_pipe_security, open_pipe_when_ready, platform, server_pid, AUTH_LOG_INTERVAL,
    CLIENT_ACCESS, SYSTEM_SID,
};
use crate::ipc::{ipc_auth, Connection};
use hbb_common::{
    anyhow::{ensure, Context},
    config::Config,
    timeout, ResultType,
};
use parity_tokio_ipc::{ConnectionClient, SecurityAttributes};
use std::os::windows::io::AsRawHandle;
use windows::Win32::{
    Foundation::HANDLE,
    System::Pipes::{GetNamedPipeClientSessionId, GetNamedPipeServerSessionId},
};

pub(in crate::ipc) const POSTFIX: &str = "_cm";
const MAIN_PEER_TIMEOUT_MS: u64 = 1_000;
const NO_OTHER_ACCESS: u32 = 0;

fn current_session() -> ResultType<u32> {
    platform::get_current_process_session_id()
        .context("Failed to resolve connection manager session")
}

pub(in crate::ipc) fn listener_security_attributes() -> std::io::Result<SecurityAttributes> {
    let owner = platform::current_process_user_sid_string().map_err(std::io::Error::other)?;
    let sddl = format!("O:{owner}D:P(A;;GA;;;SY)(A;;GA;;;{owner})");
    SecurityAttributes::from_sddl(&sddl)
}

pub(super) fn verify_server(client: &ConnectionClient) -> ResultType<()> {
    let session = current_session()?;
    let owner = platform::ipc_session_user_sid_string(session)?;
    ensure_server(client, session, &owner)
}

pub(super) fn ensure_server(
    client: &ConnectionClient,
    session: u32,
    owner_sid: &str,
) -> ResultType<()> {
    let pipe = HANDLE(client.as_raw_handle());
    ensure_pipe_security(pipe, Some(owner_sid), NO_OTHER_ACCESS)?;
    let mut peer_session = 0;
    unsafe { GetNamedPipeServerSessionId(pipe, &mut peer_session) }
        .context("Failed to resolve connection manager server session")?;
    ensure!(
        peer_session == session,
        "Unexpected connection manager server session"
    );
    ipc_auth::ensure_peer_executable_matches_current_by_pid_opt(Some(server_pid(pipe)?), POSTFIX)
}

pub(crate) async fn authorize_client(stream: &Connection) -> bool {
    if let Err(err) = verify_client(stream).await {
        hbb_common::throttled_log!(
            AUTH_LOG_INTERVAL,
            warn,
            "Rejected connection manager IPC client: {err:#}"
        );
        return false;
    }
    true
}

pub(super) async fn verify_client(stream: &Connection) -> ResultType<()> {
    let mut peer_session = 0;
    {
        let pipe = HANDLE(stream.inner.get_ref().as_raw_handle());
        unsafe { GetNamedPipeClientSessionId(pipe, &mut peer_session) }
            .context("Failed to resolve connection manager client session")?;
    }
    ensure!(
        peer_session == current_session()?,
        "Unexpected connection manager client session"
    );
    let pid = stream
        .peer_pid()
        .context("Failed to resolve connection manager client process")?;
    if let Err(image_error) =
        ipc_auth::ensure_peer_executable_matches_current_by_pid_opt(Some(pid), POSTFIX)
    {
        // The protected main pipe identifies the SYSTEM host even when process inspection is denied.
        verify_system_host(pid).await.with_context(|| {
            format!("Could not verify connection manager client: {image_error:#}")
        })?;
    }
    Ok(())
}

async fn verify_system_host(client_pid: u32) -> ResultType<()> {
    let main_path = Config::ipc_path("");
    let main = timeout(MAIN_PEER_TIMEOUT_MS, open_pipe_when_ready(&main_path)).await??;
    let pipe = HANDLE(main.as_raw_handle());
    ensure_pipe_security(pipe, Some(SYSTEM_SID), CLIENT_ACCESS)?;
    ensure!(
        server_pid(pipe)? == client_pid,
        "Connection manager client is not the SYSTEM host"
    );
    Ok(())
}
