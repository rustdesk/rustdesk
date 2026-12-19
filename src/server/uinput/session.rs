use crate::ipc::{self, Data};
use dbus::{
    blocking::{
        stdintf::org_freedesktop_dbus::{Properties, PropertiesPropertiesChanged},
        Connection as Bus,
    },
    message::{MessageType, SignalArgs},
    Message, Path,
};
use hbb_common::{
    anyhow::ensure,
    bail, log,
    tokio::{self, sync::watch},
    ResultType,
};
use std::{
    future::Future,
    sync::{Arc, Weak},
    thread,
    time::Duration,
};

const LOGIN1: &str = "org.freedesktop.login1";
const MANAGER_PATH: &str = "/org/freedesktop/login1";
const SEAT_PATH: &str = "/org/freedesktop/login1/seat/seat0";
const SEAT_INTERFACE: &str = "org.freedesktop.login1.Seat";
const ACTIVE_SESSION: &str = "ActiveSession";
const BUS_DAEMON: &str = "org.freedesktop.DBus";
const BUS_TIMEOUT: Duration = Duration::from_secs(2);
const RETRY_DELAY: Duration = Duration::from_secs(1);

pub(crate) enum Seat {
    Unavailable,
    Changing,
    Seat0(String),
    Fallback(String),
}

impl Seat {
    pub(crate) fn session_id(&self) -> Option<&str> {
        match self {
            Self::Seat0(sid) | Self::Fallback(sid) if !sid.is_empty() => Some(sid),
            _ => None,
        }
    }
}

pub(crate) type SessionChanges = watch::Receiver<Seat>;

#[derive(Default)]
pub(crate) struct FallbackSeat(Weak<watch::Sender<Seat>>);

impl FallbackSeat {
    pub(crate) fn observe(&self, sid: &str) {
        if let Some(state) = self.0.upgrade() {
            state.send_if_modified(|seat| match seat {
                Seat::Fallback(previous) if previous != sid => {
                    sid.clone_into(previous);
                    true
                }
                _ => false,
            });
        }
    }
}

pub(crate) fn watch_seat() -> (FallbackSeat, SessionChanges) {
    let (state, changes) = watch::channel(Seat::Unavailable);
    let state = Arc::new(state);
    let fallback = FallbackSeat(Arc::downgrade(&state));
    if let Err(err) = thread::Builder::new()
        .name("uinput-seat".into())
        .spawn(move || monitor_seat(&state))
    {
        log::error!("Failed to start the uinput seat monitor: {err}");
    }
    (fallback, changes)
}

fn monitor_seat(state: &watch::Sender<Seat>) {
    while !state.is_closed() {
        if let Err(err) = listen_for_seat_changes(state) {
            state.send_replace(Seat::Unavailable);
            hbb_common::throttled_log!(
                Duration::from_secs(30),
                warn,
                "uinput suspended until seat monitoring is re-established: {err}"
            );
            thread::sleep(RETRY_DELAY);
        }
    }
}

fn listen_for_seat_changes(state: &watch::Sender<Seat>) -> ResultType<()> {
    let bus = Bus::new_system()?;
    let daemon = bus.with_proxy(BUS_DAEMON, "/org/freedesktop/DBus", BUS_TIMEOUT);
    bus.add_match_no_cb(&format!(
        "type='signal',sender='{BUS_DAEMON}',interface='{BUS_DAEMON}',member='NameOwnerChanged',arg0='{LOGIN1}'"
    ))?;
    let (owner,): (String,) = daemon.method_call(BUS_DAEMON, "GetNameOwner", (LOGIN1,))?;
    bus.add_match_no_cb(&format!(
        "type='signal',sender='{owner}',path='{SEAT_PATH}',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',arg0='{SEAT_INTERFACE}'"
    ))?;
    bus.add_match_no_cb(&format!(
        "type='signal',sender='{owner}',path='{MANAGER_PATH}',interface='org.freedesktop.login1.Manager',arg0='seat0'"
    ))?;
    state.send_replace(current_seat(&bus, &owner)?);
    while !state.is_closed() {
        if let Some(msg) = bus.channel().blocking_pop_message(BUS_TIMEOUT)? {
            if seat_changed(&msg, &owner)? {
                // Revoke before asking logind which session is now active.
                state.send_replace(Seat::Changing);
                state.send_replace(current_seat(&bus, &owner)?);
            }
        }
    }
    Ok(())
}

fn seat_changed(msg: &Message, owner: &str) -> ResultType<bool> {
    if msg.msg_type() != MessageType::Signal {
        return Ok(false);
    }
    let sender = msg.sender();
    if sender.as_deref() == Some(BUS_DAEMON) {
        if msg.interface().as_deref() == Some(BUS_DAEMON)
            && msg.member().as_deref() == Some("NameOwnerChanged")
            && msg.get2::<&str, &str>() == (Some(LOGIN1), Some(owner))
        {
            bail!("logind owner changed");
        }
        return Ok(false);
    }
    // A directed signal can reach this connection without matching the bus subscription.
    if sender.as_deref() != Some(owner) {
        return Ok(false);
    }
    match msg.path().as_deref() {
        Some(SEAT_PATH) => Ok(
            PropertiesPropertiesChanged::from_message(msg).is_some_and(|p| {
                p.interface_name == SEAT_INTERFACE
                    && (p.changed_properties.contains_key(ACTIVE_SESSION)
                        || p.invalidated_properties
                            .iter()
                            .any(|name| name == ACTIVE_SESSION))
            }),
        ),
        Some(MANAGER_PATH) => Ok(msg.interface().as_deref()
            == Some("org.freedesktop.login1.Manager")
            && matches!(msg.member().as_deref(), Some("SeatNew" | "SeatRemoved"))
            && msg.get1::<&str>() == Some("seat0")),
        _ => Ok(false),
    }
}

fn current_seat(bus: &Bus, owner: &str) -> ResultType<Seat> {
    let seat = bus.with_proxy(owner, SEAT_PATH, BUS_TIMEOUT);
    match seat.get::<(String, Path<'static>)>(SEAT_INTERFACE, ACTIVE_SESSION) {
        Ok((sid, _)) if !sid.is_empty() => return Ok(Seat::Seat0(sid)),
        Ok(_) => {}
        Err(err)
            if matches!(
                err.name(),
                Some(
                    "org.freedesktop.DBus.Error.UnknownObject"
                        | "org.freedesktop.login1.NoSuchSeat"
                )
            ) => {}
        Err(err) => return Err(err.into()),
    }
    // Mirror the desktop service's graphical-session selection on machines without an active seat0.
    let sid = base::platform::linux::get_values_of_seat0_with_gdm_wayland(&[0]);
    Ok(Seat::Fallback(sid.into_iter().next().unwrap_or_default()))
}

pub(super) fn admission(changes: &mut SessionChanges) -> Option<SessionChanges> {
    let ready = matches!(
        *changes.borrow_and_update(),
        Seat::Seat0(_) | Seat::Fallback(_)
    );
    (ready && matches!(changes.has_changed(), Ok(false))).then(|| changes.clone())
}

pub(super) struct Connection {
    stream: ipc::Connection,
    changes: SessionChanges,
}

impl Connection {
    pub(super) fn new(stream: parity_tokio_ipc::Connection, changes: SessionChanges) -> Self {
        Self {
            stream: ipc::Connection::new(stream),
            changes,
        }
    }

    pub(super) fn is_current(&self) -> bool {
        matches!(self.changes.has_changed(), Ok(false))
    }

    pub(super) fn spawn<F: Future<Output = ()> + Send + 'static>(
        self,
        serve: impl FnOnce(Self) -> F,
    ) {
        let mut changes = self.changes.clone();
        let handler = serve(self);
        tokio::spawn(async move {
            tokio::select! {
                biased;
                _ = changes.changed() => {}
                _ = handler => {}
            }
        });
    }

    pub(super) async fn next(&mut self) -> ResultType<Option<Data>> {
        let data = self.stream.next().await?;
        ensure!(self.is_current(), "Desktop session changed");
        Ok(data)
    }

    pub(super) async fn send(&mut self, data: &Data) -> ResultType<()> {
        self.stream.send(data).await
    }
}
