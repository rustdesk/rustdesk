use crate::{
    ipc::{ConnClient, ConnectionTmpl},
    platform::windows::get_current_process_session_id,
    portable_service::SHMEM_NAME,
};
use hbb_common::{anyhow::Context, bail, ResultType};
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use windows::{
    core::PWSTR,
    Win32::{
        Foundation::{FILETIME, HANDLE},
        System::{
            Pipes::{GetNamedPipeServerProcessId, GetNamedPipeServerSessionId},
            Threading::{
                GetCurrentProcess, GetProcessTimes, OpenProcess, QueryFullProcessImageNameW,
                PROCESS_NAME_NATIVE, PROCESS_QUERY_LIMITED_INFORMATION,
            },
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

pub(crate) async fn connect(
    ms_timeout: u64,
    path: &str,
    shmem_name: &str,
) -> ResultType<ConnectionTmpl<ConnClient>> {
    let (launcher_pid, created) = launcher_identity(shmem_name)?;
    let launcher = verify_launcher(launcher_pid, created)?;
    let client = connect_to_launcher(ms_timeout, path, launcher_pid).await;
    // Pin the process object through the pipe check so its PID cannot be reused.
    drop(launcher);
    client
}

fn verify_launcher(pid: u32, created: u64) -> ResultType<OwnedHandle> {
    let process = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) }
        .context("Failed to open the portable service launcher")?;
    let launcher = unsafe { OwnedHandle::from_raw_handle(process.0) };
    if creation_time(process)? != created {
        bail!("Portable service launcher creation time does not match the launch request");
    }
    if process_image_name(process)? != process_image_name(unsafe { GetCurrentProcess() })? {
        bail!("Portable service launcher executable does not match the helper");
    }
    Ok(launcher)
}

fn process_image_name(process: HANDLE) -> ResultType<Vec<u16>> {
    const MAX_IMAGE_PATH: usize = 32 * 1024;
    let mut path = vec![0u16; MAX_IMAGE_PATH];
    let mut len = path.len() as u32;
    let buffer = PWSTR(path.as_mut_ptr());
    unsafe { QueryFullProcessImageNameW(process, PROCESS_NAME_NATIVE, buffer, &mut len) }
        .context("Failed to query the executable path for portable service verification")?;
    path.truncate(len as usize);
    Ok(path)
}

async fn connect_to_launcher(
    ms_timeout: u64,
    path: &str,
    launcher_pid: u32,
) -> ResultType<ConnectionTmpl<ConnClient>> {
    let client = super::connect_with_path(ms_timeout, path).await?;
    let pipe = HANDLE(client.inner.get_ref().as_raw_handle());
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
    Ok(client)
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
        assert!(
            connect_to_launcher(1_000, &path, std::process::id().wrapping_add(1))
                .await
                .is_err()
        );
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

    #[test]
    fn portable_ipc_rejects_a_different_launcher_image() {
        use std::{
            os::windows::process::CommandExt,
            path::PathBuf,
            process::{Command, Stdio},
        };
        use windows::Win32::System::Threading::CREATE_NO_WINDOW;

        let system = PathBuf::from(std::env::var_os("SystemRoot").unwrap());
        let mut child = Command::new(system.join("System32/sort.exe"))
            .creation_flags(CREATE_NO_WINDOW.0)
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .spawn()
            .unwrap();
        let created = creation_time(HANDLE(child.as_raw_handle())).unwrap();
        let result = verify_launcher(child.id(), created);
        child.wait().unwrap();
        assert!(result
            .unwrap_err()
            .to_string()
            .contains("executable does not match"));
    }
}
