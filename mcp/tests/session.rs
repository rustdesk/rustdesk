mod common;

use std::time::Duration;

use base::message_proto::{
    message, misc, permission_info::Permission, CaptureDisplays, DisplayInfo, KeyEvent, Message,
    Misc, PeerInfo, PermissionInfo, TestDelay,
};
use hbb_common::{
    base64::{engine::general_purpose::STANDARD, Engine},
    Stream,
};
use rustdesk_mcp::{
    crypto::hash_password,
    rendezvous::PROTOCOL_VERSION,
    session::{Session, SessionConfig, SessionState},
};

fn config(password: &str) -> SessionConfig {
    SessionConfig {
        peer_id: common::peer_id().to_owned(),
        password: password.to_owned(),
        rendezvous_server: "127.0.0.1:0".to_owned(),
        rendezvous_key: STANDARD.encode(common::rs_keypair().0),
        force_relay: false,
    }
}

async fn attach(stub: &common::SessionStub, password: &str) -> hbb_common::ResultType<Session> {
    let stream = tokio::net::TcpStream::connect(stub.addr).await.unwrap();
    Session::attach(
        Stream::from(stream, stub.addr),
        config(password),
        stub.signed_id_pk.clone(),
    )
    .await
}

async fn wait_until(session: &Session, pred: impl Fn(&SessionState) -> bool) -> SessionState {
    for _ in 0..300 {
        let state = session.state();
        if pred(&state) {
            return state;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!(
        "session state did not reach the expected value: {:?}",
        session.state()
    );
}

fn test_delay(time: i64) -> Message {
    let mut msg = Message::new();
    msg.set_test_delay(TestDelay {
        time,
        from_client: false,
        ..Default::default()
    });
    msg
}

fn close_reason(reason: &str) -> Message {
    let mut msg = Message::new();
    msg.set_misc(Misc {
        union: Some(misc::Union::CloseReason(reason.to_owned())),
        ..Default::default()
    });
    msg
}

fn permission(permission: Permission, enabled: bool) -> Message {
    let mut msg = Message::new();
    msg.set_misc(Misc {
        union: Some(misc::Union::PermissionInfo(PermissionInfo {
            permission: permission.into(),
            enabled,
            ..Default::default()
        })),
        ..Default::default()
    });
    msg
}

#[tokio::test]
async fn login_with_password_succeeds_and_reports_state() {
    let stub = common::spawn_session_stub(Default::default()).await;
    let session = attach(&stub, "pw").await.unwrap();

    let state = session.state();
    assert!(state.connected);
    assert_eq!(state.peer_info.as_ref().unwrap().platform, "Windows");
    let display = session.display(None).unwrap();
    assert_eq!((display.width, display.height), (1920, 1080));
    assert_eq!(display.name, "\\\\.\\DISPLAY1");

    let login = common::wait_for(&stub.received, |msg| {
        matches!(&msg.union, Some(message::Union::LoginRequest(_)))
    })
    .await
    .expect("the stub should have read the login request");
    let Some(message::Union::LoginRequest(lr)) = login.union else {
        panic!("expected LoginRequest, got {login:?}");
    };
    assert_eq!(lr.username, common::peer_id());
    assert_eq!(
        lr.password.as_ref(),
        hash_password("pw", "salt", "challenge").as_slice()
    );
    assert_eq!(lr.version, PROTOCOL_VERSION);
    assert_eq!(lr.my_name, "rustdesk-mcp");
}

#[tokio::test]
async fn wrong_password_reports_error_and_leaves_no_session() {
    let stub = common::spawn_session_stub(common::StubPeerConfig {
        login_error: Some("Wrong Password".to_owned()),
        ..Default::default()
    })
    .await;

    let err = attach(&stub, "wrong")
        .await
        .err()
        .expect("attach should fail on a wrong password");
    assert_eq!(err.to_string(), "wrong password (Wrong Password)");
}

#[tokio::test]
async fn two_fa_required_is_reported_not_hung() {
    let stub = common::spawn_session_stub(common::StubPeerConfig {
        login_error: Some("2FA Required".to_owned()),
        ..Default::default()
    })
    .await;

    let err = attach(&stub, "pw")
        .await
        .err()
        .expect("attach should fail when the peer requires 2FA");
    assert_eq!(err.to_string(), "peer requires 2FA, not supported in P1");
}

#[tokio::test]
async fn no_password_access_is_reported_not_hung() {
    let stub = common::spawn_session_stub(common::StubPeerConfig {
        login_error: Some("No Password Access".to_owned()),
        ..Default::default()
    })
    .await;

    let err = attach(&stub, "pw")
        .await
        .err()
        .expect("attach should fail when the peer requires manual approval");
    assert_eq!(
        err.to_string(),
        "peer requires manual approval (No Password Access); approve on the remote side, then reconnect"
    );
}

#[tokio::test]
async fn frames_before_login_response_are_handled() {
    let stub = common::spawn_session_stub(common::StubPeerConfig {
        before_login_response: vec![test_delay(7), permission(Permission::Keyboard, false)],
        ..Default::default()
    })
    .await;
    let session = attach(&stub, "pw").await.unwrap();

    assert_eq!(
        session
            .state()
            .permissions
            .get(&(Permission::Keyboard as i32)),
        Some(&false)
    );

    let echoed = common::wait_for(&stub.received, |msg| {
        matches!(&msg.union, Some(message::Union::TestDelay(t)) if t.time == 7 && !t.from_client)
    })
    .await;
    assert!(
        echoed.is_some(),
        "TestDelay sent before LoginResponse was not echoed"
    );

    let err = session
        .send_key(KeyEvent::default())
        .await
        .expect_err("input must be rejected while keyboard permission is off");
    assert!(err.to_string().contains("keyboard"), "{err}");
}

#[tokio::test]
async fn test_delay_is_echoed_verbatim() {
    let stub = common::spawn_session_stub(common::StubPeerConfig {
        after_login: vec![test_delay(42)],
        ..Default::default()
    })
    .await;
    let _session = attach(&stub, "pw").await.unwrap();

    let echoed = common::wait_for(&stub.received, |msg| {
        matches!(&msg.union, Some(message::Union::TestDelay(t)) if t.time == 42 && !t.from_client)
    })
    .await;
    assert!(echoed.is_some(), "TestDelay was not echoed back");
}

#[tokio::test]
async fn close_reason_marks_disconnected() {
    let stub = common::spawn_session_stub(common::StubPeerConfig {
        after_login: vec![close_reason("by peer")],
        ..Default::default()
    })
    .await;
    let session = attach(&stub, "pw").await.unwrap();

    let state = wait_until(&session, |state| !state.connected).await;
    assert!(
        state
            .last_error
            .as_deref()
            .is_some_and(|err| err.contains("by peer")),
        "{:?}",
        state.last_error
    );

    let err = session
        .send_key(KeyEvent::default())
        .await
        .expect_err("input must be rejected after the peer closed the session");
    assert!(err.to_string().contains("not connected"), "{err}");
}

fn two_displays() -> PeerInfo {
    let display = |name: &str, x: i32| DisplayInfo {
        x,
        width: 1920,
        height: 1080,
        name: name.to_owned(),
        online: true,
        ..Default::default()
    };
    PeerInfo {
        platform: "Windows".to_owned(),
        displays: vec![
            display("\\\\.\\DISPLAY1", 0),
            display("\\\\.\\DISPLAY2", 1920),
        ],
        current_display: 0,
        ..Default::default()
    }
}

#[tokio::test]
async fn screenshot_returns_png_for_current_display() {
    let png = vec![0x89, b'P', b'N', b'G', 1, 2, 3];
    let stub = common::spawn_session_stub(common::StubPeerConfig {
        screenshot: common::StubScreenshot::Reply {
            msg: String::new(),
            data: png.clone(),
        },
        ..Default::default()
    })
    .await;
    let session = attach(&stub, "pw").await.unwrap();

    let data = session
        .screenshot(None, 5000)
        .await
        .expect("the peer answered the screenshot request");
    assert_eq!(data.as_ref(), png.as_slice());

    let request = common::wait_for(&stub.received, |msg| {
        matches!(&msg.union, Some(message::Union::ScreenshotRequest(_)))
    })
    .await
    .expect("the stub should have read the screenshot request");
    let Some(message::Union::ScreenshotRequest(request)) = request.union else {
        panic!("expected ScreenshotRequest, got {request:?}");
    };
    assert_eq!(request.display, 0);
    assert!(!request.sid.is_empty());
}

#[tokio::test]
async fn screenshot_of_other_display_requests_capture() {
    let png = vec![1u8, 2, 3];
    let stub = common::spawn_session_stub(common::StubPeerConfig {
        peer_info: Some(two_displays()),
        screenshot: common::StubScreenshot::Reply {
            msg: String::new(),
            data: png,
        },
        ..Default::default()
    })
    .await;
    let session = attach(&stub, "pw").await.unwrap();

    session
        .screenshot(Some(1), 5000)
        .await
        .expect("the peer answered the screenshot request");

    common::wait_for(&stub.received, |msg| {
        matches!(
            &msg.union,
            Some(message::Union::Misc(misc))
                if matches!(&misc.union, Some(misc::Union::CaptureDisplays(CaptureDisplays { add, .. })) if add == &[1])
        )
    })
    .await
    .expect("capturing display 1 must be requested first");

    common::wait_for(&stub.received, |msg| {
        matches!(&msg.union, Some(message::Union::ScreenshotRequest(request)) if request.display == 1)
    })
    .await
    .expect("the screenshot request must target display 1");
}

#[tokio::test]
async fn screenshot_failure_is_reported() {
    let stub = common::spawn_session_stub(common::StubPeerConfig {
        screenshot: common::StubScreenshot::Reply {
            msg: "not supported".to_owned(),
            data: Vec::new(),
        },
        ..Default::default()
    })
    .await;
    let session = attach(&stub, "pw").await.unwrap();

    let err = session
        .screenshot(None, 5000)
        .await
        .expect_err("a failed capture must be reported");
    assert!(err.to_string().contains("not supported"), "{err}");
}

#[tokio::test]
async fn screenshot_times_out_without_response() {
    let stub = common::spawn_session_stub(Default::default()).await;
    let session = attach(&stub, "pw").await.unwrap();

    let err = session
        .screenshot(None, 300)
        .await
        .expect_err("a missing response must time out");
    assert!(err.to_string().contains("timeout"), "{err}");
}

#[tokio::test]
async fn keyboard_permission_off_rejects_input() {
    let stub = common::spawn_session_stub(common::StubPeerConfig {
        after_login: vec![permission(Permission::Keyboard, false)],
        ..Default::default()
    })
    .await;
    let session = attach(&stub, "pw").await.unwrap();

    wait_until(&session, |state| {
        state.permissions.get(&(Permission::Keyboard as i32)) == Some(&false)
    })
    .await;

    let err = session
        .send_key(KeyEvent::default())
        .await
        .expect_err("input must be rejected while keyboard permission is off");
    assert!(err.to_string().contains("keyboard"), "{err}");
}
