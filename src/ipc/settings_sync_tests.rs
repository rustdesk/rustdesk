use super::{enter_pin_test_profile, startup_pin, Config2};

#[test]
fn full_settings_sync_reports_pin_write_failure_and_can_retry() {
    use crate::trusted_devices::config::sync_config;
    use hbb_common::config::Config;
    use std::fs;

    const TEST: &str =
        "ipc::credentials::sync_tests::full_settings_sync_reports_pin_write_failure_and_can_retry";
    if !enter_pin_test_profile(TEST) {
        return;
    }
    Config::try_set_unlock_pin("previous-test-pin").unwrap();
    let settings = Config::get();
    let incoming: Config2 =
        serde_json::from_value(serde_json::json!({"unlock_pin": "updated-test-pin"})).unwrap();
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
    let first = sync_config(settings.clone(), incoming.clone());
    #[cfg(windows)]
    drop(reader);
    #[cfg(not(windows))]
    {
        fs::remove_dir(&path).unwrap();
        fs::rename(path.with_extension("saved"), &path).unwrap();
    }
    assert!(
        first.is_err(),
        "the receiver must report a failed PIN write"
    );
    assert_eq!(Config::get_unlock_pin(), "previous-test-pin");
    assert_eq!(startup_pin().unwrap(), "previous-test-pin");
    // Another process can leave the disk behind an already refreshed cache.
    let previous_profile = fs::read(&path).unwrap();
    Config::try_set_unlock_pin("updated-test-pin").unwrap();
    fs::write(&path, previous_profile).unwrap();
    sync_config(settings, incoming).unwrap();
    assert_eq!(Config::get_unlock_pin(), "updated-test-pin");
    assert_eq!(startup_pin().unwrap(), "updated-test-pin");
}
