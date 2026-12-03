use hbb_common::{
    anyhow::{anyhow, ensure},
    ResultType,
};
use std::process::Command;

pub(crate) const COMMAND: &str = "--approve-credential-grant";

pub(crate) fn request(target: u32, digest: &[u8; 32]) -> ResultType<()> {
    run(&[COMMAND, &target.to_string(), &hex::encode(digest)])
}

pub(crate) fn confirm() -> ResultType<()> {
    // Recheck OS approval without registering a previously issued token again.
    run(&["--version"])
}

fn run(args: &[&str]) -> ResultType<()> {
    let exe = std::env::current_exe()?;
    let exe = exe
        .to_str()
        .ok_or_else(|| anyhow!("Invalid executable path"))?;
    #[cfg(target_os = "linux")]
    let status = Command::new(exe)
        .args(["-gtk-sudo", "credential", exe])
        .args(args)
        .status()?;
    #[cfg(target_os = "macos")]
    const SCRIPT: &str = r#"on run argv
        set cmd to quoted form of (item 1 of argv)
        repeat with arg in rest of argv
            set cmd to cmd & " " & quoted form of (contents of arg)
        end repeat
        do shell script cmd with administrator privileges
    end run"#;
    #[cfg(target_os = "macos")]
    let status = Command::new("/usr/bin/osascript")
        .args(["-e", SCRIPT, exe])
        .args(args)
        .status()?;
    ensure!(status.success(), "Authentication Required");
    Ok(())
}
