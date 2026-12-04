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

#[cfg(windows)]
#[tokio::test]
async fn windows_password_ack_survives_a_failed_local_sync() {
    use crate::ipc::{ipc_windows, set_permanent_password_with_ack_async, Connection, Data};
    use parity_tokio_ipc::Endpoint;

    const TEST: &str =
        "ipc::credentials::sync_tests::windows_password_ack_survives_a_failed_local_sync";
    if !tokio::task::spawn_blocking(|| enter_pin_test_profile(TEST))
        .await
        .unwrap()
    {
        return;
    }
    Config::try_set_unlock_pin("original-test-pin").unwrap();
    let _reader = block_settings_replacement(&Config2::file());
    let mut endpoint = Endpoint::new(Config::ipc_path(""));
    endpoint.set_security_attributes(ipc_windows::listener_security_attributes().unwrap());
    let mut incoming = endpoint.incoming().unwrap();
    let host = tokio::spawn(async move {
        let mut peer = Connection::new(incoming.next().await.unwrap().unwrap());
        assert!(
            matches!(peer.next().await.unwrap(), Some(Data::Config((key, Some(_)))) if key == "permanent-password")
        );
        peer.send_config("permanent-password", "Y".into())
            .await
            .unwrap();
        assert!(matches!(
            peer.next().await.unwrap(),
            Some(Data::SyncConfig(None))
        ));
        // The empty PIN in this snapshot forces a write to the locked settings file.
        peer.send(&Data::SyncConfig(Some(Box::default())))
            .await
            .unwrap();
    });
    assert!(
        set_permanent_password_with_ack_async("test-password".into())
            .await
            .unwrap()
    );
    host.await.unwrap();
    assert_eq!(startup_pin().unwrap(), "original-test-pin");
}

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
    let reader = block_settings_replacement(&path);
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

#[cfg(windows)]
fn block_settings_replacement(path: &std::path::Path) -> fs::File {
    use std::os::windows::fs::OpenOptionsExt;
    use windows::Win32::Storage::FileSystem::FILE_SHARE_READ;

    fs::File::options()
        .read(true)
        .share_mode(FILE_SHARE_READ.0)
        .open(path)
        .unwrap()
}
