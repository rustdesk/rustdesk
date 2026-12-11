#![allow(dead_code)]

use std::{
    net::SocketAddr,
    sync::{Arc, Mutex},
    time::Duration,
};

use base::message_proto::{
    login_response, message, DisplayInfo, Hash, LoginResponse, Message, PeerInfo,
    ScreenshotResponse, SignedId,
};
use hbb_common::{
    anyhow::{anyhow, bail},
    protobuf::Message as _,
    rendezvous_proto::{
        punch_hole_response, rendezvous_message, IdPk, KeyExchange, PunchHoleResponse,
        RelayResponse, RendezvousMessage,
    },
    sodiumoxide::crypto::{box_, sign},
    tcp::{new_listener, Encrypt, KxTranscript},
    Stream,
};

pub fn peer_id() -> &'static str {
    "123456789"
}

/// The rendezvous server keypair. Deterministic so a fixture that only receives the public key
/// and a fixture that only receives the secret key still agree with each other.
pub fn rs_keypair() -> (sign::PublicKey, sign::SecretKey) {
    sign::keypair_from_seed(&sign::Seed([7u8; 32]))
}

/// A stand-in controlled peer: completes the peer handshake and sends `Hash{salt:"s",challenge:"c"}`.
/// Returns its listening address and the identity blob an hbbs would sign for it.
pub async fn spawn_stub_peer() -> (SocketAddr, Vec<u8>) {
    let (_, rs_sk) = rs_keypair();
    let (sign_pk, sign_sk) = sign::gen_keypair();
    let id_pk = IdPk {
        id: peer_id().to_owned(),
        pk: sign_pk.0.to_vec().into(),
        kx_version: 0,
        ..Default::default()
    };
    let signed_id_pk = sign::sign(&id_pk.write_to_bytes().unwrap(), &rs_sk);
    let listener = new_listener("127.0.0.1:0", false).await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let (stream, peer) = listener.accept().await.unwrap();
        let mut conn = Stream::from(stream, peer);
        run_stub_peer(&mut conn, &sign_sk).await.unwrap();
    });
    (addr, signed_id_pk)
}

/// An hbbs that runs the key exchange, then answers a `PunchHoleRequest` with the peer's address.
pub async fn spawn_fake_hbbs(
    peer_addr: SocketAddr,
    signed_id_pk: Vec<u8>,
    rs_sk: sign::SecretKey,
) -> SocketAddr {
    spawn_fake_hbbs_with_peer(Some(peer_addr), signed_id_pk, rs_sk).await
}

/// An hbbs whose punch reply points at an address nothing listens on, and no relay.
pub async fn spawn_fake_hbbs_dead_peer(rs_sk: sign::SecretKey) -> SocketAddr {
    spawn_fake_hbbs_with_peer(None, Vec::new(), rs_sk).await
}

async fn spawn_fake_hbbs_with_peer(
    peer_addr: Option<SocketAddr>,
    signed_id_pk: Vec<u8>,
    rs_sk: sign::SecretKey,
) -> SocketAddr {
    let listener = new_listener("127.0.0.1:0", false).await.unwrap();
    let addr = listener.local_addr().unwrap();
    // Resolved only after the listener holds its port, so the two cannot collide.
    let peer_addr = peer_addr.unwrap_or_else(unbound_loopback_addr);
    tokio::spawn(async move {
        let (stream, peer) = listener.accept().await.unwrap();
        let mut conn = Stream::from(stream, peer);
        run_key_exchange_server(&mut conn, &rs_sk).await.unwrap();
        let msg = read_rendezvous(&mut conn).await;
        match msg.union {
            Some(rendezvous_message::Union::PunchHoleRequest(_)) => {}
            other => panic!("expected PunchHoleRequest, got {other:?}"),
        }
        let mut resp = RendezvousMessage::new();
        resp.set_punch_hole_response(PunchHoleResponse {
            socket_addr: hbb_common::AddrMangle::encode(peer_addr).into(),
            pk: signed_id_pk.into(),
            ..Default::default()
        });
        conn.send(&resp).await.unwrap();
    });
    addr
}

/// Same as `spawn_fake_hbbs`, but an hbbs from before the key exchange: the stream stays in the
/// clear and the controller must still punch through.
pub async fn spawn_fake_hbbs_plaintext(peer_addr: SocketAddr, signed_id_pk: Vec<u8>) -> SocketAddr {
    let listener = new_listener("127.0.0.1:0", false).await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let (stream, peer) = listener.accept().await.unwrap();
        let mut conn = Stream::from(stream, peer);
        let msg = read_rendezvous(&mut conn).await;
        match msg.union {
            Some(rendezvous_message::Union::PunchHoleRequest(_)) => {}
            other => panic!("expected PunchHoleRequest, got {other:?}"),
        }
        let mut resp = RendezvousMessage::new();
        resp.set_punch_hole_response(PunchHoleResponse {
            socket_addr: hbb_common::AddrMangle::encode(peer_addr).into(),
            pk: signed_id_pk.into(),
            ..Default::default()
        });
        conn.send(&resp).await.unwrap();
    });
    addr
}

/// An hbbs that reports the peer offline.
pub async fn spawn_fake_hbbs_offline() -> SocketAddr {
    let (_, rs_sk) = rs_keypair();
    let listener = new_listener("127.0.0.1:0", false).await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let (stream, peer) = listener.accept().await.unwrap();
        let mut conn = Stream::from(stream, peer);
        run_key_exchange_server(&mut conn, &rs_sk).await.unwrap();
        let msg = read_rendezvous(&mut conn).await;
        match msg.union {
            Some(rendezvous_message::Union::PunchHoleRequest(_)) => {}
            other => panic!("expected PunchHoleRequest, got {other:?}"),
        }
        let mut resp = RendezvousMessage::new();
        resp.set_punch_hole_response(PunchHoleResponse {
            failure: punch_hole_response::Failure::OFFLINE.into(),
            ..Default::default()
        });
        conn.send(&resp).await.unwrap();
    });
    addr
}

/// An hbbs that points at a relay, and the relay itself. Returns `(hbbs_addr, relay_addr)`.
/// The hbbs answers the punch with an empty address plus `relay_server`, then answers the relay
/// request that follows. The relay reads the controller's `RequestRelay` and then plays the stub
/// peer on the same connection.
pub async fn spawn_fake_relay(rs_sk: sign::SecretKey) -> (SocketAddr, SocketAddr) {
    spawn_fake_relay_inner(rs_sk, false).await
}

/// Like `spawn_fake_relay`, but the punch reply carries an address nothing listens on together
/// with the relay, so the controller must try the direct address, fail, and fall back.
pub async fn spawn_fake_relay_with_dead_peer(rs_sk: sign::SecretKey) -> (SocketAddr, SocketAddr) {
    spawn_fake_relay_inner(rs_sk, true).await
}

async fn spawn_fake_relay_inner(
    rs_sk: sign::SecretKey,
    dead_peer: bool,
) -> (SocketAddr, SocketAddr) {
    let expected_uuid: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let relay_expected = expected_uuid.clone();
    let relay_listener = new_listener("127.0.0.1:0", false).await.unwrap();
    let relay_addr = relay_listener.local_addr().unwrap();
    tokio::spawn(async move {
        let (stream, peer) = relay_listener.accept().await.unwrap();
        let mut conn = Stream::from(stream, peer);
        let msg = read_rendezvous(&mut conn).await;
        let uuid = match msg.union {
            Some(rendezvous_message::Union::RequestRelay(req)) => req.uuid,
            other => panic!("expected RequestRelay on the relay, got {other:?}"),
        };
        let expected = wait_for_uuid(&relay_expected).await;
        assert_eq!(
            uuid, expected,
            "the relay must be asked for the uuid the hbbs handed out"
        );
        let (_, sign_sk) = sign::gen_keypair();
        run_stub_peer(&mut conn, &sign_sk).await.unwrap();
    });

    let hbbs_listener = new_listener("127.0.0.1:0", false).await.unwrap();
    let hbbs_addr = hbbs_listener.local_addr().unwrap();
    // Resolved only after both listeners hold their ports, so nothing collides.
    let punch_addr = dead_peer.then(unbound_loopback_addr);
    tokio::spawn(async move {
        let (stream, peer) = hbbs_listener.accept().await.unwrap();
        let mut conn = Stream::from(stream, peer);
        run_key_exchange_server(&mut conn, &rs_sk).await.unwrap();
        let msg = read_rendezvous(&mut conn).await;
        match msg.union {
            Some(rendezvous_message::Union::PunchHoleRequest(req)) => {
                assert_eq!(
                    req.force_relay,
                    punch_addr.is_none(),
                    "the relay fixture punches through only when force_relay set the reply"
                );
            }
            other => panic!("expected PunchHoleRequest, got {other:?}"),
        }
        let socket_addr = punch_addr
            .map(hbb_common::AddrMangle::encode)
            .unwrap_or_default()
            .into();
        let mut resp = RendezvousMessage::new();
        resp.set_punch_hole_response(PunchHoleResponse {
            socket_addr,
            relay_server: relay_addr.to_string(),
            ..Default::default()
        });
        conn.send(&resp).await.unwrap();
        drop(conn);

        loop {
            let (stream, peer) = hbbs_listener.accept().await.unwrap();
            let mut conn = Stream::from(stream, peer);
            let msg = read_rendezvous(&mut conn).await;
            let uuid = match msg.union {
                Some(rendezvous_message::Union::RequestRelay(req)) => req.uuid,
                other => panic!("expected RequestRelay, got {other:?}"),
            };
            *expected_uuid
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(uuid.clone());
            let mut resp = RendezvousMessage::new();
            resp.set_relay_response(RelayResponse {
                uuid,
                relay_server: relay_addr.to_string(),
                ..Default::default()
            });
            conn.send(&resp).await.unwrap();
            drop(conn);
        }
    });

    (hbbs_addr, relay_addr)
}

/// A loopback address that was just released, so a TCP connect to it is refused.
fn unbound_loopback_addr() -> SocketAddr {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind loopback");
    let addr = listener.local_addr().expect("loopback addr");
    drop(listener);
    addr
}

/// Wait until the hbbs side has stored the uuid it handed out for a relay request.
async fn wait_for_uuid(uuid: &Mutex<Option<String>>) -> String {
    for _ in 0..300 {
        if let Some(uuid) = uuid.lock().unwrap().clone() {
            return uuid;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("the hbbs never received a relay request");
}

async fn read_rendezvous(conn: &mut Stream) -> RendezvousMessage {
    let bytes = conn
        .next_timeout(3000)
        .await
        .expect("rendezvous message")
        .expect("read");
    RendezvousMessage::parse_from_bytes(&bytes).expect("parse rendezvous message")
}

/// Server half of the hbbs key exchange: send the server key, decrypt the controller's sealed
/// key, and negotiate the split key both sides then speak under.
async fn run_key_exchange_server(
    conn: &mut Stream,
    rs_sk: &sign::SecretKey,
) -> hbb_common::ResultType<()> {
    let (box_pk, box_sk) = box_::gen_keypair();
    let mut msg = RendezvousMessage::new();
    msg.set_key_exchange(KeyExchange {
        keys: vec![sign::sign(&box_pk.0, rs_sk).into()],
        version: 1,
        ..Default::default()
    });
    conn.send(&msg).await?;

    let bytes = conn
        .next_timeout(3000)
        .await
        .ok_or_else(|| anyhow!("no key exchange reply"))??;
    let msg = RendezvousMessage::parse_from_bytes(&bytes)?;
    let Some(rendezvous_message::Union::KeyExchange(ex)) = msg.union else {
        bail!("expected KeyExchange");
    };
    if ex.keys.len() != 2 {
        bail!("key exchange must carry the ephemeral pk and the sealed key");
    }
    let key = Encrypt::decode(&ex.keys[1], &ex.keys[0], &box_sk)?;
    let picked = ex.version;
    conn.set_negotiated_key(
        key,
        false,
        &KxTranscript {
            initiator_pk: &ex.keys[0],
            responder_pk: &box_pk.0,
            advertised: 1,
            picked,
        },
    )?;
    Ok(())
}

/// Peer half of the peer handshake, plus one login `Hash`.
async fn run_stub_peer(conn: &mut Stream, sign_sk: &sign::SecretKey) -> hbb_common::ResultType<()> {
    let (our_pk_b, our_sk_b) = box_::gen_keypair();
    let id_pk = IdPk {
        id: peer_id().to_owned(),
        pk: our_pk_b.0.to_vec().into(),
        kx_version: 0,
        ..Default::default()
    };
    let mut msg = Message::new();
    msg.set_signed_id(SignedId {
        id: sign::sign(&id_pk.write_to_bytes()?, sign_sk).into(),
        ..Default::default()
    });
    conn.send(&msg).await?;

    let bytes = conn
        .next_timeout(3000)
        .await
        .ok_or_else(|| anyhow!("no public key from the controller"))??;
    let msg = Message::parse_from_bytes(&bytes)?;
    let Some(message::Union::PublicKey(pk)) = msg.union else {
        bail!("expected PublicKey");
    };
    let key = Encrypt::decode(&pk.symmetric_value, &pk.asymmetric_value, &our_sk_b)?;
    let picked = pk.kx_version;
    conn.set_negotiated_key(
        key,
        false,
        &KxTranscript {
            initiator_pk: &pk.asymmetric_value,
            responder_pk: &our_pk_b.0,
            advertised: 0,
            picked,
        },
    )?;

    let mut hash = Message::new();
    hash.set_hash(Hash {
        salt: "s".to_owned(),
        challenge: "c".to_owned(),
        ..Default::default()
    });
    conn.send(&hash).await?;
    Ok(())
}

pub enum StubScreenshot {
    Reply { msg: String, data: Vec<u8> },
    Silent,
}

/// Options for a stub peer that answers the login request and then plays a scripted peer.
pub struct StubPeerConfig {
    pub salt: String,
    pub challenge: String,
    pub login_error: Option<String>,
    pub peer_info: Option<PeerInfo>,
    pub before_login_response: Vec<Message>,
    pub after_login: Vec<Message>,
    pub screenshot: StubScreenshot,
}

impl Default for StubPeerConfig {
    fn default() -> Self {
        Self {
            salt: "salt".to_owned(),
            challenge: "challenge".to_owned(),
            login_error: None,
            peer_info: None,
            before_login_response: Vec::new(),
            after_login: Vec::new(),
            screenshot: StubScreenshot::Silent,
        }
    }
}

pub struct SessionStub {
    pub addr: SocketAddr,
    pub signed_id_pk: Vec<u8>,
    /// Every message the stub read from the controller, in arrival order.
    pub received: Arc<Mutex<Vec<Message>>>,
}

/// A stub peer that completes the handshake, logs the controller in, then sends whatever
/// `after_login` holds and records every message the controller sends.
pub async fn spawn_session_stub(cfg: StubPeerConfig) -> SessionStub {
    let (_, rs_sk) = rs_keypair();
    let (sign_pk, sign_sk) = sign::gen_keypair();
    let id_pk = IdPk {
        id: peer_id().to_owned(),
        pk: sign_pk.0.to_vec().into(),
        kx_version: 0,
        ..Default::default()
    };
    let signed_id_pk = sign::sign(&id_pk.write_to_bytes().unwrap(), &rs_sk);
    let listener = new_listener("127.0.0.1:0", false).await.unwrap();
    let addr = listener.local_addr().unwrap();
    let received = Arc::new(Mutex::new(Vec::new()));
    let received_task = received.clone();
    tokio::spawn(async move {
        let (stream, peer) = listener.accept().await.unwrap();
        let mut conn = Stream::from(stream, peer);
        run_session_stub(&mut conn, &sign_sk, cfg, received_task)
            .await
            .unwrap();
    });
    SessionStub {
        addr,
        signed_id_pk,
        received,
    }
}

async fn run_session_stub(
    conn: &mut Stream,
    sign_sk: &sign::SecretKey,
    cfg: StubPeerConfig,
    received: Arc<Mutex<Vec<Message>>>,
) -> hbb_common::ResultType<()> {
    let StubPeerConfig {
        salt,
        challenge,
        login_error,
        peer_info,
        after_login,
        before_login_response,
        screenshot,
    } = cfg;
    let (our_pk_b, our_sk_b) = box_::gen_keypair();
    let id_pk = IdPk {
        id: peer_id().to_owned(),
        pk: our_pk_b.0.to_vec().into(),
        kx_version: 1,
        ..Default::default()
    };
    let mut msg = Message::new();
    msg.set_signed_id(SignedId {
        id: sign::sign(&id_pk.write_to_bytes()?, sign_sk).into(),
        ..Default::default()
    });
    conn.send(&msg).await?;

    let bytes = conn
        .next_timeout(3000)
        .await
        .ok_or_else(|| anyhow!("no public key from the controller"))??;
    let msg = Message::parse_from_bytes(&bytes)?;
    let Some(message::Union::PublicKey(pk)) = msg.union else {
        bail!("expected PublicKey");
    };
    let key = Encrypt::decode(&pk.symmetric_value, &pk.asymmetric_value, &our_sk_b)?;
    let picked = pk.kx_version;
    conn.set_negotiated_key(
        key,
        false,
        &KxTranscript {
            initiator_pk: &pk.asymmetric_value,
            responder_pk: &our_pk_b.0,
            advertised: 1,
            picked,
        },
    )?;

    let mut hash = Message::new();
    hash.set_hash(Hash {
        salt,
        challenge,
        ..Default::default()
    });
    conn.send(&hash).await?;

    let bytes = conn
        .next_timeout(3000)
        .await
        .ok_or_else(|| anyhow!("no login request"))??;
    let msg = Message::parse_from_bytes(&bytes)?;
    record(&received, &msg);
    let Some(message::Union::LoginRequest(_)) = msg.union else {
        bail!("expected LoginRequest");
    };

    for msg in before_login_response {
        conn.send(&msg).await?;
    }

    if let Some(err) = login_error {
        let mut resp = Message::new();
        resp.set_login_response(LoginResponse {
            union: Some(login_response::Union::Error(err)),
            ..Default::default()
        });
        conn.send(&resp).await?;
        return Ok(());
    }

    let mut resp = Message::new();
    resp.set_login_response(LoginResponse {
        union: Some(login_response::Union::PeerInfo(
            peer_info.unwrap_or_else(session_peer_info),
        )),
        ..Default::default()
    });
    conn.send(&resp).await?;

    for msg in after_login {
        conn.send(&msg).await?;
    }

    while let Some(bytes) = conn.next_timeout(5000).await.and_then(|res| res.ok()) {
        if let Ok(msg) = Message::parse_from_bytes(&bytes) {
            record(&received, &msg);
            if let (
                Some(message::Union::ScreenshotRequest(request)),
                StubScreenshot::Reply { msg, data },
            ) = (&msg.union, &screenshot)
            {
                let mut resp = Message::new();
                resp.set_screenshot_response(ScreenshotResponse {
                    sid: request.sid.clone(),
                    msg: msg.clone(),
                    data: data.clone().into(),
                    ..Default::default()
                });
                conn.send(&resp).await?;
            }
        }
    }
    Ok(())
}

fn session_peer_info() -> PeerInfo {
    PeerInfo {
        username: "u".to_owned(),
        hostname: "h".to_owned(),
        platform: "Windows".to_owned(),
        displays: vec![DisplayInfo {
            x: 0,
            y: 0,
            width: 1920,
            height: 1080,
            name: "\\\\.\\DISPLAY1".to_owned(),
            online: true,
            ..Default::default()
        }],
        current_display: 0,
        version: "1.5.4".to_owned(),
        ..Default::default()
    }
}

fn record(received: &Arc<Mutex<Vec<Message>>>, msg: &Message) {
    if let Ok(mut list) = received.lock() {
        list.push(msg.clone());
    }
}

/// Poll the stub's recorded messages until one matches, up to ~3s.
pub async fn wait_for(
    received: &Arc<Mutex<Vec<Message>>>,
    pred: impl Fn(&Message) -> bool,
) -> Option<Message> {
    for _ in 0..300 {
        if let Ok(list) = received.lock() {
            if let Some(msg) = list.iter().find(|msg| pred(msg)) {
                return Some(msg.clone());
            }
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    None
}
