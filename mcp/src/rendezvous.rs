use std::net::SocketAddr;

use hbb_common::{
    anyhow::{anyhow, Context},
    bail,
    config::{CONNECT_TIMEOUT, RELAY_PORT, RENDEZVOUS_PORT, RENDEZVOUS_TIMEOUT},
    log,
    protobuf::Message as _,
    rendezvous_proto::{
        rendezvous_message::Union, ConnType, NatType, PunchHoleRequest, RendezvousMessage,
        RequestRelay,
    },
    socket_client::{check_port, connect_tcp, connect_tcp_local},
    uuid::Uuid,
    AddrMangle, ResultType, Stream,
};

use crate::crypto;

pub const PROTOCOL_VERSION: &str = "1.5.4";

pub struct RendezvousOutcome {
    pub conn: Stream,
    pub signed_id_pk: Vec<u8>,
    pub via_relay: bool,
}

pub async fn connect(
    peer_id: &str,
    rendezvous_server: &str,
    key: &str,
    force_relay: bool,
) -> ResultType<RendezvousOutcome> {
    let server = check_port(rendezvous_server, RENDEZVOUS_PORT);
    let mut socket = connect_tcp(server.as_str(), CONNECT_TIMEOUT)
        .await
        .with_context(|| format!("failed to connect to rendezvous server {server}"))?;

    // A server that speaks the key exchange sends it before the punch. One that answers with a
    // business message straight away is taken as already answered below; one that completes the
    // exchange (or stays silent) leaves `pending` empty.
    let mut pending = None;
    let mut key_exchange_error = None;
    if !key.is_empty() {
        match crypto::key_exchange(&mut socket, key).await {
            Ok(msg) => pending = msg,
            Err(err) => {
                log::debug!("rendezvous key exchange did not complete: {:#}", err);
                key_exchange_error = Some(err);
            }
        }
    }

    let mut msg = RendezvousMessage::new();
    msg.set_punch_hole_request(PunchHoleRequest {
        id: peer_id.to_owned(),
        token: String::new(),
        nat_type: NatType::UNKNOWN_NAT.into(),
        licence_key: key.to_owned(),
        conn_type: ConnType::DEFAULT_CONN.into(),
        version: PROTOCOL_VERSION.to_owned(),
        udp_port: 0,
        force_relay,
        ..Default::default()
    });
    socket
        .send(&msg)
        .await
        .with_context(|| "failed to send punch hole request")?;

    let response = match pending {
        Some(msg) => msg,
        None => match next_non_key_exchange(&mut socket, RENDEZVOUS_TIMEOUT).await {
            Some(msg) => msg,
            None => {
                if let Some(err) = key_exchange_error {
                    return Err(err.context("no rendezvous response after the key exchange failed"));
                }
                bail!("no rendezvous response");
            }
        },
    };

    let signed_id_pk;
    let relay_server;
    let mut relay_uuid = None;
    let mut peer_addr: Option<SocketAddr> = None;
    match response.union {
        Some(Union::PunchHoleResponse(ph)) => {
            if ph.socket_addr.is_empty() {
                if !ph.other_failure.is_empty() {
                    bail!(ph.other_failure);
                }
                // An empty address with a relay is how an hbbs that will not punch answers a
                // relay-forced request; an empty address without one is a failure.
                if ph.failure.value() == 0 && !ph.relay_server.is_empty() {
                    signed_id_pk = ph.pk.to_vec();
                    relay_server = ph.relay_server;
                } else {
                    bail!(punch_failure(ph.failure.value()));
                }
            } else {
                signed_id_pk = ph.pk.to_vec();
                relay_server = ph.relay_server;
                peer_addr = Some(AddrMangle::decode(&ph.socket_addr));
            }
        }
        Some(Union::RelayResponse(rs)) => {
            if !rs.refuse_reason.is_empty() {
                bail!(rs.refuse_reason);
            }
            signed_id_pk = rs.pk().to_vec();
            relay_uuid = (!rs.uuid.is_empty()).then_some(rs.uuid);
            relay_server = rs.relay_server;
        }
        _ => bail!("unexpected rendezvous response"),
    }

    if !force_relay {
        if let Some(addr) = peer_addr {
            match connect_tcp_local(addr, None, CONNECT_TIMEOUT).await {
                Ok(conn) => {
                    return Ok(RendezvousOutcome {
                        conn,
                        signed_id_pk,
                        via_relay: false,
                    })
                }
                Err(err) => log::debug!("direct connection to {addr} failed, trying relay: {err}"),
            }
        }
    }

    if relay_server.is_empty() {
        bail!("no relay server available");
    }
    let uuid = match relay_uuid {
        Some(uuid) => uuid,
        None => request_relay(&server, peer_id, &relay_server, !signed_id_pk.is_empty()).await?,
    };
    let conn = create_relay(&relay_server, peer_id, key, &uuid).await?;
    Ok(RendezvousOutcome {
        conn,
        signed_id_pk,
        via_relay: true,
    })
}

pub fn check_relay_uuid(uuid: &str) -> ResultType<()> {
    if uuid.is_empty() {
        bail!("empty relay uuid");
    }
    if uuid.len() > 128 {
        bail!("relay uuid is longer than 128 bytes");
    }
    if !uuid
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    {
        bail!("relay uuid contains a character outside [A-Za-z0-9_-]");
    }
    Ok(())
}

pub async fn next_non_key_exchange(
    conn: &mut Stream,
    ms_timeout: u64,
) -> Option<RendezvousMessage> {
    for _ in 0..2 {
        match conn.next_timeout(ms_timeout).await {
            Some(Ok(bytes)) => match RendezvousMessage::parse_from_bytes(&bytes) {
                Ok(msg) => {
                    if matches!(msg.union, Some(Union::KeyExchange(_))) {
                        continue;
                    }
                    return Some(msg);
                }
                Err(err) => {
                    log::debug!("invalid rendezvous message: {err}");
                    return None;
                }
            },
            Some(Err(err)) => {
                log::debug!("rendezvous read failed: {err}");
                return None;
            }
            None => return None,
        }
    }
    None
}

fn punch_failure(failure: i32) -> anyhow::Error {
    match failure {
        0 => anyhow!("peer id not found"),
        2 => anyhow!("peer is offline"),
        3 => anyhow!("license key mismatch"),
        4 => anyhow!("license overuse"),
        n => anyhow!("punch hole failed: {n}"),
    }
}

/// Ask the rendezvous server to pair us with the peer on `relay_server`. Each attempt uses a
/// fresh socket and uuid, which the relay pairs on; returns the uuid of the successful attempt.
async fn request_relay(
    rendezvous_server: &str,
    peer_id: &str,
    relay_server: &str,
    secure: bool,
) -> ResultType<String> {
    let mut last_error = None;
    for attempt in 1..=3 {
        let mut socket = connect_tcp(rendezvous_server, CONNECT_TIMEOUT)
            .await
            .with_context(|| {
                format!("failed to connect to rendezvous server for relay request #{attempt}")
            })?;
        let uuid = Uuid::new_v4().to_string();
        let mut msg = RendezvousMessage::new();
        msg.set_request_relay(RequestRelay {
            id: peer_id.to_owned(),
            uuid: uuid.clone(),
            relay_server: relay_server.to_owned(),
            secure,
            ..Default::default()
        });
        socket
            .send(&msg)
            .await
            .with_context(|| format!("failed to send relay request #{attempt}"))?;

        match next_non_key_exchange(&mut socket, CONNECT_TIMEOUT).await {
            Some(response) => match response.union {
                Some(Union::RelayResponse(rs)) => {
                    if !rs.refuse_reason.is_empty() {
                        bail!(rs.refuse_reason);
                    }
                    return Ok(uuid);
                }
                _ => {
                    last_error = Some(anyhow!(
                        "relay request #{attempt} got an unexpected response"
                    ))
                }
            },
            None => last_error = Some(anyhow!("relay request #{attempt} timed out")),
        }
    }
    Err(last_error
        .unwrap_or_else(|| anyhow!("relay request failed"))
        .context("relay request timeout"))
}

/// Open the relay leg and send its pairing request. The reply is the peer's own handshake, which
/// the caller reads from the returned stream.
async fn create_relay(
    relay_server: &str,
    peer_id: &str,
    key: &str,
    uuid: &str,
) -> ResultType<Stream> {
    check_relay_uuid(uuid)?;
    let relay = check_port(relay_server, RELAY_PORT);
    let mut conn = connect_tcp(relay.as_str(), CONNECT_TIMEOUT)
        .await
        .with_context(|| format!("failed to connect to relay server {relay}"))?;
    let mut msg = RendezvousMessage::new();
    msg.set_request_relay(RequestRelay {
        licence_key: key.to_owned(),
        id: peer_id.to_owned(),
        uuid: uuid.to_owned(),
        conn_type: ConnType::DEFAULT_CONN.into(),
        ..Default::default()
    });
    conn.send(&msg)
        .await
        .with_context(|| "failed to send relay connect request")?;
    Ok(conn)
}
