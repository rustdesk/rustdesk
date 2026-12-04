use super::{CMD_LOGINCTL, LOGIND_SESSION_ARG};
use hbb_common::{anyhow::ensure, timeout, tokio, users, whoami, ResultType};

const LOGINCTL_TIMEOUT_MS: u64 = 2_000;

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
    let output = timeout(LOGINCTL_TIMEOUT_MS, cmd.output()).await??;
    let status = output.status;
    ensure!(
        status.success(),
        "loginctl show-session failed ({status}): {}",
        String::from_utf8_lossy(&output.stderr).trim_end()
    );
    let properties = std::str::from_utf8(&output.stdout)?;
    let display = std::env::var("DISPLAY").ok();
    Ok(is_active_root_desktop(properties, id, display.as_deref()))
}

fn is_active_root_desktop(properties: &str, id: &str, display: Option<&str>) -> bool {
    let value = |key: &str| {
        let mut fields = properties.lines().filter_map(|line| line.strip_prefix(key));
        let first = fields.next()?;
        fields.next().is_none().then_some(first)
    };
    let graphical = match value("Type=") {
        Some("wayland") => true,
        Some("x11") => display
            .and_then(x11_server)
            .is_some_and(|server| value("Display=").and_then(x11_server) == Some(server)),
        _ => false,
    };
    graphical
        && (id.is_empty() || value("Id=") == Some(id))
        && value("User=") == Some("0")
        && value("Active=") == Some("yes")
        && value("Remote=") == Some("no")
        && value("Seat=").is_some_and(|seat| !seat.is_empty())
        && matches!(
            value("Class="),
            Some("user" | "user-early" | "user-light" | "user-early-light")
        )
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
    async fn greeter_fallback_denies_only_root_terminals() {
        let fallback = logind_selector(Some(LOGIND_SESSION_ARG));
        assert_eq!(fallback, None);
        assert!(!session_allows_terminal(0, fallback).await.unwrap());
        assert!(session_allows_terminal(117, fallback).await.unwrap());
        assert_eq!(logind_selector(None), Some(""));
        assert_eq!(logind_selector(Some("--logind-session=7")), Some("7"));
    }

    #[test]
    fn root_terminal_requires_its_own_local_desktop() {
        let session = "Id=7\nUser=0\nClass=user\nSeat=seat1\nActive=yes\nRemote=no";
        let hostname = whoami::fallible::hostname().unwrap();
        let x11 = format!("{session}\nType=x11\nDisplay={hostname}:0");
        assert!(is_active_root_desktop(&x11, "7", Some(":0.0")));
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
