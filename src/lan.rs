#[cfg(not(target_os = "ios"))]
use hbb_common::whoami;
use hbb_common::{
    allow_err,
    anyhow::bail,
    config::Config,
    config::{self, RENDEZVOUS_PORT},
    log,
    protobuf::Message as _,
    rendezvous_proto::*,
    tokio::{
        self,
        sync::mpsc::{channel, Receiver},
        time::Instant,
    },
    ResultType,
};

use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr, SocketAddr, ToSocketAddrs, UdpSocket},
    sync::Arc,
};

mod discovery;

type Message = RendezvousMessage;

#[cfg(not(target_os = "ios"))]
pub(super) fn start_listening() -> ResultType<()> {
    let addr = SocketAddr::from(([0, 0, 0, 0], get_broadcast_port()));
    let socket = std::net::UdpSocket::bind(addr)?;
    socket.set_read_timeout(Some(std::time::Duration::from_millis(1000)))?;
    log::info!("lan discovery listener started");
    loop {
        let mut buf = [0; 2048];
        if let Ok((len, addr)) = socket.recv_from(&mut buf) {
            if let Ok(msg_in) = Message::parse_from_bytes(&buf[0..len]) {
                match msg_in.union {
                    Some(rendezvous_message::Union::PeerDiscovery(p)) => {
                        if p.cmd == "ping"
                            && config::option2bool(
                                "enable-lan-discovery",
                                &Config::get_option("enable-lan-discovery"),
                            )
                            && is_local_ping(addr.ip(), default_net::get_interfaces)
                        {
                            let id = Config::get_id();
                            if p.id == id {
                                continue;
                            }
                            if let Some(self_addr) = get_ipaddr_by_peer(&addr) {
                                let mut msg_out = Message::new();
                                let mut hostname = crate::whoami_hostname();
                                // The default hostname is "localhost" which is a bit confusing
                                if hostname == "localhost" {
                                    hostname = "unknown".to_owned();
                                }
                                let peer = PeerDiscovery {
                                    cmd: "pong".to_owned(),
                                    mac: get_mac(&self_addr),
                                    id,
                                    hostname,
                                    username: crate::platform::get_active_username(),
                                    platform: whoami::platform().to_string(),
                                    ..Default::default()
                                };
                                msg_out.set_peer_discovery(peer);
                                socket.send_to(&msg_out.write_to_bytes()?, addr).ok();
                            }
                        }
                    }
                    _ => {}
                }
            }
        }
    }
}

#[cfg(any(not(target_os = "ios"), test))]
fn is_local_ping(ip: IpAddr, interfaces: impl FnOnce() -> Vec<default_net::Interface>) -> bool {
    let IpAddr::V4(ip) = ip else {
        return false;
    };
    if ip.is_private()
        || ip.is_link_local()
        || ip.is_loopback()
        || matches!(ip.octets(), [100, 64..=127, ..])
    {
        return true;
    }

    // LANs can use public addresses (#4663). A missing netmask would match every sender.
    interfaces()
        .into_iter()
        .flat_map(|iface| iface.ipv4)
        .any(|net| {
            let mask = u32::from(net.netmask);
            mask != 0 && (u32::from(ip) & mask) == (u32::from(net.addr) & mask)
        })
}

#[tokio::main(flavor = "current_thread")]
pub async fn discover() -> ResultType<()> {
    let sockets = create_broadcast_sockets();
    let peers = config::LanPeers::load().peers;
    send_query(&sockets)?;
    let deadline = Instant::now() + discovery::SCAN_DURATION;
    let rx = spawn_wait_responses(sockets, deadline);
    handle_received_peers(rx, deadline, peers).await?;

    log::info!("discover ping done");
    Ok(())
}

pub fn send_wol(id: String) {
    let interfaces = default_net::get_interfaces();
    for peer in &config::LanPeers::load().peers {
        if peer.id == id {
            for (_, mac) in peer.ip_mac.iter() {
                if let Ok(mac_addr) = mac.parse() {
                    for interface in &interfaces {
                        for ipv4 in &interface.ipv4 {
                            // remove below mask check to avoid unexpected bug
                            // if (u32::from(ipv4.addr) & u32::from(ipv4.netmask)) == (u32::from(peer_ip) & u32::from(ipv4.netmask))
                            log::info!("Send wol to {mac_addr} of {}", ipv4.addr);
                            allow_err!(wol::send_wol(mac_addr, None, Some(IpAddr::V4(ipv4.addr))));
                        }
                    }
                }
            }
            break;
        }
    }
}

#[inline]
fn get_broadcast_port() -> u16 {
    (RENDEZVOUS_PORT + 3) as _
}

#[cfg(not(target_os = "ios"))]
fn get_mac(ip: &IpAddr) -> String {
    get_mac_by_ip(ip).unwrap_or_default()
}

#[cfg(not(target_os = "ios"))]
fn get_mac_by_ip(ip: &IpAddr) -> ResultType<String> {
    for interface in default_net::get_interfaces() {
        match ip {
            IpAddr::V4(local_ipv4) => {
                if interface.ipv4.iter().any(|x| x.addr == *local_ipv4) {
                    if let Some(mac_addr) = interface.mac_addr {
                        return Ok(mac_addr.address());
                    }
                }
            }
            IpAddr::V6(local_ipv6) => {
                if interface.ipv6.iter().any(|x| x.addr == *local_ipv6) {
                    if let Some(mac_addr) = interface.mac_addr {
                        return Ok(mac_addr.address());
                    }
                }
            }
        }
    }
    bail!("No interface found for ip: {:?}", ip);
}

// Mainly from https://github.com/shellrow/default-net/blob/cf7ca24e7e6e8e566ed32346c9cfddab3f47e2d6/src/interface/shared.rs#L4
fn get_ipaddr_by_peer<A: ToSocketAddrs>(peer: A) -> Option<IpAddr> {
    let socket = match UdpSocket::bind("0.0.0.0:0") {
        Ok(s) => s,
        Err(_) => return None,
    };

    match socket.connect(peer) {
        Ok(()) => (),
        Err(_) => return None,
    };

    match socket.local_addr() {
        Ok(addr) => return Some(addr.ip()),
        Err(_) => return None,
    };
}

#[derive(Default)]
struct BroadcastSockets {
    sockets: Vec<UdpSocket>,
    local_macs: HashMap<IpAddr, String>,
}

fn create_broadcast_sockets() -> BroadcastSockets {
    let mut broadcast = BroadcastSockets::default();
    let mut ipv4s = Vec::new();
    // TODO: maybe we should use a better way to get ipv4 addresses.
    // But currently, it's ok to use `[Ipv4Addr::UNSPECIFIED]` for discovery.
    // `default_net::get_interfaces()` causes undefined symbols error when `flutter build` on iOS simulator x86_64
    #[cfg(not(any(target_os = "ios")))]
    for interface in default_net::get_interfaces() {
        for ipv4 in &interface.ipv4 {
            ipv4s.push(ipv4.addr.clone());
            if let Some(mac) = interface.mac_addr {
                broadcast
                    .local_macs
                    .entry(IpAddr::V4(ipv4.addr))
                    .or_insert_with(|| mac.address());
            }
        }
    }
    ipv4s.push(Ipv4Addr::UNSPECIFIED); // for robustness
    for v4_addr in ipv4s {
        // removing v4_addr.is_private() check, https://github.com/rustdesk/rustdesk/issues/4663
        if let Ok(s) = UdpSocket::bind(SocketAddr::from((v4_addr, 0))) {
            if s.set_broadcast(true).is_ok() {
                broadcast.sockets.push(s);
            }
        }
    }
    broadcast
}

fn send_query(broadcast: &BroadcastSockets) -> ResultType<()> {
    if broadcast.sockets.is_empty() {
        bail!("Found no bindable ipv4 addresses");
    }

    let mut msg_out = Message::new();
    // We may not be able to get the mac address on mobile platforms.
    // So we need to use the id to avoid discovering ourselves.
    #[cfg(any(target_os = "android", target_os = "ios"))]
    let id = crate::ui_interface::get_id();
    // `crate::ui_interface::get_id()` will cause error:
    // `get_id()` uses async code with `current_thread`, which is not allowed in this context.
    //
    // No need to get id for desktop platforms.
    // We can use the mac address to identify the device.
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    let id = "".to_owned();
    let peer = PeerDiscovery {
        cmd: "ping".to_owned(),
        id,
        ..Default::default()
    };
    msg_out.set_peer_discovery(peer);
    let out = msg_out.write_to_bytes()?;
    let maddr = SocketAddr::from(([255, 255, 255, 255], get_broadcast_port()));
    for socket in &broadcast.sockets {
        allow_err!(socket.send_to(&out, maddr));
    }
    log::info!("discover ping sent");
    Ok(())
}

fn wait_response(
    socket: UdpSocket,
    timeout: Option<std::time::Duration>,
    scan: Arc<discovery::Scan>,
) -> ResultType<()> {
    let local_ip = socket
        .local_addr()
        .ok()
        .map(|addr| addr.ip())
        .filter(|ip| !ip.is_unspecified());

    socket.set_read_timeout(timeout)?;
    while scan.is_open() {
        let mut buf = [0; 2048];
        if let Some((len, addr)) = scan.accept(socket.recv_from(&mut buf))? {
            if let Ok(msg_in) = Message::parse_from_bytes(&buf[0..len]) {
                match msg_in.union {
                    Some(rendezvous_message::Union::PeerDiscovery(p)) => {
                        if p.cmd == "pong" {
                            if !discovery::valid_peer(&p) {
                                continue;
                            }

                            let local_mac = local_ip
                                .or_else(|| get_ipaddr_by_peer(&addr))
                                .and_then(|ip| scan.local_macs.get(&ip));
                            if p.mac.is_empty() || local_mac != Some(&p.mac) {
                                scan.submit(config::DiscoveryPeer {
                                    id: p.id.clone(),
                                    ip_mac: HashMap::from([(addr.ip().to_string(), p.mac.clone())]),
                                    username: p.username.clone(),
                                    hostname: p.hostname.clone(),
                                    platform: p.platform.clone(),
                                    online: true,
                                });
                            }
                        }
                    }
                    _ => {}
                }
            }
        }
    }
    Ok(())
}

fn spawn_wait_responses(
    broadcast: BroadcastSockets,
    deadline: Instant,
) -> Receiver<config::DiscoveryPeer> {
    let (tx, rx) = channel(discovery::MAX_PEERS);
    let tx = Arc::new(discovery::Scan::new(deadline, tx, broadcast.local_macs));
    for socket in broadcast.sockets {
        let tx_clone = tx.clone();
        std::thread::spawn(move || {
            allow_err!(wait_response(
                socket,
                Some(std::time::Duration::from_millis(10)),
                tx_clone
            ));
        });
    }
    rx
}

async fn handle_received_peers(
    mut rx: Receiver<config::DiscoveryPeer>,
    deadline: Instant,
    cached: Vec<config::DiscoveryPeer>,
) -> ResultType<()> {
    let mut peers = cached;
    peers.iter_mut().for_each(|peer| {
        peer.online = false;
    });

    let incremental = discovery::incremental_saves(&peers);
    let mut last_write_time: Option<Instant> = None;
    loop {
        tokio::select! {
            _ = tokio::time::sleep_until(deadline) => break,
            data = rx.recv() => match data {
                Some(peer) if Instant::now() < deadline => {
                    let previous = peers.iter().position(|p| p.is_same_peer(&peer))
                        .or_else(|| peers.iter().position(|p| p.id == peer.id))
                        .map(|i| peers.remove(i));
                    let Some(peer) = discovery::merge(peer, previous, peers.len()) else {
                        continue;
                    };
                    peers.insert(0, peer);
                    if incremental && last_write_time.map(|t| t.elapsed().as_millis() > 300).unwrap_or(true) {
                        config::LanPeers::store(&peers);
                        #[cfg(feature = "flutter")]
                        crate::flutter_ffi::main_load_lan_peers();
                        last_write_time = Some(Instant::now());
                    }
                }
                _ => {
                    break
                }
            }
        }
    }

    config::LanPeers::store(&peers);
    #[cfg(feature = "flutter")]
    crate::flutter_ffi::main_load_lan_peers();
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::is_local_ping;
    use default_net::{ip::Ipv4Net, Interface};

    #[test]
    fn rejects_routed_public_ping() {
        let mut iface = Interface::dummy();
        iface.ipv4.push(Ipv4Net::new([10, 77, 1, 10].into(), 24));
        assert!(!is_local_ping([198, 51, 100, 20].into(), || vec![iface]));
    }

    #[test]
    fn accepts_public_ping_on_same_subnet() {
        let mut iface = Interface::dummy();
        iface.ipv4.push(Ipv4Net::new([203, 0, 113, 10].into(), 24));
        assert!(is_local_ping([203, 0, 113, 20].into(), || vec![iface]));
    }

    #[test]
    fn accepts_local_ranges_without_a_matching_subnet() {
        for ip in [
            [10, 77, 2, 20],
            [172, 16, 0, 1],
            [192, 168, 0, 1],
            [169, 254, 1, 2],
            [100, 64, 0, 1],
            [127, 0, 0, 1],
        ] {
            assert!(is_local_ping(ip.into(), Vec::new), "{ip:?}");
        }
    }
}
