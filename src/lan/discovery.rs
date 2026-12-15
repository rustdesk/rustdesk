use hbb_common::{
    anyhow::bail,
    config::DiscoveryPeer,
    log,
    protobuf::Message as _,
    rendezvous_proto::{rendezvous_message::Union, PeerDiscovery, RendezvousMessage},
    throttled_log,
    tokio::{
        self,
        sync::mpsc::{self, error::TrySendError},
        time::Instant,
    },
    ResultType,
};
use std::{
    collections::HashMap,
    net::{IpAddr, UdpSocket},
    sync::{Arc, Mutex},
    time::Duration,
};

const SCAN_DURATION: Duration = Duration::from_secs(3);
const SAVE_INTERVAL: Duration = Duration::from_millis(300);
pub(super) const LOG_INTERVAL: Duration = Duration::from_secs(60);
const MAX_PEERS: usize = 1024;
const MAX_ADDRESSES: usize = 16;
const MAX_DATAGRAMS: usize = MAX_PEERS * MAX_ADDRESSES;
const MAX_PER_SOURCE: usize = 16;
const MAX_NAME_BYTES: usize = 512;
const MAX_PLATFORM_BYTES: usize = 64;
const MAX_MAC_BYTES: usize = 32;

pub(super) type Response = (IpAddr, PeerDiscovery);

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
        match self.tx.try_send((ip, peer)) {
            Ok(()) => {}
            Err(TrySendError::Closed(_)) => log::trace!("LAN discovery finished"),
            Err(TrySendError::Full(_)) => {
                throttled_log!(LOG_INTERVAL, warn, "LAN discovery queue full");
            }
        }
    }
}

pub(super) struct Discovery {
    deadline: Instant,
    peers: Vec<DiscoveryPeer>,
}

impl Discovery {
    pub(super) fn new(cached: Vec<DiscoveryPeer>) -> Self {
        let mut peers = cached;
        for peer in &mut peers {
            peer.online = false;
        }
        Self {
            deadline: Instant::now() + SCAN_DURATION,
            peers,
        }
    }

    pub(super) fn listen(&self, sockets: Vec<UdpSocket>) -> mpsc::Receiver<Response> {
        let (tx, rx) = mpsc::channel(MAX_PEERS);
        let scan = Arc::new(Scan {
            deadline: self.deadline,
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
        rx
    }

    fn merge(&mut self, ip: IpAddr, peer: PeerDiscovery) -> bool {
        let ip = ip.to_string();
        let mut ip_mac = if let Some(pos) = self.peers.iter().position(|old| old.id == peer.id) {
            self.peers.remove(pos).ip_mac
        } else if self.peers.len() >= MAX_PEERS {
            throttled_log!(LOG_INTERVAL, warn, "LAN discovery device limit reached");
            return false;
        } else {
            HashMap::new()
        };
        let known = ip_mac.contains_key(&ip);
        if !known && ip_mac.len() >= MAX_ADDRESSES {
            throttled_log!(LOG_INTERVAL, warn, "LAN discovery address limit reached");
        } else if !peer.mac.is_empty() && peer.mac.parse::<wol::MacAddr>().is_err() {
            log::trace!("Ignoring invalid LAN discovery MAC address");
        } else if !known || !peer.mac.is_empty() {
            ip_mac.insert(ip, peer.mac);
        }
        let device = DiscoveryPeer {
            id: peer.id,
            username: peer.username,
            hostname: peer.hostname,
            platform: peer.platform,
            online: true,
            ip_mac,
        };
        self.peers.insert(0, device);
        true
    }

    pub(super) async fn collect(
        mut self,
        mut rx: mpsc::Receiver<Response>,
        mut save: impl FnMut(&[DiscoveryPeer]),
    ) {
        let incremental = self.peers.len() <= MAX_PEERS
            && self.peers.iter().all(|p| p.ip_mac.len() <= MAX_ADDRESSES);
        if !incremental {
            throttled_log!(LOG_INTERVAL, warn, "Oversized LAN cache retained");
        }
        let mut last_save: Option<Instant> = None;
        while let Ok(Some((ip, peer))) = tokio::time::timeout_at(self.deadline, rx.recv()).await {
            if Instant::now() >= self.deadline {
                break;
            }
            if !self.merge(ip, peer) {
                continue;
            }
            if incremental && last_save.map_or(true, |t| t.elapsed() >= SAVE_INTERVAL) {
                save(&self.peers);
                last_save = Some(Instant::now());
            }
        }
        // LanPeers::store only logs failures, so an incremental write cannot confirm persistence.
        save(&self.peers);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn reply(id: &str, interface: u8) -> Response {
        let peer = PeerDiscovery {
            cmd: "pong".into(),
            id: id.into(),
            username: "Müller".into(),
            mac: format!("02:00:00:00:00:{interface:02x}"),
            ..Default::default()
        };
        (IpAddr::from([192, 0, 2, interface]), peer)
    }

    async fn scan(cached: Vec<DiscoveryPeer>, replies: Vec<Response>) -> Vec<DiscoveryPeer> {
        let (tx, rx) = mpsc::channel(replies.len());
        for response in replies {
            tx.try_send(response).unwrap();
        }
        drop(tx);
        let mut saved = Vec::new();
        Discovery::new(cached)
            .collect(rx, |peers| saved = peers.to_vec())
            .await;
        saved
    }

    #[tokio::test(start_paused = true)]
    async fn scan_finishes_at_deadline_with_a_sender_still_open() {
        let (tx, rx) = mpsc::channel(1);
        let discovery = Discovery::new(Vec::new());
        let start = Instant::now();
        tokio::time::advance(SCAN_DURATION / 2).await;
        tx.try_send(reply("123456", 1)).unwrap();
        let mut final_id = None;
        let scan = discovery.collect(rx, |peers| {
            if start.elapsed() >= SCAN_DURATION {
                final_id = peers.first().map(|peer| peer.id.clone());
            }
        });
        tokio::time::timeout(SCAN_DURATION, scan).await.unwrap();
        assert_eq!(final_id.as_deref(), Some("123456"));
        assert!(start.elapsed() < SCAN_DURATION + SAVE_INTERVAL);
    }

    #[tokio::test]
    async fn full_cache_refreshes_known_devices_without_evicting_others() {
        let cached_peer = |n: usize| DiscoveryPeer {
            id: n.to_string(),
            ..Default::default()
        };
        let cached = (1..MAX_PEERS).map(cached_peer).collect();
        let saved = scan(cached, vec![reply("123456", 1)]).await;
        let saved = scan(saved, vec![reply("654321", 2), reply("123456", 3)]).await;
        assert_eq!(saved.len(), MAX_PEERS);
        assert!(saved.iter().all(|peer| peer.id != "654321"));
        assert!(saved[0].online && saved[0].ip_mac.contains_key("192.0.2.3"));
        assert!(saved[0].ip_mac.contains_key("192.0.2.1"));

        let mut legacy = saved;
        legacy[0].ip_mac = (1..=MAX_ADDRESSES + 1)
            .map(|i| (format!("192.0.2.{i}"), String::new()))
            .collect();
        legacy.push(cached_peer(MAX_PEERS));
        let saved = scan(legacy, vec![reply("654321", 2), reply("123456", 1)]).await;
        assert_eq!(saved.len(), MAX_PEERS + 1);
        let retained_id = MAX_PEERS.to_string();
        assert!(saved.iter().any(|peer| peer.id == retained_id));
        assert!(saved.iter().all(|peer| peer.id != "654321"));
        assert_eq!(saved[0].ip_mac.len(), MAX_ADDRESSES + 1);
        assert_eq!(saved[0].ip_mac["192.0.2.1"], "02:00:00:00:00:01");
    }

    #[tokio::test]
    async fn one_device_keeps_distinct_interfaces_across_username_changes() {
        let mut replies: Vec<_> = (1..=MAX_ADDRESSES + 1)
            .map(|i| reply("123456", i as u8))
            .collect();
        replies[0].1.username.clear();
        let mut missing_mac = reply("123456", 1);
        missing_mac.1.mac.clear();
        replies.push(missing_mac.clone());
        let mut invalid_mac = reply("123456", 1);
        invalid_mac.1.mac = "02:00:00:00:00:ZZ".into();
        replies.push(invalid_mac);
        let saved = scan(Vec::new(), replies).await;
        assert_eq!(saved.len(), 1);
        assert_eq!(saved[0].username, "Müller");
        assert_eq!(saved[0].ip_mac.len(), MAX_ADDRESSES);
        assert_eq!(saved[0].ip_mac["192.0.2.1"], "02:00:00:00:00:01");
        let saved = scan(saved, vec![reply("123456", 250), missing_mac]).await;
        assert_eq!(saved[0].ip_mac.len(), MAX_ADDRESSES);
        assert!(!saved[0].ip_mac.contains_key("192.0.2.250"));
        assert_eq!(saved[0].ip_mac["192.0.2.1"], "02:00:00:00:00:01");
    }
}
