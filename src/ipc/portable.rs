use super::{ConnClient, ConnectionTmpl};
use crate::{
    platform::windows::{get_current_process_session_id, get_session_id_of_process},
    portable_service::{PORTABLE_SERVICE_STARTUP_TIMEOUT, SHMEM_NAME},
};
use hbb_common::{anyhow::Context, bail, tokio::sync::oneshot, ResultType};
use std::{
    ffi::OsString,
    os::windows::{
        ffi::OsStringExt,
        io::{AsRawHandle, FromRawHandle, OwnedHandle},
    },
};
use windows::{
    core::PWSTR,
    Win32::{
        Foundation::{FILETIME, HANDLE},
        System::{
            Pipes::{GetNamedPipeServerProcessId, GetNamedPipeServerSessionId},
            Threading::{
                GetCurrentProcess, GetProcessTimes, OpenProcess, QueryFullProcessImageNameW,
                PROCESS_NAME_FORMAT, PROCESS_NAME_NATIVE, PROCESS_QUERY_LIMITED_INFORMATION,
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

pub(super) async fn connect(
    ms_timeout: u64,
    path: &str,
    shmem_name: &str,
) -> ResultType<ConnectionTmpl<ConnClient>> {
    let (launcher_pid, created) = launcher_identity(shmem_name)?;
    let (sender, receiver) = oneshot::channel();
    // Hash before connecting so file I/O cannot consume the handshake timeout.
    // A dedicated thread keeps impersonation off reusable runtime workers.
    std::thread::Builder::new().spawn(move || {
        if sender.send(verify_launcher(launcher_pid, created)).is_err() {
            hbb_common::log::trace!(
                "Portable service connection was cancelled during launcher verification"
            );
        }
    })?;
    let launcher = wait_for_verified_launcher(receiver).await?;
    let client = connect_to_launcher(ms_timeout, path, launcher_pid).await;
    // Pin the process object through the pipe check so its PID cannot be reused.
    drop(launcher);
    client
}

async fn wait_for_verified_launcher(
    receiver: oneshot::Receiver<ResultType<OwnedHandle>>,
) -> ResultType<OwnedHandle> {
    hbb_common::tokio::time::timeout(PORTABLE_SERVICE_STARTUP_TIMEOUT, receiver)
        .await
        .context("Timed out verifying the portable service launcher")?
        .context("Portable service launcher verification stopped")?
}

fn verify_launcher(pid: u32, created: u64) -> ResultType<OwnedHandle> {
    let process = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) }
        .context("Failed to open the portable service launcher")?;
    let launcher = unsafe { OwnedHandle::from_raw_handle(process.0) };
    if creation_time(process)? != created {
        bail!("Portable service launcher creation time does not match the launch request");
    }
    let session =
        get_current_process_session_id().context("Failed to identify the helper session")?;
    if get_session_id_of_process(pid) != Some(session) {
        bail!("Portable service launcher belongs to a different session");
    }
    let current = unsafe { GetCurrentProcess() };
    if process_image_name(process, PROCESS_NAME_NATIVE)?
        != process_image_name(current, PROCESS_NAME_NATIVE)?
    {
        #[cfg(feature = "flutter")]
        bail!("Portable service launcher executable does not match the helper");
        #[cfg(not(feature = "flutter"))]
        verify_copied_image(process)?;
    }
    Ok(launcher)
}

fn process_image_name(process: HANDLE, format: PROCESS_NAME_FORMAT) -> ResultType<OsString> {
    const MAX_IMAGE_PATH: usize = 32 * 1024;
    let mut path = vec![0u16; MAX_IMAGE_PATH];
    let mut len = path.len() as u32;
    unsafe { QueryFullProcessImageNameW(process, format, PWSTR(path.as_mut_ptr()), &mut len) }
        .context("Failed to query the executable path for portable service verification")?;
    Ok(OsString::from_wide(&path[..len as usize]))
}

#[cfg(not(feature = "flutter"))]
fn verify_copied_image(launcher: HANDLE) -> ResultType<()> {
    use windows::{
        core::Owned,
        Win32::{
            Security::{TOKEN_DUPLICATE, TOKEN_QUERY},
            System::Threading::OpenProcessToken,
        },
    };

    let mut token = HANDLE::default();
    unsafe { OpenProcessToken(launcher, TOKEN_QUERY | TOKEN_DUPLICATE, &mut token) }
        .context("Failed to open the portable service launcher's logon token")?;
    let token = unsafe { Owned::new(token) };
    let helper = std::fs::File::open(std::env::current_exe()?)?;
    verify_launcher_copy(launcher, *token, helper)
}

#[cfg(any(not(feature = "flutter"), test))]
pub(super) fn verify_launcher_copy(
    launcher: HANDLE,
    token: HANDLE,
    helper: std::fs::File,
) -> ResultType<()> {
    use super::ipc_auth::hash_open_file;
    use windows::Win32::{
        Security::{ImpersonateLoggedOnUser, RevertToSelf},
        System::Threading::PROCESS_NAME_WIN32,
    };

    unsafe { ImpersonateLoggedOnUser(token) }
        .context("Failed to access the launcher's executable as its user")?;
    let original = process_image_name(launcher, PROCESS_NAME_WIN32)
        .and_then(|path| Ok(std::fs::File::open(path)?));
    unsafe { RevertToSelf() }.context("Failed to leave the launcher's logon context")?;
    let original = original.context("Failed to open the portable service launcher's executable")?;
    if hash_open_file(original)? != hash_open_file(helper)? {
        bail!("Portable service launcher executable does not match the helper");
    }
    Ok(())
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

    #[tokio::test]
    async fn portable_ipc_accepts_launching_process() {
        let path = parity_tokio_ipc::dummy_endpoint();
        let _listener = Endpoint::new(path.clone()).incoming().unwrap();
        assert!(connect(1_000, &path, &new_shmem_name().unwrap())
            .await
            .is_ok());
    }

    #[tokio::test]
    async fn portable_ipc_reports_stale_launcher_even_without_a_listener() {
        let (pid, created) = launcher_identity(&new_shmem_name().unwrap()).unwrap();
        let name = format!("{SHMEM_NAME}_{pid}_{:016x}_12345678", created - 1);
        let path = parity_tokio_ipc::dummy_endpoint();
        let error = connect(1_000, &path, &name).await.err().unwrap();
        assert!(error.to_string().contains("creation time"), "{error:#}");
    }

    #[tokio::test(start_paused = true)]
    async fn portable_ipc_times_out_when_launcher_verification_stalls() {
        let (_worker, receiver) = oneshot::channel();
        let error = timeout(
            PORTABLE_SERVICE_STARTUP_TIMEOUT + Duration::from_secs(1),
            wait_for_verified_launcher(receiver),
        )
        .await
        .expect("launcher verification exceeded the startup deadline")
        .unwrap_err();
        assert!(error.is::<tokio::time::error::Elapsed>(), "{error:#}");
    }
}
