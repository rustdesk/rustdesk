use hbb_common::{
    anyhow::{bail, ensure},
    ResultType,
};
use std::{
    os::fd::AsRawFd,
    time::{Duration, Instant},
};
use x11rb::{
    connection::Connection,
    protocol::{xproto::*, Event},
    rust_connection::RustConnection,
    wrapper::ConnectionExt as _,
    CURRENT_TIME, NONE,
};

x11rb::atom_manager! {
    Atoms: Cookies {
        XdndAware, XdndSelection, XdndEnter, XdndLeave, XdndPosition,
        XdndStatus, XdndDrop, XdndFinished, XdndActionCopy, XdndActionList,
        TARGETS,
        UriList: b"text/uri-list",
    }
}

const VERSION: u32 = 5;
const RESPONSE_TIMEOUT: Duration = Duration::from_secs(10);
const ACCEPTED: u32 = 1;

struct Drag {
    conn: RustConnection,
    atoms: Atoms,
    source: Window,
    target: Window,
    version: u32,
    position: u32,
}

fn destination(
    conn: &RustConnection,
    atoms: &Atoms,
    point: (Window, i16, i16),
) -> ResultType<(Window, u32)> {
    let (root, x, y) = point;
    let mut window = root;
    loop {
        let child = conn
            .translate_coordinates(root, window, x, y)?
            .reply()?
            .child;
        ensure!(child != NONE, "Drop files onto a file manager window");
        window = child;
        let aware = conn
            .get_property(false, window, atoms.XdndAware, AtomEnum::ATOM, 0, 1)?
            .reply()?;
        if let Some(version) = aware.value32().and_then(|mut values| values.next()) {
            return Ok((window, version.min(VERSION)));
        }
    }
}

impl Drag {
    fn new(x: i32, y: i32) -> ResultType<Self> {
        let (conn, screen) = x11rb::connect(None)?;
        let atoms = Atoms::new(&conn)?.reply()?;
        let root = conn.setup().roots[screen].root;
        let pointer = conn.query_pointer(root)?.reply()?;
        ensure!(
            !pointer
                .mask
                .intersects(KeyButMask::BUTTON1 | KeyButMask::BUTTON3),
            "File drop cancelled"
        );
        let point = (root, x.try_into()?, y.try_into()?);
        let (target, version) = destination(&conn, &atoms, point)?;
        let source = conn.generate_id()?;
        conn.create_window(
            0,
            source,
            root,
            0,
            0,
            1,
            1,
            0,
            WindowClass::INPUT_ONLY,
            0,
            &CreateWindowAux::new(),
        )?
        .check()?;
        conn.change_property32(
            PropMode::REPLACE,
            source,
            atoms.XdndActionList,
            AtomEnum::ATOM,
            &[atoms.XdndActionCopy],
        )?
        .check()?;
        conn.set_selection_owner(source, atoms.XdndSelection, CURRENT_TIME)?
            .check()?;
        Ok(Self {
            conn,
            atoms,
            source,
            target,
            version,
            position: (u32::from(u16::try_from(x)?) << 16) | u32::from(u16::try_from(y)?),
        })
    }

    fn send(&self, kind: Atom, data: [u32; 5]) -> ResultType<()> {
        let message = ClientMessageEvent::new(32, self.target, kind, data);
        self.conn
            .send_event(false, self.target, EventMask::NO_EVENT, message)?
            .check()?;
        Ok(())
    }

    fn provide(&self, req: SelectionRequestEvent, urls: &[u8]) -> ResultType<()> {
        let atoms = &self.atoms;
        ensure!(
            req.selection == atoms.XdndSelection && req.owner == self.source,
            "Invalid drag selection"
        );
        let mut property = if req.property == NONE {
            req.target
        } else {
            req.property
        };
        if req.target == atoms.UriList {
            self.conn
                .change_property8(PropMode::REPLACE, req.requestor, property, req.target, urls)?
                .check()?;
        } else if req.target == atoms.TARGETS {
            self.conn
                .change_property32(
                    PropMode::REPLACE,
                    req.requestor,
                    property,
                    AtomEnum::ATOM,
                    &[atoms.TARGETS, atoms.UriList],
                )?
                .check()?;
        } else {
            property = NONE;
        }
        let reply = SelectionNotifyEvent {
            response_type: SELECTION_NOTIFY_EVENT,
            sequence: 0,
            time: req.time,
            requestor: req.requestor,
            selection: req.selection,
            target: req.target,
            property,
        };
        self.conn
            .send_event(false, req.requestor, EventMask::NO_EVENT, reply)?
            .check()?;
        Ok(())
    }

    fn event(&self, deadline: Instant, cancelled: &impl Fn() -> bool) -> ResultType<Event> {
        loop {
            ensure!(!cancelled(), "File drop cancelled");
            let remaining = deadline.saturating_duration_since(Instant::now());
            ensure!(!remaining.is_zero(), "File manager did not answer the drop");
            if let Some(event) = self.conn.poll_for_event()? {
                return Ok(event);
            }
            let mut fd = libc::pollfd {
                fd: self.conn.stream().as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            };
            let wait = remaining.min(super::CANCEL_POLL);
            if unsafe { libc::poll(&mut fd, 1, wait.as_millis() as i32) } < 0 {
                return Err(std::io::Error::last_os_error().into());
            }
        }
    }

    fn deliver(&self, urls: &[u8], cancelled: impl Fn() -> bool) -> ResultType<()> {
        let a = &self.atoms;
        let id = self.source;
        self.send(a.XdndEnter, [id, self.version << 24, a.UriList, 0, 0])?;
        self.send(
            a.XdndPosition,
            [id, 0, self.position, CURRENT_TIME, a.XdndActionCopy],
        )?;
        let mut dropped = false;
        let mut entered = false;
        let deadline = Instant::now() + RESPONSE_TIMEOUT;
        loop {
            match self.event(deadline, &cancelled)? {
                Event::SelectionRequest(request) => self.provide(request, urls)?,
                Event::SelectionClear(_) => bail!("File drop cancelled"),
                Event::ClientMessage(msg) if msg.window == id => {
                    let data = msg.data.as_data32();
                    if data[0] != self.target {
                        continue;
                    }
                    if msg.type_ == a.XdndStatus && !dropped {
                        // GTK 4 dispatches enter on the first position, motion on the second.
                        if !entered {
                            entered = true;
                            self.send(
                                a.XdndPosition,
                                [id, 0, self.position, CURRENT_TIME, a.XdndActionCopy],
                            )?;
                            continue;
                        }
                        if data[1] & ACCEPTED == 0 || data[4] != a.XdndActionCopy {
                            self.send(a.XdndLeave, [id, 0, 0, 0, 0])?;
                            bail!("File manager refused the drop");
                        }
                        self.send(a.XdndDrop, [id, 0, CURRENT_TIME, 0, 0])?;
                        dropped = true;
                    } else if msg.type_ == a.XdndFinished && dropped {
                        ensure!(
                            self.version < VERSION || data[1] & ACCEPTED != 0,
                            "File drop cancelled"
                        );
                        return Ok(());
                    }
                }
                _ => {}
            }
        }
    }
}

pub(super) fn drop_files(
    point: (i32, i32),
    urls: &[u8],
    cancelled: impl Fn() -> bool,
) -> ResultType<()> {
    Drag::new(point.0, point.1)?.deliver(urls, cancelled)
}
