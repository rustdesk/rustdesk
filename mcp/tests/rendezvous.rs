mod common;

use base::message_proto::{message, Message, PublicKey};
use hbb_common::{
    base64::{engine::general_purpose::STANDARD, Engine},
    protobuf::Message as _,
    rendezvous_proto::IdPk,
    tcp::KxTranscript,
    Stream,
};
use rustdesk_mcp::rendezvous::{check_relay_uuid, connect};

#[tokio::test]
async fn punch_hole_then_direct_connect() {
    let (rs_pk, rs_sk) = common::rs_keypair();
    let key = STANDARD.encode(rs_pk.0);
    let (peer_addr, signed_id_pk) = common::spawn_stub_peer().await;
    let hbbs_addr = common::spawn_fake_hbbs(peer_addr, signed_id_pk, rs_sk).await;

    let mut outcome = connect(common::peer_id(), &hbbs_addr.to_string(), &key, false)
        .await
        .unwrap();

    assert!(!outcome.via_relay);
    assert!(!outcome.signed_id_pk.is_empty());
    assert_hash(complete_peer_handshake(&mut outcome.conn).await);
}

#[tokio::test]
async fn force_relay_uses_relay_server() {
    let (rs_pk, rs_sk) = common::rs_keypair();
    let key = STANDARD.encode(rs_pk.0);
    let (hbbs_addr, _relay_addr) = common::spawn_fake_relay(rs_sk).await;

    let mut outcome = connect(common::peer_id(), &hbbs_addr.to_string(), &key, true)
        .await
        .unwrap();

    assert!(outcome.via_relay);
    assert_hash(complete_peer_handshake(&mut outcome.conn).await);
}

#[tokio::test]
async fn offline_peer_reports_offline() {
    let (rs_pk, _rs_sk) = common::rs_keypair();
    let key = STANDARD.encode(rs_pk.0);
    let hbbs_addr = common::spawn_fake_hbbs_offline().await;

    let err = connect(common::peer_id(), &hbbs_addr.to_string(), &key, false)
        .await
        .err()
        .expect("connect should fail for an offline peer");

    assert!(err.to_string().to_lowercase().contains("offline"), "{err}");
}

#[tokio::test]
async fn punch_hole_without_key_exchange_uses_plaintext() {
    // R2 的「带 key 但 hbbs 沉默 → key_exchange 返回 Ok(None) → 明文继续」分支未覆盖：fake hbbs 需静默等满 RENDEZVOUS_TIMEOUT(12s)，不值得为此加慢测试（已登记为已知缺口）。
    let (peer_addr, signed_id_pk) = common::spawn_stub_peer().await;
    let hbbs_addr = common::spawn_fake_hbbs_plaintext(peer_addr, signed_id_pk).await;

    let mut outcome = connect(common::peer_id(), &hbbs_addr.to_string(), "", false)
        .await
        .unwrap();

    assert!(!outcome.via_relay);
    assert_hash(complete_peer_handshake(&mut outcome.conn).await);
}

#[tokio::test]
async fn direct_failure_falls_back_to_relay() {
    let (rs_pk, rs_sk) = common::rs_keypair();
    let key = STANDARD.encode(rs_pk.0);
    let (hbbs_addr, _relay_addr) = common::spawn_fake_relay_with_dead_peer(rs_sk).await;

    let mut outcome = connect(common::peer_id(), &hbbs_addr.to_string(), &key, false)
        .await
        .unwrap();

    assert!(outcome.via_relay);
    assert_hash(complete_peer_handshake(&mut outcome.conn).await);
}

#[tokio::test]
async fn no_relay_available_reports_error() {
    let (rs_pk, rs_sk) = common::rs_keypair();
    let key = STANDARD.encode(rs_pk.0);
    let hbbs_addr = common::spawn_fake_hbbs_dead_peer(rs_sk).await;

    let err = connect(common::peer_id(), &hbbs_addr.to_string(), &key, false)
        .await
        .err()
        .expect("connect should fail without a relay");

    assert!(
        err.to_string().contains("no relay server available"),
        "{err}"
    );
}

#[test]
fn relay_uuid_rules() {
    assert!(check_relay_uuid("abc-DEF_123").is_ok());
    assert!(check_relay_uuid("").is_err());
    assert!(check_relay_uuid("has space").is_err());
    assert!(check_relay_uuid(&"a".repeat(129)).is_err());
}

/// Peer half of the handshake this crate leaves to its caller: read `SignedId`, key the channel,
/// then read the login `Hash`. Signature verification is not the point of these tests.
async fn complete_peer_handshake(conn: &mut Stream) -> (String, String) {
    let bytes = conn
        .next_timeout(3000)
        .await
        .expect("SignedId from the peer")
        .expect("read");
    let msg = Message::parse_from_bytes(&bytes).expect("parse SignedId");
    let Some(message::Union::SignedId(si)) = msg.union else {
        panic!("expected SignedId, got {msg:?}");
    };
    // `sign` output is the 64-byte signature followed by the signed message. Identity checking is
    // not what these tests cover, so the payload is taken without verifying it.
    let payload = si.id.get(64..).expect("signed IdPk payload");
    let id_pk = IdPk::parse_from_bytes(payload).expect("parse IdPk");
    let peer_pk: [u8; 32] = id_pk.pk.as_ref().try_into().expect("peer pk length");
    let (asym, sym, key) = rustdesk_mcp::crypto::create_symmetric_key_msg(&peer_pk);

    let mut out = Message::new();
    out.set_public_key(PublicKey {
        asymmetric_value: asym.clone(),
        symmetric_value: sym,
        kx_version: 0,
        ..Default::default()
    });
    conn.send(&out).await.expect("send PublicKey");
    conn.set_negotiated_key(
        key,
        true,
        &KxTranscript {
            initiator_pk: &asym,
            responder_pk: id_pk.pk.as_ref(),
            advertised: id_pk.kx_version,
            picked: 0,
        },
    )
    .expect("set negotiated key");

    let bytes = conn
        .next_timeout(3000)
        .await
        .expect("Hash from the peer")
        .expect("read");
    let msg = Message::parse_from_bytes(&bytes).expect("parse Hash");
    let Some(message::Union::Hash(hash)) = msg.union else {
        panic!("expected Hash, got {msg:?}");
    };
    (hash.salt, hash.challenge)
}

fn assert_hash((salt, challenge): (String, String)) {
    assert_eq!(salt, "s");
    assert_eq!(challenge, "c");
}
