// Prints the IPv4 networks `default_net::get_interfaces()` reports on this machine (what the PR's
// subnet check reads), then the PR's decision for each source address given on the command line.
use std::net::{IpAddr, Ipv4Addr};

// Copied from src/lan.rs at f4499321.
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
    interfaces()
        .into_iter()
        .flat_map(|iface| iface.ipv4)
        .any(|net| {
            let mask = u32::from(net.netmask);
            mask != 0 && (u32::from(ip) & mask) == (u32::from(net.addr) & mask)
        })
}

fn main() {
    let ifaces = default_net::get_interfaces();
    for i in &ifaces {
        for n in &i.ipv4 {
            println!("iface {:<8} {:>15}/{:<2} netmask {}", i.name, n.addr, n.prefix_len, n.netmask);
        }
    }
    for a in std::env::args().skip(1) {
        let ip: Ipv4Addr = a.parse().expect("IPv4 address");
        let ok = is_local_ping(IpAddr::V4(ip), default_net::get_interfaces);
        println!("decision {} -> {}", ip, if ok { "answer" } else { "drop" });
    }
}
