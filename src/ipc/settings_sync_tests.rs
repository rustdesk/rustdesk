use super::{enter_pin_test_profile, startup_pin, Config2};
use crate::trusted_devices::{
    self,
    config::{snapshot, sync_config},
    host,
    tests::{enroll_device_in_current_profile, proof},
};
use hbb_common::{config::Config, tokio, ResultType};
use serde_json::{json, Value};
use std::fs;

#[test]
fn full_settings_sync_reports_pin_write_failure_and_can_retry() {
    const INCOMING_PASSWORD: &str = "incoming-test-password";
    const TEST: &str =
        "ipc::credentials::sync_tests::full_settings_sync_reports_pin_write_failure_and_can_retry";
    if !enter_pin_test_profile(TEST) {
        return;
    }
    Config::try_set_unlock_pin("previous-test-pin").unwrap();
    assert!(Config::set_permanent_password(INCOMING_PASSWORD));
    let settings = Config::get();
    let incoming_password_hash = snapshot().unwrap().h1.unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .build()
        .unwrap();
    let token = runtime.block_on(enroll_device_in_current_profile());
    assert_ne!(snapshot().unwrap().h1, Some(incoming_password_hash));
    let trusts_previous_device = || {
        let (_, trusted, _) = runtime
            .block_on(host::begin(proof(INCOMING_PASSWORD, &token)))
            .unwrap()
            .unwrap();
        trusted
    };
    let incoming: Config2 = serde_json::from_value(json!({
        "unlock_pin": "updated-test-pin", "options": Config::get_options()
    }))
    .unwrap();
    assert!(sync_with_blocked_replacement(settings.clone(), incoming.clone()).is_err());
    assert_eq!(Config::get_unlock_pin(), "previous-test-pin");
    assert_eq!(startup_pin().unwrap(), "previous-test-pin");
    // The separate password file has already changed. Devices from its old scope cannot be used.
    assert_eq!(snapshot().unwrap().h1, Some(incoming_password_hash));
    assert!(!trusts_previous_device());
    let path = Config2::file();
    let previous_profile = fs::read(&path).unwrap();
    sync_config(settings.clone(), incoming.clone()).unwrap();
    assert_eq!(Config::get_unlock_pin(), "updated-test-pin");
    assert_eq!(startup_pin().unwrap(), "updated-test-pin");
    assert_eq!(snapshot().unwrap().h1, Some(incoming_password_hash));
    assert!(!trusts_previous_device());
    let devices: Value = serde_json::from_str(&trusted_devices::devices().unwrap()).unwrap();
    assert_eq!(devices["devices"], json!([]));
    // An identical retry must also repair an older disk copy when the cache already matches.
    fs::write(&path, previous_profile).unwrap();
    assert_eq!(startup_pin().unwrap(), "previous-test-pin");
    sync_config(settings, incoming).unwrap();
    assert_eq!(startup_pin().unwrap(), "updated-test-pin");
}

fn sync_with_blocked_replacement(settings: Config, incoming: Config2) -> ResultType<()> {
    let path = Config2::file();
    #[cfg(windows)]
    let reader = {
        use std::os::windows::fs::OpenOptionsExt;
        const FILE_SHARE_READ: u32 = 1;
        fs::OpenOptions::new()
            .read(true)
            .share_mode(FILE_SHARE_READ)
            .open(&path)
            .unwrap()
    };
    #[cfg(not(windows))]
    {
        fs::rename(&path, path.with_extension("saved")).unwrap();
        fs::create_dir(&path).unwrap();
    }
    let result = sync_config(settings, incoming);
    #[cfg(windows)]
    drop(reader);
    #[cfg(not(windows))]
    {
        fs::remove_dir(&path).unwrap();
        fs::rename(path.with_extension("saved"), &path).unwrap();
    }
    result
}
