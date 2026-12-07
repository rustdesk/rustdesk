use super::{ipc_auth::ensure_portable_service_server_executable, ConnClient, ConnectionTmpl};
use crate::{platform::windows::get_current_process_session_id, portable_service::SHMEM_NAME};
use base::platform::windows::RAIIHandle;
use hbb_common::{anyhow::Context, bail, tokio::task::spawn_blocking, ResultType};
use std::os::windows::io::AsRawHandle;
use windows::Win32::{
    Foundation::{FILETIME, HANDLE},
    System::{
        Pipes::{GetNamedPipeServerProcessId, GetNamedPipeServerSessionId},
        Threading::{
            GetCurrentProcess, GetProcessTimes, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION,
        },
    },
};

fn creation_time(process: HANDLE) -> ResultType<u64> {
    let mut created = FILETIME::default();
    let mut exited = FILETIME::default();
    let mut kernel = FILETIME::default();
    let mut user = FILETIME::default();
    unsafe { GetProcessTimes(process, &mut created, &mut exited, &mut kernel, &mut user) }
        .context("Failed to read portable service launcher creation time")?;
    Ok((u64::from(created.dwHighDateTime) << u32::BITS) | u64::from(created.dwLowDateTime))
}

pub(crate) fn new_shmem_name() -> ResultType<String> {
    let pid = std::process::id();
    let created = creation_time(unsafe { GetCurrentProcess() })?;
    let nonce = hbb_common::rand::random::<u32>();
    Ok(format!("{SHMEM_NAME}_{pid}_{created:016x}_{nonce:08x}"))
}

fn launcher_identity(shmem_name: &str) -> ResultType<(u32, u64)> {
    let mut parts = shmem_name.rsplitn(4, '_');
    let (Some(nonce), Some(created), Some(pid), Some(SHMEM_NAME)) =
        (parts.next(), parts.next(), parts.next(), parts.next())
    else {
        bail!("Missing portable service launcher identity");
    };
    u32::from_str_radix(nonce, 16).context("Invalid portable service launch nonce")?;
    Ok((
        pid.parse()
            .context("Invalid portable service launcher PID")?,
        u64::from_str_radix(created, 16)
            .context("Invalid portable service launcher creation time")?,
    ))
}

pub(super) async fn connect(
    ms_timeout: u64,
    path: &str,
    shmem_name: &str,
) -> ResultType<ConnectionTmpl<ConnClient>> {
    let (launcher_pid, created) = launcher_identity(shmem_name)?;
    let client = super::connect_with_path(ms_timeout, path).await?;
    spawn_blocking(move || {
        ensure_launcher(client.inner.get_ref(), launcher_pid, created)?;
        Ok(client)
    })
    .await?
}

fn ensure_launcher(client: &ConnClient, launcher_pid: u32, created: u64) -> ResultType<()> {
    let pipe = HANDLE(client.as_raw_handle());
    let mut server_pid = 0;
    unsafe { GetNamedPipeServerProcessId(pipe, &mut server_pid) }
        .context("Failed to identify the portable service IPC server")?;
    if server_pid == 0 || server_pid != launcher_pid {
        bail!("Portable service IPC server is not the launching process");
    }
    let mut session = 0;
    unsafe { GetNamedPipeServerSessionId(pipe, &mut session) }
        .context("Failed to identify the portable service IPC server session")?;
    if get_current_process_session_id() != Some(session) {
        bail!("Portable service IPC server belongs to a different session");
    }
    let process = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, server_pid) }
        .context("Failed to open the portable service IPC server process")?;
    let _process = RAIIHandle(process.0.cast());
    if creation_time(process)? != created {
        bail!("Portable service IPC server creation time does not match the launcher");
    }
    ensure_portable_service_server_executable(server_pid)
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::tokio::{self, io::AsyncReadExt, time::timeout};
    use parity_tokio_ipc::Endpoint;
    use std::{io::ErrorKind, time::Duration};

    #[tokio::test]
    async fn portable_ipc_rejects_wrong_launcher_before_sending() {
        let path = parity_tokio_ipc::dummy_endpoint();
        let mut listener = Endpoint::new(path.clone()).incoming().unwrap();
        let (pid, created) = launcher_identity(&new_shmem_name().unwrap()).unwrap();
        for (pid, created) in [(pid.wrapping_add(1), created), (pid, created - 1)] {
            let name = format!("{SHMEM_NAME}_{pid}_{created:016x}_12345678");
            assert!(connect(1_000, &path, &name).await.is_err());
            let read = timeout(Duration::from_secs(3), async {
                let mut server = listener.next().await.unwrap().unwrap();
                server.read(&mut [0u8; 1]).await
            })
            .await
            .expect("waiting for the rejected pipe to close");
            match read {
                Ok(bytes) => assert_eq!(bytes, 0),
                Err(error) => assert_eq!(error.kind(), ErrorKind::BrokenPipe),
            }
        }
    }

    #[tokio::test]
    async fn portable_ipc_accepts_launching_process() {
        let path = parity_tokio_ipc::dummy_endpoint();
        let _listener = Endpoint::new(path.clone()).incoming().unwrap();
        assert!(connect(1_000, &path, &new_shmem_name().unwrap())
            .await
            .is_ok());
    }
}
