#[cfg(target_os = "linux")]
use hbb_common::anyhow::anyhow;
use hbb_common::{anyhow::ensure, ResultType};
#[cfg(target_os = "linux")]
use std::process::Command;

pub(crate) const COMMAND: &str = "--approve-credential-grant";

#[cfg(target_os = "linux")]
pub(crate) fn request(target: u32, digest: &[u8; 32]) -> ResultType<()> {
    run(&[COMMAND, &target.to_string(), &hex::encode(digest)])
}

#[cfg(target_os = "linux")]
pub(crate) fn confirm() -> ResultType<bool> {
    // Recheck OS approval without registering a previously issued token again.
    run(&["--version"])?;
    Ok(true)
}

#[cfg(target_os = "linux")]
fn run(args: &[&str]) -> ResultType<()> {
    let exe = std::env::current_exe()?;
    let exe = exe
        .to_str()
        .ok_or_else(|| anyhow!("Invalid executable path"))?;
    let status = Command::new(exe)
        .args(["-gtk-sudo", "credential", exe])
        .args(args)
        .status()?;
    ensure!(status.success(), "Authentication Required");
    Ok(())
}

#[cfg(target_os = "macos")]
pub(crate) fn confirm() -> ResultType<bool> {
    extern "C" {
        fn MacAuthorizeCredentialWrite(approved: *mut bool) -> i32;
    }
    let mut approved = false;
    let status = unsafe { MacAuthorizeCredentialWrite(&mut approved) };
    ensure!(status == 0, "macOS authorization failed ({status})");
    Ok(approved)
}
