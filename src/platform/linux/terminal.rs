use hbb_common::{anyhow::ensure, timeout, tokio, ResultType};
use std::{ffi::OsStr, process::Child};

const SESSION_ARG: &str = "--logind-session=";
const LOGINCTL_TIMEOUT_MS: u64 = 2_000;

pub(super) fn start_root_server(id: &str) -> std::io::Result<Child> {
    crate::run_me(vec!["--server", &format!("{SESSION_ARG}{id}")])
}

pub(crate) async fn active_root_desktop() -> ResultType<bool> {
    let arg = std::env::args_os().nth(2);
    let id = arg
        .as_deref()
        .and_then(OsStr::to_str)
        .and_then(|arg| arg.strip_prefix(SESSION_ARG))
        .filter(|_| crate::is_server());
    verify_session(id).await
}

async fn verify_session(id: Option<&str>) -> ResultType<bool> {
    if id == Some("") {
        return Ok(false);
    }
    // A standalone process uses its own logind session. A greeter fallback has an empty ID.
    let mut cmd = tokio::process::Command::new(super::CMD_LOGINCTL.as_str());
    cmd.kill_on_drop(true).args(["show-session", "--all"]);
    for property in [
        "Id", "User", "Class", "Active", "Remote", "Seat", "Type", "Display",
    ] {
        cmd.args(["-p", property]);
    }
    cmd.args(["--", id.unwrap_or("self")]);
    let output = timeout(LOGINCTL_TIMEOUT_MS, cmd.output()).await??;
    ensure!(
        output.status.success(),
        "loginctl show-session failed: {}",
        output.status
    );
    Ok(verified_root_desktop(
        std::str::from_utf8(&output.stdout)?,
        id,
        std::env::var("DISPLAY").ok().as_deref(),
    ))
}

fn verified_root_desktop(properties: &str, id: Option<&str>, display: Option<&str>) -> bool {
    let value = |key: &str| {
        let mut fields = properties.lines().filter_map(|line| line.strip_prefix(key));
        let first = fields.next()?;
        fields.next().is_none().then_some(first)
    };
    let graphical = match value("Type=") {
        Some("wayland") => true,
        Some("x11") => display
            .and_then(x11_server)
            .is_some_and(|x| value("Display=").and_then(x11_server) == Some(x)),
        _ => false,
    };
    graphical
        && id.map_or(true, |id| value("Id=") == Some(id))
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
    (!number.is_empty()).then_some((if host == "unix" { "" } else { host }, number))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn root_terminal_requires_its_own_local_desktop() {
        assert!(!verify_session(Some("")).await.unwrap());
        let root =
            "Id=7\nUser=0\nClass=user\nSeat=seat1\nActive=yes\nRemote=no\nType=x11\nDisplay=:0";
        assert!(verified_root_desktop(root, Some("7"), Some(":0.0")));
        assert!(!verified_root_desktop(root, Some("8"), Some(":0")));
        assert!(!verified_root_desktop(root, None, Some(":1")));
        let wayland = root.replace("Type=x11", "Type=wayland");
        assert!(verified_root_desktop(&wayland, None, None));
        for (from, to) in [
            ("Class=user", "Class=greeter"),
            ("User=0", "User=117"),
            ("Active=yes", "Active=no"),
            ("Remote=no", "Remote=yes"),
            ("Seat=seat1", "Seat="),
        ] {
            assert!(
                !verified_root_desktop(&wayland.replace(from, to), Some("7"), None),
                "{to}"
            );
        }
    }
}
