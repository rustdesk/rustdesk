use super::{
    credentials::{digest, verified_snapshot, Approvals, Grant, PinProof, REQUIRED},
    unix_credentials::{verified_main, verify_main_peer},
    Connection, Data,
};
use hbb_common::{
    anyhow::{anyhow, ensure},
    config::{Config, Config2},
    libc,
    rand::{rngs::OsRng, RngCore},
    tokio, ResultType,
};
use serde_derive::{Deserialize, Serialize};
use std::{
    fmt,
    io::ErrorKind,
    sync::{Mutex, MutexGuard, OnceLock},
    time::Instant,
};

const TIMEOUT_MS: u64 = 1_000;
static ISSUED: OnceLock<Mutex<Approvals>> = OnceLock::new();
static CLIENT: Mutex<Option<Grant>> = Mutex::new(None);

#[derive(Clone, Serialize, Deserialize)]
pub enum Request {
    Configured,
    Verify(PinProof),
    Approve(Grant),
    Authorize(Grant),
    IsActive(Grant),
    ReadSnapshot(String),
}

impl fmt::Debug for Request {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("CredentialGrant")
    }
}

fn approvals() -> MutexGuard<'static, Approvals> {
    ISSUED.get_or_init(Default::default).lock().unwrap()
}

pub(super) fn authenticate(peer: u32, token: &Grant) -> bool {
    approvals().authenticate(peer, token, Instant::now())
}

pub(super) async fn read_snapshot(peer: u32, candidate: &str) -> Data {
    let candidate = candidate.to_owned();
    let result = crate::trusted_devices::config::update(move || {
        let snapshot = Config2::get_for_sync()?;
        let mut snapshot = if peer == 0 {
            snapshot
        } else {
            verified_snapshot(snapshot, &candidate, ISSUED.get_or_init(Default::default))?
        };
        super::remove_preserved_keys(&mut snapshot.options);
        Ok(Data::SyncConfig(Some((Config::get(), snapshot).into())))
    })
    .await;
    result.unwrap_or_else(|err| Data::SecurityConfigError(err.to_string()))
}

pub(super) async fn perform(peer: u32, request: &Request) -> Data {
    let result = match request {
        Request::Configured => Ok(!Config::get_unlock_pin().is_empty()),
        Request::Verify(proof) => approvals().verify_pin(peer, proof, &Config::get_unlock_pin()),
        Request::Approve(key) if peer == 0 => {
            let uid = unsafe { libc::geteuid() };
            Ok(approvals().approve(uid, *key, Instant::now()))
        }
        #[cfg(target_os = "macos")]
        Request::Approve(key) if peer == unsafe { libc::geteuid() } => {
            macos_admin(peer, *key).await
        }
        Request::Approve(_) => Err(anyhow!(REQUIRED)),
        Request::Authorize(token) => Ok(authenticate(peer, token)),
        Request::IsActive(token) => Ok(approvals().is_active(peer, token, Instant::now())),
        Request::ReadSnapshot(pin) => return read_snapshot(peer, pin).await,
    };
    Data::CredentialGrantResult(result.map_err(|err| err.to_string()))
}

#[cfg(target_os = "macos")]
async fn macos_admin(peer: u32, key: Grant) -> ResultType<bool> {
    if !tokio::task::spawn_blocking(crate::platform::unix_approval::confirm).await?? {
        return Ok(false);
    }
    ensure!(
        approvals().approve(peer, key, Instant::now()),
        "Please try later"
    );
    Ok(true)
}

async fn exchange(stream: &mut Connection, request: Request) -> ResultType<bool> {
    #[cfg(target_os = "macos")]
    let interactive = matches!(request, Request::Approve(_)) && unsafe { libc::geteuid() } != 0;
    stream.send(&Data::CredentialGrant(request)).await?;
    #[cfg(target_os = "macos")]
    if interactive {
        // The user may take longer than the IPC timeout to answer the system prompt.
        return grant_result(stream.next().await?);
    }
    grant_result(stream.next_timeout(TIMEOUT_MS).await?)
}

fn grant_result(reply: Option<Data>) -> ResultType<bool> {
    match reply {
        Some(Data::CredentialGrantResult(result)) => result.map_err(|err| anyhow!(err)),
        _ => Err(anyhow!("Unexpected settings authorization response")),
    }
}

pub(super) async fn use_cached(stream: &mut Connection) -> ResultType<()> {
    let token = (*CLIENT.lock().unwrap()).ok_or_else(|| anyhow!(REQUIRED))?;
    ensure!(
        exchange(stream, Request::Authorize(token)).await?,
        "{REQUIRED}"
    );
    Ok(())
}

pub(super) fn cache_confirmed_pin(stream: &Connection, pin: &str) {
    // A GUI that hosts the main listener already shares its authoritative cache.
    if matches!(stream.peer_pid(), Some(pid) if pid != std::process::id()) {
        Config::cache_unlock_pin(pin);
    }
}

async fn confirm_existing(
    stream: &mut Connection,
    candidate: Option<String>,
    token: Grant,
) -> ResultType<bool> {
    let confirmed = if let Some(pin) = candidate {
        exchange(
            stream,
            Request::Verify(PinProof {
                candidate: pin,
                grant: None,
            }),
        )
        .await?
    } else {
        tokio::task::spawn_blocking(crate::platform::unix_approval::confirm).await??
    };
    if confirmed {
        ensure!(
            exchange(stream, Request::Authorize(token)).await?,
            "{REQUIRED}"
        );
    }
    Ok(confirmed)
}

pub(super) async fn unlock(stream: &mut Connection, candidate: Option<String>) -> ResultType<bool> {
    let cached = *CLIENT.lock().unwrap();
    if let Some(token) = cached {
        if exchange(stream, Request::IsActive(token)).await? {
            return confirm_existing(stream, candidate, token).await;
        }
    }
    let mut token = Grant::default();
    OsRng
        .try_fill_bytes(&mut token)
        .map_err(|err| anyhow!("Could not generate a credential grant: {err}"))?;
    let key = digest(&token);
    let accepted = if let Some(pin) = candidate {
        exchange(
            stream,
            Request::Verify(PinProof {
                candidate: pin,
                grant: Some(key),
            }),
        )
        .await?
    } else {
        #[cfg(target_os = "linux")]
        {
            let uid = unsafe { libc::geteuid() };
            tokio::task::spawn_blocking(move || crate::platform::unix_approval::request(uid, &key))
                .await??;
        }
        #[cfg(target_os = "macos")]
        if !exchange(stream, Request::Approve(key)).await? {
            return Ok(false);
        }
        exchange(stream, Request::Authorize(token)).await?
    };
    if accepted {
        *CLIENT.lock().unwrap() = Some(token);
    }
    Ok(accepted)
}

#[tokio::main(flavor = "current_thread")]
pub(crate) async fn admin_approve(uid: &str, encoded: &str) -> ResultType<()> {
    ensure!(
        unsafe { libc::geteuid() } == 0 && crate::platform::is_installed(),
        "{REQUIRED}"
    );
    let mut key = Grant::default();
    hex::decode_to_slice(encoded, &mut key)?;
    let mut main = verified_main(TIMEOUT_MS, uid.parse()?).await?;
    ensure!(
        exchange(&mut main, Request::Approve(key)).await?,
        "{REQUIRED}"
    );
    Ok(())
}

fn listener_absent(err: &hbb_common::anyhow::Error) -> bool {
    err.downcast_ref::<std::io::Error>().is_some_and(|error| {
        matches!(
            error.kind(),
            ErrorKind::NotFound | ErrorKind::ConnectionRefused
        )
    })
}

#[tokio::main(flavor = "current_thread")]
pub(crate) async fn gui_request(action: &str) -> ResultType<String> {
    let uid = unsafe { libc::geteuid() };
    let mut main = match super::connect_with_path(TIMEOUT_MS, &Config::ipc_path("")).await {
        Ok(main) => main,
        Err(err) if matches!(action, "unlock-method" | "status") && listener_absent(&err) => {
            return Ok("offline".into());
        }
        Err(err) => return Err(err),
    };
    verify_main_peer(&main, uid)?;
    let root = uid == 0;
    let accepted = match action {
        "unlock-method" => {
            let configured = exchange(&mut main, Request::Configured).await?;
            if !configured {
                cache_confirmed_pin(&main, "");
            }
            return Ok(if configured { "pin" } else { "admin" }.into());
        }
        "pin-set" => exchange(&mut main, Request::Configured).await?,
        "status" => {
            let token = *CLIENT.lock().unwrap();
            match token {
                Some(token) if !root => exchange(&mut main, Request::Authorize(token)).await?,
                _ => root,
            }
        }
        "admin" => root || unlock(&mut main, None).await?,
        _ => match action.split_once(':') {
            Some(("pin", pin)) => unlock(&mut main, Some(pin.to_owned())).await?,
            Some(("check-pin", pin)) => {
                let verified = exchange(
                    &mut main,
                    Request::Verify(PinProof {
                        candidate: pin.to_owned(),
                        grant: None,
                    }),
                )
                .await?;
                if verified {
                    cache_confirmed_pin(&main, pin);
                }
                verified
            }
            _ => return Err(anyhow!("Unknown settings authorization request")),
        },
    };
    Ok(accepted.to_string())
}
