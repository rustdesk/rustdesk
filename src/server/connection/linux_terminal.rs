use super::TerminalUserToken;
use crate::platform::linux::{CMD_LOGINCTL, LOGIND_SESSION_ARG};
use hbb_common::{anyhow::ensure, timeout, tokio, users, whoami, ResultType};

const LOGINCTL_TIMEOUT_MS: u64 = 2_000;
const DESKTOP_REQUIRED: &str = "Remote terminal access requires an active desktop session";

pub(super) async fn fill_token(token: &mut Option<TerminalUserToken>) -> Option<&'static str> {
    let arg = std::env::args_os().nth(2).unwrap_or_default();
    let selector = logind_selector(arg.to_str().filter(|_| crate::is_server()));
    let result = session_token(users::get_effective_uid(), selector).await;
    *token = result.unwrap_or_else(|err| {
        const LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(60);
        hbb_common::throttled_log!(
            LOG_INTERVAL,
            warn,
            "Could not verify the root terminal session with loginctl: {err}"
        );
        None
    });
    token.is_none().then_some(DESKTOP_REQUIRED)
}

fn logind_selector(arg: Option<&str>) -> Option<&str> {
    match arg.and_then(|arg| arg.strip_prefix(LOGIND_SESSION_ARG)) {
        Some("") => None, // The service explicitly marked a greeter fallback.
        None => Some(""), // Even on logind v237, an empty selector means the caller's own session.
        Some(id) => Some(id),
    }
}

async fn session_token(uid: u32, selector: Option<&str>) -> ResultType<Option<TerminalUserToken>> {
    if uid != 0 {
        return Ok(Some(TerminalUserToken::SelfUser));
    }
    let Some(id) = selector else { return Ok(None) };
    let mut cmd = tokio::process::Command::new(CMD_LOGINCTL.as_str());
    cmd.kill_on_drop(true).args(["show-session", "--all"]);
    for field in [
        "Id", "User", "Class", "Active", "Remote", "Seat", "Type", "Display",
    ] {
        cmd.args(["-p", field]);
    }
    cmd.args(["--", id]);
    let output = timeout(LOGINCTL_TIMEOUT_MS, cmd.output()).await??;
    let status = output.status;
    ensure!(
        status.success(),
        "loginctl show-session failed ({status}): {}",
        String::from_utf8_lossy(&output.stderr).trim_end()
    );
    let properties = std::str::from_utf8(&output.stdout)?;
    let display = std::env::var("DISPLAY").ok();
    Ok(root_token(properties, id, display.as_deref()))
}

fn root_token(properties: &str, id: &str, display: Option<&str>) -> Option<TerminalUserToken> {
    let value = |key: &str| {
        let mut fields = properties.lines().filter_map(|line| line.strip_prefix(key));
        let first = fields.next()?;
        fields.next().is_none().then_some(first)
    };
    let graphical = match value("Type=")? {
        "wayland" => true,
        "x11" => x11_server(display?)? == x11_server(value("Display=")?)?,
        _ => false,
    };
    let allowed = graphical
        && (id.is_empty() || value("Id=")? == id)
        && value("User=")? == "0"
        && value("Active=")? == "yes"
        && value("Remote=")? == "no"
        && !value("Seat=")?.is_empty()
        && matches!(
            value("Class=")?,
            "user" | "user-early" | "user-light" | "user-early-light"
        );
    allowed.then_some(TerminalUserToken::SelfUser)
}

fn x11_server(display: &str) -> Option<(&str, &str)> {
    let (host, number) = display.rsplit_once(':')?;
    let number = number.split('.').next()?;
    let local = host.is_empty()
        || host == "unix"
        || whoami::fallible::hostname().ok().as_deref() == Some(host);
    (!number.is_empty()).then_some((if local { "" } else { host }, number))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn greeter_fallback_cannot_get_a_root_token() {
        let fallback = logind_selector(Some(LOGIND_SESSION_ARG));
        assert_eq!(fallback, None);
        assert!(session_token(0, fallback).await.unwrap().is_none());
        assert!(session_token(117, fallback).await.unwrap().is_some());
        assert_eq!(logind_selector(None), Some(""));
        assert_eq!(logind_selector(Some("--logind-session=7")), Some("7"));
    }

    #[test]
    fn root_terminal_requires_its_own_local_desktop() {
        let session = "Id=7\nUser=0\nClass=user\nSeat=seat1\nActive=yes\nRemote=no";
        let hostname = whoami::fallible::hostname().unwrap();
        let x11 = format!("{session}\nType=x11\nDisplay={hostname}:0");
        assert!(root_token(&x11, "7", Some(":0.0")).is_some());
        assert!(root_token(&x11, "8", Some(":0")).is_none());
        assert!(root_token(&x11, "", Some(":1")).is_none());
        let other_host = format!("other.{hostname}:0");
        assert!(root_token(&x11, "7", Some(&other_host)).is_none());

        let wayland = format!("{session}\nType=wayland");
        assert!(root_token(&wayland, "", None).is_some());
        let greeter = wayland.replace("Class=user", "Class=greeter");
        assert!(root_token(&greeter, "7", None).is_none());
        for required in session.lines() {
            let missing = wayland.replace(required, "");
            assert!(root_token(&missing, "7", None).is_none(), "{required}");
        }
    }
}
