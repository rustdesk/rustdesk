use super::{CMD_LOGINCTL, LOGIND_SESSION_ARG};
use dbus::{
    blocking::{stdintf::org_freedesktop_dbus::Properties, Connection},
    Path,
};
use hbb_common::{
    anyhow::{ensure, Context},
    timeout, tokio, users, whoami, ResultType,
};

const SESSION_LOOKUP_TIMEOUT_MS: u64 = 2_000;
const DBUS_TIMEOUT: std::time::Duration =
    std::time::Duration::from_millis(SESSION_LOOKUP_TIMEOUT_MS);
const LOGIN1: &str = "org.freedesktop.login1";
const LOGIN1_PATH: &str = "/org/freedesktop/login1";

pub(crate) async fn is_allowed() -> ResultType<bool> {
    let arg = std::env::args_os().nth(2).unwrap_or_default();
    let selector = logind_selector(arg.to_str().filter(|_| crate::is_server()));
    session_allows_terminal(users::get_effective_uid(), selector).await
}

fn logind_selector(arg: Option<&str>) -> Option<&str> {
    match arg.and_then(|arg| arg.strip_prefix(LOGIND_SESSION_ARG)) {
        Some("") => None, // The service explicitly marked a greeter fallback.
        None => Some(""), // Even on logind v237, an empty selector means the caller's own session.
        Some(id) => Some(id),
    }
}

async fn session_allows_terminal(uid: u32, selector: Option<&str>) -> ResultType<bool> {
    if uid != 0 {
        return Ok(true);
    }
    let Some(id) = selector else { return Ok(false) };
    let mut cmd = tokio::process::Command::new(CMD_LOGINCTL.as_str());
    cmd.kill_on_drop(true).args(["show-session", "--all"]);
    for field in [
        "Id", "User", "Class", "Active", "Remote", "Seat", "Type", "Display",
    ] {
        cmd.args(["-p", field]);
    }
    cmd.args(["--", id]);
    let output = timeout(SESSION_LOOKUP_TIMEOUT_MS, cmd.output())
        .await
        .context("loginctl show-session timed out")?
        .context("could not run loginctl show-session")?;
    let status = output.status;
    if !status.success() && logind_session_missing(id).await? {
        return Ok(false);
    }
    ensure!(
        status.success(),
        "loginctl show-session failed ({status}): {}",
        String::from_utf8_lossy(&output.stderr).trim_end()
    );
    let properties = std::str::from_utf8(&output.stdout)?;
    let display = std::env::var("DISPLAY").ok();
    let check = root_desktop_display(properties, id, display.as_deref());
    verify_display(check, local_x11_session).await
}

// loginctl uses the same exit status for a vanished session and for a broken system bus.
async fn logind_session_missing(id: &str) -> ResultType<bool> {
    let id = id.to_owned();
    let lookup = tokio::task::spawn_blocking(move || {
        let bus = Connection::new_system()?;
        let manager = bus.with_proxy(LOGIN1, LOGIN1_PATH, DBUS_TIMEOUT);
        manager.method_call("org.freedesktop.login1.Manager", "GetSession", (id,))
    });
    let reply: Result<(Path<'static>,), dbus::Error> = timeout(SESSION_LOOKUP_TIMEOUT_MS, lookup)
        .await
        .context("logind GetSession timed out")??;
    match reply {
        Ok(_) => Ok(false),
        Err(err) => missing_session_error(err),
    }
}

fn missing_session_error(err: dbus::Error) -> ResultType<bool> {
    match err.name() {
        Some("org.freedesktop.login1.NoSuchSession" | "org.freedesktop.login1.NoSessionForPID") => {
            Ok(true)
        }
        _ => Err(err.into()),
    }
}

enum DisplayCheck<'a> {
    Matched,
    SocketSession { number: u32, session: &'a str },
}

fn root_desktop_display<'a>(
    properties: &'a str,
    id: &str,
    display: Option<&str>,
) -> Option<DisplayCheck<'a>> {
    let value = |key: &str| {
        let mut fields = properties.lines().filter_map(|line| line.strip_prefix(key));
        let first = fields.next()?;
        fields.next().is_none().then_some(first)
    };
    if (!id.is_empty() && value("Id=")? != id)
        || value("User=")? != "0"
        || value("Active=")? != "yes"
        || value("Remote=")? != "no"
        || value("Seat=")?.is_empty()
        || !matches!(
            value("Class=")?,
            "user" | "user-early" | "user-light" | "user-early-light"
        )
    {
        return None;
    }
    match value("Type=")? {
        "wayland" => Some(DisplayCheck::Matched),
        "x11" => {
            let server = x11_server(display?)?;
            match value("Display=")? {
                // GDM on Xorg can leave Display empty on an active graphical session.
                "" if server.0.is_empty() && server.1.bytes().all(|b| b.is_ascii_digit()) => {
                    Some(DisplayCheck::SocketSession {
                        number: server.1.parse().ok()?,
                        session: value("Id=").filter(|id| !id.is_empty())?,
                    })
                }
                expected if x11_server(expected) == Some(server) => Some(DisplayCheck::Matched),
                _ => None,
            }
        }
        _ => None,
    }
}

async fn verify_display<F>(
    check: Option<DisplayCheck<'_>>,
    socket_session: impl FnOnce(u32) -> F,
) -> ResultType<bool>
where
    F: std::future::Future<Output = ResultType<String>>,
{
    match check {
        Some(DisplayCheck::Matched) => Ok(true),
        Some(DisplayCheck::SocketSession { number, session }) => {
            Ok(socket_session(number).await? == session)
        }
        None => Ok(false),
    }
}

async fn local_x11_session(number: u32) -> ResultType<String> {
    timeout(SESSION_LOOKUP_TIMEOUT_MS, async {
        let (pid, _socket) = local_x11_peer(number).await?;
        tokio::task::spawn_blocking(move || x11_peer_logind_session(pid)).await?
    })
    .await
    .context("X11 session lookup timed out")?
}

async fn local_x11_peer(number: u32) -> ResultType<(u32, tokio::net::UnixStream)> {
    use std::io::ErrorKind::{ConnectionRefused, NotFound};
    let path = format!("/tmp/.X11-unix/X{number}");
    let mut peer = None;
    // X11 transports can use either name. If both exist, they must identify the same server.
    for name in [format!("\0{path}"), path] {
        let socket = match tokio::net::UnixStream::connect(name).await {
            Ok(socket) => socket,
            Err(err) if matches!(err.kind(), NotFound | ConnectionRefused) => continue,
            Err(err) => return Err(err.into()),
        };
        let cred = socket.peer_cred()?;
        ensure!(cred.uid() == 0, "local X11 peer does not run as root");
        let pid = cred
            .pid()
            .filter(|&p| p > 0)
            .context("local X11 socket has no peer PID")? as u32;
        if let Some((previous, _)) = &peer {
            ensure!(*previous == pid, "local X11 sockets have different peers");
        } else {
            peer = Some((pid, socket));
        }
    }
    peer.context("no local X11 socket for the root desktop")
}

fn x11_peer_logind_session(pid: u32) -> ResultType<String> {
    let bus = Connection::new_system()?;
    let manager = bus.with_proxy(LOGIN1, LOGIN1_PATH, DBUS_TIMEOUT);
    let (path,): (Path<'static>,) =
        manager.method_call("org.freedesktop.login1.Manager", "GetSessionByPID", (pid,))?;
    let session = bus.with_proxy(LOGIN1, path, DBUS_TIMEOUT);
    const SESSION: &str = "org.freedesktop.login1.Session";
    let id = session.get(SESSION, "Id")?;
    ensure!(
        session.get::<bool>(SESSION, "Active")?,
        "local X11 peer session is inactive"
    );
    Ok(id)
}

fn x11_server(display: &str) -> Option<(&str, &str)> {
    let (host, number) = display.rsplit_once(':')?;
    let number = number.split('.').next()?;
    let local = matches!(host, "" | "unix" | "unix/")
        || whoami::fallible::hostname().ok().as_deref() == Some(host);
    (!number.is_empty()).then_some((if local { "" } else { host }, number))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn greeter_fallback_denies_only_root_terminals() {
        let fallback = logind_selector(Some(LOGIND_SESSION_ARG));
        assert_eq!(fallback, None);
        assert!(!session_allows_terminal(0, fallback).await.unwrap());
        assert!(session_allows_terminal(117, fallback).await.unwrap());
        assert_eq!(logind_selector(None), Some(""));
        assert_eq!(logind_selector(Some("--logind-session=7")), Some("7"));
    }

    #[test]
    fn logind_distinguishes_vanished_sessions_from_lookup_faults() {
        let missing = |name| missing_session_error(dbus::Error::new_custom(name, "session lookup"));
        assert!(missing("org.freedesktop.login1.NoSuchSession").unwrap());
        assert!(missing("org.freedesktop.login1.NoSessionForPID").unwrap());
        assert!(missing("org.freedesktop.DBus.Error.AccessDenied").is_err());
    }

    #[tokio::test]
    async fn gdm_x11_with_empty_display_can_authorize_its_own_root_desktop() {
        let session =
            "Id=8\nUser=0\nClass=user\nSeat=seat0\nActive=yes\nRemote=no\nType=x11\nDisplay=";
        for (display, peer_session, allowed) in [
            (":1", "8", true),
            ("unix/:1", "8", true),
            ("unix/:1", "9", false),
        ] {
            let check = root_desktop_display(session, "8", Some(display));
            let result = verify_display(check, |number| {
                assert_eq!(number, 1);
                std::future::ready(Ok(peer_session.to_owned()))
            })
            .await
            .unwrap();
            assert_eq!(result, allowed);
        }
        assert!(root_desktop_display(session, "8", Some("remote:1")).is_none());
        for invalid in [
            session.replace("Class=user", "Class=greeter"),
            session.replace("\nDisplay=", ""),
            format!("{session}\nDisplay="),
        ] {
            assert!(root_desktop_display(&invalid, "8", Some(":1")).is_none());
        }
    }

    #[test]
    fn root_terminal_requires_its_own_local_desktop() {
        let is_active_root_desktop =
            |props: &str, id: &str, display: Option<&str>| match root_desktop_display(
                props, id, display,
            ) {
                Some(DisplayCheck::Matched) => true,
                None => false,
                Some(DisplayCheck::SocketSession { .. }) => panic!("unexpected X11 socket check"),
            };
        let session = "Id=7\nUser=0\nClass=user\nSeat=seat1\nActive=yes\nRemote=no";
        let hostname = whoami::fallible::hostname().unwrap();
        let x11 = format!("{session}\nType=x11\nDisplay={hostname}:0");
        assert!(is_active_root_desktop(&x11, "7", Some(":0.0")));
        assert!(is_active_root_desktop(&x11, "7", Some("unix/:0.0")));
        assert!(!is_active_root_desktop(&x11, "7", Some("tcp/:0")));
        assert!(!is_active_root_desktop(&x11, "8", Some(":0")));
        assert!(!is_active_root_desktop(&x11, "", Some(":1")));
        assert!(!is_active_root_desktop(
            &format!("{session}\nType=x11"),
            "7",
            None
        ));
        let other_host = format!("other.{hostname}:0");
        assert!(!is_active_root_desktop(&x11, "7", Some(&other_host)));

        let wayland = format!("{session}\nType=wayland");
        assert!(is_active_root_desktop(&wayland, "", None));
        let greeter = wayland.replace("Class=user", "Class=greeter");
        assert!(!is_active_root_desktop(&greeter, "7", None));
        for required in session.lines() {
            let missing = wayland.replace(required, "");
            assert!(!is_active_root_desktop(&missing, "7", None), "{required}");
        }
    }
}
