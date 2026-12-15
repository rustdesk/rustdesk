use hbb_common::{
    anyhow::bail,
    config::DiscoveryPeer,
    log,
    protobuf::Message as _,
    rendezvous_proto::{rendezvous_message::Union, PeerDiscovery, RendezvousMessage},
    throttled_log,
    tokio::{self, sync::mpsc, time::Instant},
    ResultType,
};
use std::{
    collections::HashMap,
    net::{IpAddr, UdpSocket},
    sync::{Arc, Mutex},
    time::Duration,
};

pub(super) const SCAN_DURATION: Duration = Duration::from_secs(3);
const SAVE_INTERVAL: Duration = Duration::from_millis(300);
pub(super) const LOG_INTERVAL: Duration = Duration::from_secs(60);
const MAX_PEERS: usize = 1024;
const MAX_ADDRESSES: usize = 16;
const MAX_DATAGRAMS: usize = MAX_PEERS * MAX_ADDRESSES;
const MAX_PER_SOURCE: usize = 16;
const MAX_NAME_BYTES: usize = 512;
const MAX_PLATFORM_BYTES: usize = 64;
const MAX_MAC_BYTES: usize = 32;

type Response = (IpAddr, PeerDiscovery);

#[derive(Default)]
struct Budget {
    received: usize,
    sources: HashMap<IpAddr, usize>,
}

pub(super) struct Scan {
    deadline: Instant,
    budget: Mutex<Budget>,
    tx: mpsc::Sender<Response>,
}

impl Scan {
    pub(super) fn count_datagram(&self, source: Option<IpAddr>) -> ResultType<bool> {
        let mut budget = self.budget.lock().unwrap();
        // Truncated datagrams can arrive without a source but still count towards the limit.
        if budget.received >= MAX_DATAGRAMS {
            bail!("LAN discovery datagram limit reached");
        }
        budget.received += 1;
        let Some(ip) = source else { return Ok(false) };
        let count = budget.sources.entry(ip).or_default();
        if *count >= MAX_PER_SOURCE {
            throttled_log!(LOG_INTERVAL, warn, "LAN discovery source limit reached");
            return Ok(false);
        }
        *count += 1;
        Ok(true)
    }

    pub(super) fn is_open(&self) -> bool {
        Instant::now() < self.deadline && !self.tx.is_closed()
    }

    pub(super) fn decode(&self, ip: IpAddr, data: &[u8]) -> ResultType<Option<PeerDiscovery>> {
        if !self.is_open() || !self.count_datagram(Some(ip))? {
            return Ok(None);
        }
        let msg = match RendezvousMessage::parse_from_bytes(data) {
            Ok(msg) => msg,
            Err(err) => {
                log::trace!("Invalid LAN discovery message: {err}");
                return Ok(None);
            }
        };
        let Some(Union::PeerDiscovery(peer)) = msg.union else {
            return Ok(None);
        };
        if peer.cmd != "pong" {
            return Ok(None);
        }
        if !crate::common::is_valid_untrusted_peer_id(&peer.id)
            || peer.hostname.len() > MAX_NAME_BYTES
            || peer.username.len() > MAX_NAME_BYTES
            || peer.platform.len() > MAX_PLATFORM_BYTES
            || peer.mac.len() > MAX_MAC_BYTES
        {
            throttled_log!(LOG_INTERVAL, warn, "Invalid LAN discovery peer fields");
            return Ok(None);
        }
        Ok(Some(peer))
    }

    pub(super) fn submit(&self, ip: IpAddr, peer: PeerDiscovery) {
        if let Err(err) = self.tx.try_send((ip, peer)) {
            throttled_log!(LOG_INTERVAL, warn, "LAN discovery response dropped: {err}");
        }
    }
}

type Responses = (Instant, mpsc::Receiver<Response>);

pub(super) fn spawn_wait_responses(sockets: Vec<UdpSocket>, deadline: Instant) -> Responses {
    let (tx, rx) = mpsc::channel(MAX_PEERS);
    let scan = Arc::new(Scan {
        deadline,
        budget: Mutex::default(),
        tx,
    });
    for socket in sockets {
        let scan = Arc::clone(&scan);
        std::thread::spawn(move || {
            if let Err(err) = super::wait_response(socket, &scan) {
                throttled_log!(LOG_INTERVAL, warn, "LAN discovery receiver stopped: {err}");
            }
        });
    }
    (deadline, rx)
}

fn update_peer(
    addresses: HashMap<String, String>,
    ip: IpAddr,
    peer: PeerDiscovery,
) -> DiscoveryPeer {
    let ip = ip.to_string();
    let mut ip_mac = addresses;
    let known = ip_mac.contains_key(&ip);
    if !known && ip_mac.len() >= MAX_ADDRESSES {
        throttled_log!(LOG_INTERVAL, warn, "LAN discovery address limit reached");
    } else if !peer.mac.is_empty() && peer.mac.parse::<wol::MacAddr>().is_err() {
        log::trace!("Ignoring invalid LAN discovery MAC address");
    } else if !known || !peer.mac.is_empty() {
        ip_mac.insert(ip, peer.mac);
    }
    DiscoveryPeer {
        id: peer.id,
        username: peer.username,
        hostname: peer.hostname,
        platform: peer.platform,
        online: true,
        ip_mac,
    }
}

pub(super) async fn handle_received_peers(
    (deadline, mut rx): Responses,
    cached: Vec<DiscoveryPeer>,
    mut save: impl FnMut(&[DiscoveryPeer]),
) {
    let mut peers = cached;
    for peer in &mut peers {
        peer.online = false;
    }
    let incremental =
        peers.len() <= MAX_PEERS && peers.iter().all(|p| p.ip_mac.len() <= MAX_ADDRESSES);
    if !incremental {
        throttled_log!(LOG_INTERVAL, warn, "Oversized LAN cache retained");
    }

    let mut last_write_time: Option<Instant> = None;
    while let Ok(Some((ip, peer))) = tokio::time::timeout_at(deadline, rx.recv()).await {
        if Instant::now() >= deadline {
            break;
        }
        let addresses = if let Some(pos) = peers.iter().position(|p| p.id == peer.id) {
            peers.remove(pos).ip_mac
        } else if peers.len() < MAX_PEERS {
            HashMap::new()
        } else {
            throttled_log!(LOG_INTERVAL, warn, "LAN discovery device limit reached");
            continue;
        };
        peers.insert(0, update_peer(addresses, ip, peer));
        if incremental && last_write_time.map_or(true, |t| t.elapsed() >= SAVE_INTERVAL) {
            save(&peers);
            last_write_time = Some(Instant::now());
        }
    }
    save(&peers);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn reply(id: &str) -> Response {
        let peer = PeerDiscovery {
            id: id.into(),
            username: "Müller".into(),
            ..Default::default()
        };
        (IpAddr::from([192, 0, 2, 1]), peer)
    }

    #[tokio::test(start_paused = true)]
    async fn scan_finishes_at_deadline_with_a_sender_still_open() {
        let (tx, rx) = mpsc::channel(1);
        let deadline = Instant::now() + SCAN_DURATION;
        tokio::time::advance(SCAN_DURATION / 2).await;
        tx.try_send(reply("123456")).unwrap();

        let mut saved = Vec::new();
        let scan = handle_received_peers((deadline, rx), Vec::new(), |peers| {
            saved = peers.to_vec();
        });
        tokio::time::timeout(SCAN_DURATION, scan).await.unwrap();
        assert!(Instant::now() >= deadline && Instant::now() < deadline + SAVE_INTERVAL);
        assert_eq!(saved[0].id, "123456");
    }

    #[tokio::test]
    async fn full_cache_refreshes_known_devices_without_evicting_others() {
        let cached = (1..=MAX_PEERS)
            .map(|n| DiscoveryPeer {
                id: n.to_string(),
                ..Default::default()
            })
            .collect();
        let (tx, rx) = mpsc::channel(2);
        tx.try_send(reply("123456")).unwrap();
        tx.try_send(reply("1")).unwrap();
        drop(tx);
        let mut saved = Vec::new();
        handle_received_peers((Instant::now() + SCAN_DURATION, rx), cached, |peers| {
            saved = peers.to_vec();
        })
        .await;
        assert_eq!(saved.len(), MAX_PEERS);
        assert!(saved.iter().all(|peer| peer.id != "123456"));
        assert!(saved[0].online && saved[0].id == "1");
        assert_eq!(saved[0].username, "Müller");
    }
}
