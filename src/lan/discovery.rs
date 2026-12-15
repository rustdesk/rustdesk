use super::{bail, log, HashMap, Instant, IpAddr, PeerDiscovery, ResultType, SocketAddr};
use hbb_common::{config::DiscoveryPeer, throttled_log, tokio::sync::mpsc};
use std::{
    io::{self, ErrorKind},
    sync::Mutex,
    time::Duration,
};

pub(super) const SCAN_DURATION: Duration = Duration::from_secs(3);
pub(super) const MAX_PEERS: usize = 1024;
const MAX_ADDRESSES: usize = 16;
const MAX_DATAGRAMS: usize = MAX_PEERS * MAX_ADDRESSES;
const MAX_PER_SOURCE: usize = 16;
const MAX_NAME_BYTES: usize = 512;
const MAX_PLATFORM_BYTES: usize = 64;
const MAX_MAC_BYTES: usize = 32;
const LOG_INTERVAL: Duration = Duration::from_secs(60);

#[derive(Default)]
struct Budget {
    received: usize,
    sources: HashMap<IpAddr, usize>,
}

pub(super) struct Scan {
    deadline: Instant,
    tx: mpsc::Sender<DiscoveryPeer>,
    budget: Mutex<Budget>,
}

impl Scan {
    pub(super) fn new(deadline: Instant, tx: mpsc::Sender<DiscoveryPeer>) -> Self {
        Self {
            deadline,
            tx,
            budget: Mutex::default(),
        }
    }

    pub(super) fn is_open(&self) -> bool {
        Instant::now() < self.deadline && !self.tx.is_closed()
    }

    pub(super) fn accept(
        &self,
        result: io::Result<(usize, SocketAddr)>,
    ) -> ResultType<Option<(usize, SocketAddr)>> {
        let packet = match result {
            Ok(packet) => Some(packet),
            Err(e) if is_datagram_error(&e) => {
                throttled_log!(LOG_INTERVAL, warn, "LAN discovery datagram error: {e}");
                None
            }
            Err(e) => match e.kind() {
                ErrorKind::TimedOut | ErrorKind::WouldBlock | ErrorKind::Interrupted => {
                    return Ok(None)
                }
                _ => return Err(e.into()),
            },
        };
        // Count truncated datagrams too, even when the OS provides no source address.
        let mut budget = self.budget.lock().unwrap();
        if budget.received >= MAX_DATAGRAMS {
            bail!("LAN discovery datagram limit reached");
        }
        budget.received += 1;
        if let Some((_, addr)) = packet {
            let count = budget.sources.entry(addr.ip()).or_default();
            if *count >= MAX_PER_SOURCE {
                throttled_log!(LOG_INTERVAL, warn, "LAN discovery source limit reached");
                return Ok(None);
            }
            *count += 1;
        }
        Ok(packet)
    }

    pub(super) fn submit(&self, peer: DiscoveryPeer) {
        if let Err(err) = self.tx.try_send(peer) {
            throttled_log!(LOG_INTERVAL, warn, "LAN discovery response dropped: {err}");
        }
    }
}

fn is_datagram_error(error: &io::Error) -> bool {
    #[cfg(windows)]
    if error.raw_os_error() == Some(winapi::shared::winerror::WSAEMSGSIZE as i32) {
        return true;
    }
    matches!(
        error.kind(),
        ErrorKind::ConnectionReset | ErrorKind::ConnectionRefused
    )
}

pub(super) fn valid_peer(peer: &PeerDiscovery) -> bool {
    let valid = crate::common::is_valid_untrusted_peer_id(&peer.id)
        && peer.hostname.len() <= MAX_NAME_BYTES
        && peer.username.len() <= MAX_NAME_BYTES
        && peer.platform.len() <= MAX_PLATFORM_BYTES
        && peer.mac.len() <= MAX_MAC_BYTES;
    if !valid {
        throttled_log!(LOG_INTERVAL, warn, "Invalid LAN discovery peer fields");
    }
    valid
}

pub(super) fn incremental_saves(peers: &[DiscoveryPeer]) -> bool {
    let incremental =
        peers.len() <= MAX_PEERS && peers.iter().all(|p| p.ip_mac.len() <= MAX_ADDRESSES);
    if !incremental {
        throttled_log!(LOG_INTERVAL, warn, "Oversized LAN cache retained");
    }
    incremental
}

pub(super) fn merge(
    peer: DiscoveryPeer,
    previous: Option<DiscoveryPeer>,
    saved: usize,
) -> Option<DiscoveryPeer> {
    // Cached peers start offline, so only merge replies from this scan.
    let mut addresses = match previous {
        Some(p) if p.online => p.ip_mac,
        None if saved >= MAX_PEERS => {
            throttled_log!(LOG_INTERVAL, warn, "LAN discovery device limit reached");
            return None;
        }
        _ => HashMap::new(),
    };
    for (ip, mac) in peer.ip_mac {
        if mac.is_empty() || addresses.get(&ip) == Some(&mac) {
            continue;
        }
        let Ok(parsed) = mac.parse::<wol::MacAddr>() else {
            log::trace!("Ignoring invalid LAN discovery MAC address");
            continue;
        };
        addresses.retain(|_, old| old.parse().ok() != Some(parsed));
        if !addresses.contains_key(&ip) && addresses.len() >= MAX_ADDRESSES {
            throttled_log!(LOG_INTERVAL, warn, "LAN discovery address limit reached");
            continue;
        }
        addresses.insert(ip, mac);
    }
    Some(DiscoveryPeer {
        ip_mac: addresses,
        ..peer
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn full_cache_only_refreshes_existing_peers() {
        let peer = DiscoveryPeer {
            id: "123456".into(),
            online: true,
            ip_mac: HashMap::from([("192.0.2.2".into(), "02:00:00:00:00:02".into())]),
            ..Default::default()
        };
        assert!(merge(peer.clone(), None, MAX_PEERS).is_none());
        let old = DiscoveryPeer {
            id: peer.id.clone(),
            ip_mac: HashMap::from([("192.0.2.1".into(), "02:00:00:00:00:01".into())]),
            ..Default::default()
        };
        let saved = merge(peer.clone(), Some(old), MAX_PEERS).unwrap();
        assert!(saved.online);
        assert_eq!(saved.ip_mac, peer.ip_mac);
    }
}
