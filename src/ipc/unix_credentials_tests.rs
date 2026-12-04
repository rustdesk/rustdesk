use super::super::ipc_auth;
use super::{uid, Connection, Data, Session, AUTH_REQUIRED, IPC_TIMEOUT};
use hbb_common::tokio;
use parity_tokio_ipc::Endpoint;

async fn private_peers(case: &str) -> (Connection, Connection) {
    use tokio::fs;

    let dir = std::env::temp_dir().join(format!("rd-{case}-{}", std::process::id()));
    fs::DirBuilder::new()
        .mode(0o700)
        .create(&dir)
        .await
        .unwrap();
    let path = dir.join("ipc");
    let mut endpoint = Endpoint::new(path.to_string_lossy().into_owned());
    let mut incoming = endpoint.incoming().unwrap();
    let (client, server) = tokio::join!(Endpoint::connect(&path), incoming.next());
    drop(incoming);
    fs::remove_file(path).await.unwrap();
    fs::remove_dir(dir).await.unwrap();
    (
        Connection::new(client.unwrap()),
        Connection::new(server.unwrap().unwrap()),
    )
}

#[tokio::test]
async fn unapproved_socket_rejects_full_configuration_writes() {
    let (mut client, mut server) = private_peers("read").await;
    assert_eq!(server.peer_uid(), Some(uid()));
    assert_eq!(
        ipc_auth::verify_service_uid(client.peer_uid()).is_ok(),
        uid() == 0
    );
    let mut session = Session {
        peer: Some(1000),
        token: None,
    };
    client
        .send(&Data::SyncConfig(Some(Box::default())))
        .await
        .unwrap();
    let request = server.next_timeout(IPC_TIMEOUT).await.unwrap().unwrap();
    assert!(session.handle(&request, &mut server).await);
    assert!(
        matches!(client.next_timeout(IPC_TIMEOUT).await.unwrap(), Some(Data::SecurityConfigError(e)) if e == AUTH_REQUIRED)
    );
}

#[tokio::test]
async fn locked_password_writer_requires_settings_unlock() {
    let (mut client, _server) = private_peers("locked-writer").await;
    let error = super::use_cached(&mut client).await.unwrap_err();
    assert_eq!(error.to_string(), AUTH_REQUIRED);
}

#[tokio::test]
async fn delayed_pin_read_preserves_the_same_process_writers_pin() {
    use super::super::credentials::enter_pin_test_profile;
    use hbb_common::config::Config;

    const TEST: &str =
        "ipc::unix_credentials::grant_tests::delayed_pin_read_preserves_the_same_process_writers_pin";
    if !tokio::task::spawn_blocking(|| enter_pin_test_profile(TEST))
        .await
        .unwrap()
    {
        return;
    }
    let (client, mut writer) = private_peers("pin-read").await;
    let read = tokio::spawn(super::read_unlock_pin(client, IPC_TIMEOUT));
    let request = writer.next_timeout(IPC_TIMEOUT).await.unwrap();
    assert!(matches!(request, Some(Data::Config((ref name, None))) if name == "unlock-pin"));
    let previous = Config::get_unlock_pin();
    tokio::task::spawn_blocking(|| Config::try_set_unlock_pin("rotated-test-pin"))
        .await
        .unwrap()
        .unwrap();
    writer
        .send(&Data::Config(("unlock-pin".into(), Some(previous.clone()))))
        .await
        .unwrap();
    assert_eq!(read.await.unwrap().unwrap(), Some(previous));
    assert_eq!(Config::get_unlock_pin(), "rotated-test-pin");
}

#[cfg(target_os = "macos")]
#[tokio::test]
async fn native_admin_approval_is_scoped_to_the_writers_user() {
    use super::super::{
        credential_grants::{authenticate, perform, Request},
        credentials::digest,
    };

    let other_uid = uid().wrapping_add(1);
    let token = [17; 32];
    let reply = perform(other_uid, &Request::Approve(digest(&token))).await;
    assert!(matches!(reply, Data::CredentialGrantResult(Err(error)) if error == AUTH_REQUIRED));
    assert!(!authenticate(other_uid, &token));
}

#[tokio::test]
async fn reopening_security_can_unlock_twenty_times() {
    use super::super::{credential_grants::unlock, credentials::enter_pin_test_profile};

    const TEST_PIN: &str = "settings-test-pin";
    const REOPENS: usize = 20;
    const TEST: &str =
        "ipc::unix_credentials::grant_tests::reopening_security_can_unlock_twenty_times";
    if !tokio::task::spawn_blocking(|| enter_pin_test_profile(TEST))
        .await
        .unwrap()
    {
        return;
    }
    tokio::task::spawn_blocking(|| hbb_common::config::Config::try_set_unlock_pin(TEST_PIN))
        .await
        .unwrap()
        .unwrap();
    let (mut client, mut server) = private_peers("reopen").await;
    let host = tokio::spawn(async move {
        let mut session = Session::new(&server);
        while let Ok(Some(request)) = server.next().await {
            assert!(session.handle(&request, &mut server).await);
        }
    });
    #[cfg(target_os = "macos")]
    if uid() != 0 {
        let err = unlock(&mut client, None).await.unwrap_err();
        assert_eq!(err.to_string(), AUTH_REQUIRED);
    }
    for _ in 0..REOPENS {
        assert!(unlock(&mut client, Some(TEST_PIN.into())).await.unwrap());
    }
    assert!(!unlock(&mut client, Some("wrong".into())).await.unwrap());
    drop(client);
    host.await.unwrap();
}

#[tokio::test]
async fn accepted_peer_password_write_requires_approval_or_root() {
    let (mut client, mut server) = private_peers("write").await;
    assert_eq!(server.peer_pid(), Some(std::process::id()));
    assert_eq!(server.peer_uid(), Some(uid()));
    assert!(ipc_auth::authorize_unix_main_ipc_connection(&server));
    let mut session = Session::new(&server);
    let value = std::process::id().to_string();
    client
        .send(&Data::Config(("permanent-password".into(), Some(value))))
        .await
        .unwrap();
    let request = server.next_timeout(IPC_TIMEOUT).await.unwrap().unwrap();
    let handled = session.handle(&request, &mut server).await;
    if uid() == 0 {
        assert!(!handled);
        return;
    }
    assert!(
        handled,
        "an unapproved write must not reach the configuration handler"
    );
    assert!(
        matches!(client.next_timeout(IPC_TIMEOUT).await.unwrap(), Some(Data::SecurityConfigError(e)) if e == AUTH_REQUIRED)
    );
}
