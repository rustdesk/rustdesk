//! Which registration datagrams go sealed, and which received ones are acted on.
//!
//! A socket starts out probing: a round sends a hello alone, and the registration follows its
//! welcome. A hello waits a tick, about a second, for its welcome: it is no registration, to wait a
//! registration's timeout or to count as one that failed. Two unanswered in a row and the server is
//! taken for one without the seal: registrations go plaintext, the fourth takes a hello, and from
//! then on every 64th, about every 16 minutes, to notice an upgrade. An unanswered round says
//! nothing about the seal, so it brings the next hello within four rounds again: a socket that fell
//! back during an outage seals again soon after its server is back, and one that nothing answers
//! keeps trying. Once the server answers in plaintext, the key is kept until a welcome under it, so
//! a restart under it falls back at once, its first registration taking a hello. A sealed datagram
//! that opens, a welcome that comes after the fallback among them, makes the socket sealed, where
//! nothing goes plaintext and a plaintext answer to a registration is dropped as forged. So is a
//! plaintext push while probing: no registration has gone out for a server to send it after, unless
//! the key was saved on a running socket, which misses the pushes that come while it probes. A
//! missed answer while sealed is retried both under the session and with a hello, since a server
//! restart retires every session; the session stays for pushes until a welcome replaces it. Such a
//! socket never falls back: its server seals. Only a new socket, which may reach another server, or
//! a changed key probes afresh. A server past its hello budget answers with a cookie: the hello
//! goes again with it, one sent alone waiting its tick from then. Anyone who saw the hello can
//! forge one, so a cookie seals nothing.

use super::{Sink, TargetAddr};
use hbb_common::{
    anyhow::bail,
    bytes::BytesMut,
    config::{Config, Status, RS_PUB_KEY},
    protobuf::Message as _,
    rendezvous_proto::{rendezvous_message, RendezvousMessage},
    sodiumoxide::crypto::sign,
    tokio,
    udp::FramedSocket,
    udp_seal::{self, ClientSeal, OneShot},
    ResultType,
};
use std::future::Future;

const PROBE_TRIES: u8 = 2;
const PROBE_EVERY: u8 = 64;
/// How long a hello sent alone waits for its welcome, in milliseconds: a tick of the register
/// loop, short of the timer's slack.
pub(super) const HELLO_TIMEOUT: i64 = 800;
/// The `Status` entry naming the key whose server answered in plaintext but not the hellos.
const UNANSWERED: &str = "udp-seal-unanswered";

tokio::task_local! {
    // The session a sealed push came under, for the task that answers it.
    static ONE_SHOT: Option<OneShot>;
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Mode {
    Probing(u8),
    Fallback(u8),
    Sealed,
    Resealing,
}

impl Mode {
    /// A missed answer is no sign the server stopped sealing.
    fn seals(self) -> bool {
        matches!(self, Mode::Sealed | Mode::Resealing)
    }
}

pub(super) struct SealState {
    key: String,
    seal: Option<ClientSeal>,
    mode: Mode,
}

/// Whether, when this device last tried, the server under `key` answered in plaintext but not its
/// hellos.
pub(super) fn kept_unanswered(key: &str) -> bool {
    !key.is_empty() && Status::get(UNANSWERED) == key
}

/// The device's signing key; the server has its public half from RegisterPk.
pub(super) fn device_key() -> Option<sign::SecretKey> {
    sign::SecretKey::from_slice(&Config::get_key_pair().0)
}

impl SealState {
    /// Without a key for this server nothing is sealed and every path runs as before, `device`
    /// not called. The public server's key stands in for an empty setting, and it is no key for
    /// any other server. `unanswered` says the server under this key answered in plaintext but not
    /// the hellos when last tried: the socket then starts fallen back, and its first round probes.
    pub(super) fn new(
        key: &str,
        public_server: bool,
        unanswered: bool,
        device: impl FnOnce() -> Option<sign::SecretKey>,
    ) -> Self {
        let server = if key == RS_PUB_KEY && !public_server {
            None
        } else {
            crate::common::get_rs_pk(key)
        };
        let seal = server.and_then(|pk| ClientSeal::new(&pk, device()));
        let mode = match seal {
            // on_round moves the count on before the first round goes, to the round that probes.
            Some(_) if unanswered => Mode::Fallback(PROBE_EVERY - 2),
            _ => Mode::Probing(0),
        };
        Self {
            key: key.to_owned(),
            seal,
            mode,
        }
    }

    /// The key as it is set now: saving or changing one restarts no mediator, so each round
    /// looks, and starts over under a key that changed.
    pub(super) async fn refresh(&mut self) {
        let key = crate::get_key(true).await;
        self.on_key(&key, crate::using_public_server(), device_key);
    }

    fn on_key(
        &mut self,
        key: &str,
        public_server: bool,
        device: impl FnOnce() -> Option<sign::SecretKey>,
    ) {
        if self.key != key {
            *self = Self::new(key, public_server, false, device);
        }
    }

    /// Whether hellos under this key go unanswered, or `None` while that is not settled.
    fn unanswered(&self) -> Option<bool> {
        match self.mode {
            Mode::Probing(_) => None,
            Mode::Fallback(_) => Some(true),
            Mode::Sealed | Mode::Resealing => Some(false),
        }
    }

    /// Keeps for the next start whether hellos under this key go unanswered. Called on what the
    /// server sends, so hellos that nothing answered, as with no network, keep nothing.
    pub(super) fn remember(&self) {
        let Some(unanswered) = self.unanswered() else {
            return;
        };
        if unanswered != kept_unanswered(&self.key) {
            let key = if unanswered {
                self.key.clone()
            } else {
                String::new()
            };
            Status::set(UNANSWERED, key);
        }
    }

    /// Before a register round sends; `timed_out` is whether the previous one went unanswered.
    pub(super) fn on_round(&mut self, timed_out: bool) {
        if self.seal.is_none() {
            return;
        }
        let mode = match self.mode {
            Mode::Probing(n) if timed_out && n + 1 >= PROBE_TRIES => {
                Mode::Fallback(PROBE_EVERY - 4)
            }
            Mode::Probing(n) if timed_out => Mode::Probing(n + 1),
            Mode::Sealed if timed_out => Mode::Resealing,
            Mode::Fallback(r) if timed_out => {
                Mode::Fallback(((r + 1) % PROBE_EVERY).max(PROBE_EVERY - 4))
            }
            Mode::Fallback(r) => Mode::Fallback((r + 1) % PROBE_EVERY),
            mode => mode,
        };
        self.mode = mode;
    }

    /// A new socket may be a new path, so one that sealed is probed again. One that had not
    /// keeps its count: a rebind every minute would otherwise keep it probing for good.
    pub(super) fn on_rebind(&mut self) {
        if let Some(seal) = self.seal.as_mut() {
            seal.reset();
        }
        if self.mode.seals() {
            self.mode = Mode::Probing(0);
        }
    }

    /// Whether a round on this socket is a hello alone: once one is out, its welcome is what the
    /// socket waits for, and no registration.
    pub(super) fn awaits_welcome(&self) -> bool {
        let sealed = !matches!(self.mode, Mode::Fallback(_));
        self.seal
            .as_ref()
            .is_some_and(|seal| sealed && !seal.has_session())
    }

    /// The round's datagram on a socket with no session yet: a hello alone, so that nothing a
    /// registration does on its way out is done for one. The registration follows the welcome.
    pub(super) fn opening_hello(&mut self) -> Option<Vec<u8>> {
        let sealed = !matches!(self.mode, Mode::Fallback(_));
        let seal = self.seal.as_mut().filter(|s| sealed && !s.has_session())?;
        seal.hello(&[])
    }

    pub(super) fn round_sink<'a>(
        &'a mut self,
        socket: &'a mut FramedSocket,
        addr: &'a TargetAddr<'a>,
    ) -> Sink<'a> {
        let sealed = !matches!(self.mode, Mode::Fallback(_));
        match self.seal.as_mut() {
            Some(seal) if sealed => Sink::Sealed(socket, addr, seal, self.mode == Mode::Resealing),
            Some(seal) if self.mode == Mode::Fallback(PROBE_EVERY - 1) => {
                Sink::Probe(socket, addr, seal)
            }
            _ => Sink::Framed(socket, addr),
        }
    }

    /// A reply goes the way the datagram it answers came.
    pub(super) fn reply_sink<'a>(
        &'a mut self,
        socket: &'a mut FramedSocket,
        addr: &'a TargetAddr<'a>,
        sealed: bool,
    ) -> Sink<'a> {
        match self.seal.as_mut() {
            Some(seal) if sealed => Sink::Sealed(socket, addr, seal, false),
            _ => Sink::Framed(socket, addr),
        }
    }

    /// The bytes to parse and whether they came sealed, or `None` to drop the datagram.
    pub(super) fn open(&mut self, bytes: BytesMut) -> Option<(BytesMut, bool)> {
        let seal = match self.seal.as_mut() {
            Some(seal) if udp_seal::is_sealed(&bytes) => seal,
            _ => return Some((bytes, false)),
        };
        let payload = seal.open(&bytes)?;
        self.mode = Mode::Sealed;
        Some((BytesMut::from(&payload[..]), true))
    }

    /// `None` unless `bytes` was a cookie reply; one to the latest hello sends that hello again with
    /// it, once, and says so.
    pub(super) async fn on_cookie(
        &mut self,
        bytes: &[u8],
        socket: &mut FramedSocket,
        addr: &TargetAddr<'_>,
    ) -> ResultType<Option<bool>> {
        let Some(seal) = self.seal.as_mut().filter(|_| udp_seal::is_cookie(bytes)) else {
            return Ok(None);
        };
        let Some(again) = seal.on_cookie(bytes) else {
            return Ok(Some(false));
        };
        socket.send_bytes(again.into(), addr.to_owned()).await?;
        Ok(Some(true))
    }

    /// Whether to act on a parsed message. Unless the socket fell back, every registration went
    /// sealed, so a plaintext answer to one is forged; so is a plaintext push while probing, and
    /// once sealed one from a server that seals every push.
    pub(super) fn on_message(
        &mut self,
        sealed: bool,
        msg: &Option<rendezvous_message::Union>,
    ) -> bool {
        if sealed {
            return true;
        }
        let Some(seal) = self.seal.as_ref() else {
            return true;
        };
        match (self.mode, msg) {
            (Mode::Fallback(_), _) => true,
            (
                _,
                Some(rendezvous_message::Union::RegisterPeerResponse(_))
                | Some(rendezvous_message::Union::RegisterPkResponse(_)),
            ) => false,
            (Mode::Probing(_), _) => false,
            (Mode::Sealed | Mode::Resealing, _) => !seal.pushes_sealed(),
        }
    }
}

/// The datagram a registration goes out as: data under the session, where it carries the
/// device's proof until the server holds it, or with no session yet an empty hello, the
/// registration following its welcome.
/// `hello` asks for one even under a session, as after a missed answer. A RegisterPk with a key
/// other than the one proofs are signed by means the key pair changed: `device` loads the new
/// one, and is called for nothing else.
fn seal_message(
    seal: &mut ClientSeal,
    msg: &RendezvousMessage,
    hello: bool,
    device: impl Fn() -> Option<sign::SecretKey>,
) -> ResultType<Vec<u8>> {
    let pk = &msg.register_pk().pk;
    if !pk.is_empty() && !seal.signs_as(pk) {
        seal.set_device(device().filter(|sk| sk.0[32..] == pk[..]));
    }
    let sealed = if hello || !seal.has_session() {
        seal.hello(&[])
    } else {
        seal.seal(&msg.write_to_bytes()?)
    };
    match sealed {
        Some(bytes) => Ok(bytes),
        None => bail!("failed to seal a datagram to the rendezvous server"),
    }
}

/// The datagrams a round's registration goes out as: under the session, and with `rehello` a
/// hello too, which a server that restarted needs and one that only lost an answer does not.
pub(super) fn seal_round(
    seal: &mut ClientSeal,
    msg: &RendezvousMessage,
    rehello: bool,
    device: impl Fn() -> Option<sign::SecretKey>,
) -> ResultType<Vec<Vec<u8>>> {
    let mut datagrams = vec![seal_message(seal, msg, false, &device)?];
    if rehello && !udp_seal::is_hello(&datagrams[0]) {
        datagrams.push(seal_message(seal, msg, true, &device)?);
    }
    Ok(datagrams)
}

/// The hello a fallen-back socket sends beside a plaintext registration, so the round is
/// answered whether or not the server seals by now.
pub(super) fn probe(seal: &mut ClientSeal) -> ResultType<Vec<u8>> {
    match seal.hello(&[]) {
        Some(bytes) => Ok(bytes),
        None => bail!("failed to seal a datagram to the rendezvous server"),
    }
}

/// Runs the answer to a push with the session the push came under, if it came sealed: what the
/// answer sends from another socket goes under that session, whatever has become of the
/// registration's socket by then.
pub(super) fn answering<F: Future>(sink: &Sink<'_>, answer: F) -> impl Future<Output = F::Output> {
    let one_shot = match sink {
        Sink::Sealed(_, _, seal, _) => seal.one_shot(),
        _ => None,
    };
    ONE_SHOT.scope(one_shot, answer)
}

/// A one-off datagram, the PunchHoleSent of a UDP punch, goes sealed where the PunchHole it
/// answers came sealed, and never in plaintext then. Any other goes as before: an older server
/// would drop a sealed one, and the punch with it.
pub(super) fn seal_one_shot(data: Vec<u8>) -> ResultType<Vec<u8>> {
    let Some(one_shot) = ONE_SHOT.try_with(Clone::clone).ok().flatten() else {
        return Ok(data);
    };
    match one_shot.seal(&data) {
        Some(sealed) => Ok(sealed),
        None => bail!("failed to seal a datagram to the rendezvous server"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::{
        rendezvous_proto::{RegisterPeer, RegisterPk},
        tokio,
        udp_seal::{Reply, ServerKey, CAP_PUSHES_SEALED},
    };

    fn state() -> (SealState, ServerKey) {
        let (pk, sk) = sign::gen_keypair();
        let device = || Some(sign::gen_keypair().1);
        (
            SealState::new(&crate::encode64(pk.0), false, false, device),
            ServerKey::new(&sk, [1u8; 32]).unwrap(),
        )
    }

    fn welcomed(state: &mut SealState, server: &ServerKey, caps: u8) {
        let hello = state.seal.as_mut().unwrap().seal(b"").unwrap();
        let (_, mut reply) = server.open(&hello, || 1).unwrap();
        let welcome = server.seal(&mut reply, caps, b"", || 0).unwrap();
        assert!(state.open(BytesMut::from(&welcome[..])).unwrap().1);
    }

    async fn rounds(state: &mut SealState, timeouts: &[bool]) -> Vec<bool> {
        let mut socket = FramedSocket::new("127.0.0.1:0").await.unwrap();
        let addr = TargetAddr::Ip("127.0.0.1:9".parse().unwrap());
        let mut sealed = Vec::new();
        for &timed_out in timeouts {
            state.on_round(timed_out);
            sealed.push(matches!(
                state.round_sink(&mut socket, &addr),
                Sink::Sealed(..) | Sink::Probe(..)
            ));
        }
        sealed
    }

    fn message(set: impl FnOnce(&mut RendezvousMessage)) -> RendezvousMessage {
        let mut msg = RendezvousMessage::new();
        set(&mut msg);
        msg
    }

    #[tokio::test]
    async fn two_unanswered_hellos_fall_back_to_probing_the_fourth_then_every_64th_round() {
        let (mut state, _) = state();
        let mut timeouts = vec![false, true, true];
        timeouts.resize(131, false);
        let probed: Vec<usize> = rounds(&mut state, &timeouts)
            .await
            .iter()
            .enumerate()
            .filter_map(|(i, &sealed)| sealed.then_some(i))
            .collect();
        assert_eq!(probed, [0, 1, 5, 69]);
    }

    #[tokio::test]
    async fn without_a_key_for_this_server_nothing_is_sealed() {
        for key in ["", RS_PUB_KEY] {
            let mut state = SealState::new(key, false, false, || panic!("no key to prove to"));
            assert_eq!(rounds(&mut state, &[false, true, true]).await, [false; 3]);
            let bytes = BytesMut::from(&udp_seal::MAGIC[..]);
            assert_eq!(state.open(bytes.clone()), Some((bytes, false)));
        }
        let mut public = SealState::new(RS_PUB_KEY, true, false, || None);
        assert_eq!(rounds(&mut public, &[false]).await, [true]);
    }

    #[test]
    fn once_sealed_plaintext_answers_are_dropped_and_pushes_follow_the_server() {
        for caps in [0, CAP_PUSHES_SEALED] {
            let (mut state, server) = state();
            let answer = Some(rendezvous_message::Union::RegisterPkResponse(
                Default::default(),
            ));
            let push = Some(rendezvous_message::Union::PunchHole(Default::default()));
            welcomed(&mut state, &server, caps);
            assert!(state.on_message(true, &answer));
            assert!(!state.on_message(false, &answer));
            assert_eq!(state.on_message(false, &push), caps == 0);
        }
    }

    #[tokio::test]
    async fn while_probing_plaintext_answers_are_forged_but_fallback_takes_them() {
        let (mut state, _) = state();
        let answer = Some(rendezvous_message::Union::RegisterPkResponse(
            Default::default(),
        ));
        let push = Some(rendezvous_message::Union::PunchHole(Default::default()));
        assert!(!state.on_message(false, &answer));
        assert!(
            !state.on_message(false, &push),
            "nothing has registered this socket for a push yet"
        );
        rounds(&mut state, &[false, true, true]).await;
        assert!(
            state.on_message(false, &answer) && state.on_message(false, &push),
            "an older server answers and pushes in plaintext"
        );
        let mut off = SealState::new("", false, false, || None);
        assert!(
            off.on_message(false, &answer) && off.on_message(false, &push),
            "without a key nothing changes"
        );
    }

    #[test]
    fn a_register_pk_with_a_new_device_key_proves_it_with_that_key() {
        let (pk, sk) = sign::gen_keypair();
        let server = ServerKey::new(&sk, [1u8; 32]).unwrap();
        let mut seal = ClientSeal::new(&pk, Some(sign::gen_keypair().1)).unwrap();
        let (new_pk, new_sk) = sign::gen_keypair();
        let register_peer = message(|m| m.set_register_peer(RegisterPeer::default()));
        let hello = seal_message(&mut seal, &register_peer, false, || unreachable!()).unwrap();
        let (_, mut reply) = server.open(&hello, || 1).unwrap();
        seal.open(&server.seal(&mut reply, 0, b"", || 0).unwrap())
            .unwrap();
        let register_pk = message(|m| {
            m.set_register_pk(RegisterPk {
                pk: new_pk.0.to_vec().into(),
                ..Default::default()
            })
        });
        let data = seal_message(&mut seal, &register_pk, false, || Some(new_sk.clone())).unwrap();
        let (opened, _) = server.open(&data, || unreachable!()).unwrap();
        assert!(opened.proven_by(new_pk.as_ref()));
    }

    async fn registration(state: &mut SealState, msg: &RendezvousMessage) -> Vec<Vec<u8>> {
        let mut socket = FramedSocket::new("127.0.0.1:0").await.unwrap();
        let server = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let addr = TargetAddr::Ip(server.local_addr().unwrap());
        state
            .round_sink(&mut socket, &addr)
            .send(msg)
            .await
            .unwrap();
        let mut buf = [0u8; 2048];
        let mut datagrams = Vec::new();
        let wait = std::time::Duration::from_millis(100);
        while let Ok(Ok(n)) = tokio::time::timeout(wait, server.recv(&mut buf)).await {
            datagrams.push(buf[..n].to_vec());
        }
        datagrams
    }

    #[tokio::test]
    async fn a_missed_answer_while_sealed_retries_under_the_session_and_with_a_hello() {
        let (mut state, server) = state();
        let register_peer = message(|m| m.set_register_peer(RegisterPeer::default()));
        let hello = registration(&mut state, &register_peer).await;
        let (_, mut reply) = server.open(&hello[0], || 1).unwrap();
        let welcome = server
            .seal(&mut reply, CAP_PUSHES_SEALED, b"", || 0)
            .unwrap();
        assert!(state.open(BytesMut::from(&welcome[..])).unwrap().1);
        assert_eq!(registration(&mut state, &register_peer).await.len(), 1);
        state.on_round(true);
        assert!(
            !state.awaits_welcome(),
            "a missed answer under a session is a registration that failed"
        );
        let retry = registration(&mut state, &register_peer).await;
        assert_eq!(retry.len(), 2);
        assert!(
            server.open(&retry[0], || 2).unwrap().0.pn.is_some(),
            "a server that only lost an answer takes it without the hello budget"
        );
        assert!(
            udp_seal::is_hello(&retry[1]),
            "a restarted one takes the hello"
        );
        let punch = Some(rendezvous_message::Union::PunchHole(Default::default()));
        assert!(
            !state.on_message(false, &punch),
            "a plaintext push is still forged"
        );
        let push = server.seal(&mut Reply::push(1), 0, b"", || 7).unwrap();
        assert!(
            state.open(BytesMut::from(&push[..])).is_some(),
            "a push under the session still opens"
        );
    }

    #[tokio::test]
    async fn a_cookie_sends_the_hello_again_and_the_probe_still_falls_back() {
        let (mut state, server) = state();
        let register_peer = message(|m| m.set_register_peer(RegisterPeer::default()));
        let hello = registration(&mut state, &register_peer).await;
        let reply = udp_seal::cookie_reply(&hello[0], [5u8; 16]).unwrap();
        let mut socket = FramedSocket::new("127.0.0.1:0").await.unwrap();
        let peer = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let addr = TargetAddr::Ip(peer.local_addr().unwrap());
        assert_eq!(
            state.on_cookie(&reply, &mut socket, &addr).await.unwrap(),
            Some(true)
        );
        let mut buf = [0u8; 2048];
        let wait = std::time::Duration::from_millis(500);
        let n = tokio::time::timeout(wait, peer.recv(&mut buf))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(udp_seal::hello_cookie(&buf[..n]), Some([5u8; 16]));
        assert!(server.open(&buf[..n], || 1).is_some());
        assert_eq!(
            rounds(&mut state, &[true, true]).await,
            [true, false],
            "anyone who saw the hello can send a cookie"
        );
    }

    #[tokio::test]
    async fn a_fallen_back_probe_registers_in_plaintext_beside_its_hello() {
        let (mut state, _) = state();
        rounds(&mut state, &[false, true, true, false, false, false]).await;
        let register_peer = message(|m| m.set_register_peer(RegisterPeer::default()));
        let probe = registration(&mut state, &register_peer).await;
        assert_eq!(probe.len(), 2);
        assert_eq!(
            probe[0],
            register_peer.write_to_bytes().unwrap(),
            "an older server answers it as any other round"
        );
        assert!(udp_seal::is_hello(&probe[1]));
    }

    #[tokio::test]
    async fn a_rebind_does_not_send_a_socket_that_never_sealed_back_to_probing() {
        let (mut state, _) = state();
        assert_eq!(rounds(&mut state, &[false, true]).await, [true, true]);
        state.on_rebind();
        assert_eq!(
            rounds(&mut state, &[true, false]).await,
            [false, false],
            "its two probes went unanswered already"
        );
        state.on_rebind();
        assert_eq!(rounds(&mut state, &[false]).await, [false]);
    }

    #[tokio::test]
    async fn a_socket_that_sealed_does_not_fall_back_until_it_rebinds() {
        let (mut state, server) = state();
        welcomed(&mut state, &server, 0);
        let answer = Some(rendezvous_message::Union::RegisterPkResponse(
            Default::default(),
        ));
        assert_eq!(rounds(&mut state, &[true; 6]).await, [true; 6]);
        assert!(
            !state.on_message(false, &answer),
            "its server seals, so a plaintext answer is forged"
        );
        state.on_rebind();
        assert_eq!(
            rounds(&mut state, &[false, true, true]).await,
            [true, true, false]
        );
        assert!(
            state.on_message(false, &answer),
            "a new socket may reach an older server"
        );
    }

    #[test]
    fn a_registration_never_rides_a_hello_and_goes_proven_under_the_session() {
        let (pk, sk) = sign::gen_keypair();
        let server = ServerKey::new(&sk, [1u8; 32]).unwrap();
        let (device_pk, device_sk) = sign::gen_keypair();
        let mut seal = ClientSeal::new(&pk, Some(device_sk)).unwrap();
        let register_peer = message(|m| m.set_register_peer(RegisterPeer::default()));
        let register_pk = message(|m| m.set_register_pk(RegisterPk::default()));
        let mut reply = None;
        for msg in [&register_peer, &register_pk] {
            let hello = seal_message(&mut seal, msg, false, || None).unwrap();
            let (opened, r) = server.open(&hello, || 1).unwrap();
            assert!(opened.pn.is_none() && opened.payload.is_empty());
            reply = Some(r);
        }
        let welcome = server.seal(&mut reply.unwrap(), 0, b"", || 0).unwrap();
        seal.open(&welcome).unwrap();
        for msg in [&register_peer, &register_pk] {
            let data = seal_message(&mut seal, msg, false, || None).unwrap();
            let (opened, _) = server.open(&data, || unreachable!()).unwrap();
            assert!(opened.proven_by(device_pk.as_ref()));
            assert_eq!(
                RendezvousMessage::parse_from_bytes(&opened.payload).unwrap(),
                *msg
            );
        }
    }

    #[tokio::test]
    async fn a_punch_reply_goes_under_the_session_its_punch_hole_came_under() {
        let data = b"\x0a\x00".to_vec();
        assert_eq!(
            seal_one_shot(data.clone()).unwrap(),
            data,
            "a punch hole that came over TCP"
        );
        let (mut state, server) = state();
        welcomed(&mut state, &server, 0);
        let mut socket = FramedSocket::new("127.0.0.1:0").await.unwrap();
        let addr = TargetAddr::Ip("127.0.0.1:9".parse().unwrap());
        let reply = |sink: Sink| answering(&sink, async { seal_one_shot(b"\x0a\x00".to_vec()) });
        let plain = reply(state.reply_sink(&mut socket, &addr, false));
        assert_eq!(plain.await.unwrap(), data);
        let sealed = reply(state.reply_sink(&mut socket, &addr, true));
        state.on_rebind();
        drop(state);
        let (opened, _) = server
            .open(&sealed.await.unwrap(), || unreachable!())
            .unwrap();
        assert_eq!(
            (opened.key_id, &opened.payload),
            (1, &data),
            "sealed though the registration's socket has gone since"
        );
    }

    #[tokio::test]
    async fn a_key_saved_or_changed_while_running_seals_from_the_next_round() {
        let register_peer = message(|m| m.set_register_peer(RegisterPeer::default()));
        let mut state = SealState::new(RS_PUB_KEY, false, false, || None);
        assert_eq!(rounds(&mut state, &[false]).await, [false]);
        for _ in 0..2 {
            let (pk, sk) = sign::gen_keypair();
            let server = ServerKey::new(&sk, [1u8; 32]).unwrap();
            state.on_key(&crate::encode64(pk.0), false, || None);
            let hello = registration(&mut state, &register_peer).await;
            assert!(server.open(&hello[0], || 1).is_some());
            welcomed(&mut state, &server, 0);
            state.on_key(&crate::encode64(pk.0), false, || panic!("the same key"));
            assert!(state.opening_hello().is_none(), "its session stays");
        }
    }

    #[tokio::test]
    async fn a_key_whose_hellos_went_unanswered_registers_at_once_beside_a_hello() {
        let (pk, sk) = sign::gen_keypair();
        let server = ServerKey::new(&sk, [1u8; 32]).unwrap();
        let mut state = SealState::new(&crate::encode64(pk.0), false, true, || None);
        state.on_round(false);
        assert!(state.opening_hello().is_none(), "it registers at once");
        let register_peer = message(|m| m.set_register_peer(RegisterPeer::default()));
        let first = registration(&mut state, &register_peer).await;
        assert_eq!(first.len(), 2);
        assert_eq!(first[0], register_peer.write_to_bytes().unwrap());
        let (_, mut reply) = server.open(&first[1], || 1).unwrap();
        let welcome = server.seal(&mut reply, 0, b"", || 0).unwrap();
        assert!(state.open(BytesMut::from(&welcome[..])).unwrap().1);
        assert_eq!(
            rounds(&mut state, &[false, true, true]).await,
            [true; 3],
            "a welcome seals it"
        );
    }

    #[tokio::test]
    async fn an_unanswered_round_while_fallen_back_brings_a_probe_within_four_rounds() {
        let (mut state, _) = state();
        let mut timeouts = vec![false, true, true];
        timeouts.resize(13, false);
        rounds(&mut state, &timeouts).await;
        assert_eq!(
            rounds(&mut state, &[true, false, false, false]).await,
            [false, false, false, true],
            "a socket that fell back during an outage probes soon after its server answers"
        );
        assert_eq!(
            rounds(&mut state, &[true, false, false, false]).await,
            [false, false, false, true],
            "so does one whose probe went unanswered"
        );
        assert_eq!(
            rounds(&mut state, &[true; 8]).await,
            [false, false, false, true, false, false, false, true],
            "one that nothing answers keeps probing"
        );
    }

    #[tokio::test]
    async fn a_fallback_is_kept_for_the_next_start_until_a_welcome() {
        let (mut state, server) = state();
        assert_eq!(state.unanswered(), None, "probing settles nothing");
        rounds(&mut state, &[false, true, true]).await;
        assert_eq!(state.unanswered(), Some(true));
        welcomed(&mut state, &server, 0);
        assert_eq!(state.unanswered(), Some(false));
        let mut off = SealState::new("", false, false, || None);
        rounds(&mut off, &[false, true, true]).await;
        assert_eq!(off.unanswered(), None, "nothing is kept without a key");
    }

    #[tokio::test]
    async fn a_socket_with_no_session_opens_with_a_hello_alone() {
        let (mut state, server) = state();
        let hello = state.opening_hello().unwrap();
        assert!(server.open(&hello, || 1).unwrap().0.payload.is_empty());
        assert!(state.awaits_welcome(), "it waits for a welcome");
        welcomed(&mut state, &server, 0);
        assert!(state.opening_hello().is_none());
        assert!(!state.awaits_welcome());
        state.on_rebind();
        assert!(state.opening_hello().is_some());
        rounds(&mut state, &[true, true]).await;
        assert!(state.opening_hello().is_none(), "it fell back");
        assert!(!state.awaits_welcome(), "a registration waits its timeout");
        let mut off = SealState::new(RS_PUB_KEY, false, false, || None);
        assert!(off.opening_hello().is_none());
        assert!(!off.awaits_welcome());
    }
}
