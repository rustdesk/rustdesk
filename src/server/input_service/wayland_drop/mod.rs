use super::drop_pointer;
use hbb_common::{
    anyhow::{ensure, Context, Error},
    libc, log, ResultType,
};
use std::{
    fs::File,
    io,
    os::fd::{AsFd, AsRawFd, FromRawFd},
    sync::Mutex,
    time::{Duration, Instant},
};
use wayland_client::{
    globals::registry_queue_init,
    protocol::{
        wl_compositor::WlCompositor,
        wl_data_device_manager::{DndAction, WlDataDeviceManager},
        wl_data_source::WlDataSource,
        wl_seat::WlSeat,
        wl_shm::{Format, WlShm},
        wl_surface::WlSurface,
    },
    Connection, EventQueue,
};
use wayland_protocols::{
    wp::viewporter::client::wp_viewporter::WpViewporter, xdg::shell::client::xdg_wm_base::XdgWmBase,
};

mod events;

const MIME: &str = "text/uri-list";
const TIMEOUT: Duration = Duration::from_secs(4);
const CANCEL_POLL_MS: i32 = 100;
const PIXEL_BYTES: i32 = 4;
const DRAG_OFFSET: i32 = 1;

// A native drag and ordinary remote mouse events use the same Wayland pointer.
pub(super) static POINTER: Mutex<()> = Mutex::new(());

pub(super) enum Pointer {
    Move(i32, i32),
    Press,
    Release,
}

#[derive(Default)]
struct State {
    size: (i32, i32),
    configured: bool,
    entered: bool,
    serial: Option<u32>,
    left_origin: bool,
    target: bool,
    copy: bool,
    done: bool,
    urls: String,
    error: Option<Error>,
}

struct Drag<'a> {
    queue: EventQueue<State>,
    compositor: WlCompositor,
    shm: WlShm,
    viewporter: WpViewporter,
    wm: XdgWmBase,
    manager: WlDataDeviceManager,
    seat: WlSeat,
    state: State,
    cancelled: &'a dyn Fn() -> bool,
}

impl<'a> Drag<'a> {
    fn connect(urls: String, cancelled: &'a dyn Fn() -> bool) -> ResultType<Self> {
        let conn = Connection::connect_to_env()?;
        let (globals, queue) = registry_queue_init::<State>(&conn)?;
        let h = queue.handle();
        Ok(Self {
            queue,
            compositor: globals.bind(&h, 1..=4, ())?,
            shm: globals.bind(&h, 1..=1, ())?,
            viewporter: globals.bind(&h, 1..=1, ())?,
            wm: globals.bind(&h, 1..=1, ())?,
            manager: globals.bind(&h, 3..=3, ())?,
            seat: globals.bind(&h, 1..=5, ())?,
            state: State {
                urls,
                ..Default::default()
            },
            cancelled,
        })
    }

    fn wait(&mut self, ready: impl Fn(&State) -> bool) -> ResultType<()> {
        let deadline = Instant::now() + TIMEOUT;
        loop {
            self.queue.dispatch_pending(&mut self.state)?;
            self.queue.flush()?;
            if let Some(error) = self.state.error.take() {
                return Err(error);
            }
            ensure!(!(self.cancelled)(), "File drop cancelled");
            if ready(&self.state) {
                return Ok(());
            }
            ensure!(Instant::now() < deadline, "Wayland file drop timed out");
            let Some(guard) = self.queue.prepare_read() else {
                continue;
            };
            let mut fd = libc::pollfd {
                fd: guard.connection_fd().as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            };
            // The read guard owns the connection for the duration of poll.
            match unsafe { libc::poll(&mut fd, 1, CANCEL_POLL_MS) } {
                n if n > 0 => {
                    guard.read()?;
                }
                n if n < 0 => return Err(io::Error::last_os_error().into()),
                _ => {}
            }
        }
    }

    fn origin(&mut self) -> ResultType<WlSurface> {
        let h = self.queue.handle();
        let surface = self.compositor.create_surface(&h, ());
        let shell = self.wm.get_xdg_surface(&surface, &h, ());
        let top = shell.get_toplevel(&h, ());
        top.set_title("RustDesk".into());
        top.set_maximized();
        surface.commit();
        self.wait(|s| s.configured)
            .context("Wayland did not configure the drag source")?;
        let (width, height) = self.state.size;
        ensure!(width > 0 && height > 0, "Missing Wayland drag source size");

        // Stretch one transparent pixel over the window to receive the initial press.
        self.viewporter
            .get_viewport(&surface, &h, ())
            .set_destination(width, height);
        let name = b"rustdesk-drop\0".as_ptr() as *const libc::c_char;
        let fd = unsafe { libc::memfd_create(name, libc::MFD_CLOEXEC) };
        if fd < 0 {
            return Err(io::Error::last_os_error().into());
        }
        let file = unsafe { File::from_raw_fd(fd) };
        file.set_len(PIXEL_BYTES as u64)?;
        let pool = self.shm.create_pool(file.as_fd(), PIXEL_BYTES, &h, ());
        let pixel = pool.create_buffer(0, 1, 1, PIXEL_BYTES, Format::Argb8888, &h, ());
        surface.attach(Some(&pixel), 0, 0);
        surface.commit();
        self.wait(|s| s.entered)
            .context("Pointer outside the Wayland drag source")?;
        Ok(surface)
    }

    fn start(
        &mut self,
        point: (i32, i32),
        origin: &WlSurface,
        source: &WlDataSource,
    ) -> ResultType<()> {
        self.wait(|s| s.serial.is_some())
            .context("Wayland did not receive the press")?;
        let serial = self.state.serial.context("Missing pointer serial")?;
        let h = self.queue.handle();
        let device = self.manager.get_data_device(&self.seat, &h, ());
        device.start_drag(Some(source), origin, None, serial);
        // Make the origin pass through subsequent motion to the actual drop target.
        let empty = self.compositor.create_region(&h, ());
        origin.set_input_region(Some(&empty));
        origin.commit();
        self.wait(|s| !s.entered)
            .context("Wayland did not start the drag")?;
        // KWin needs motion to leave our surface. Nautilus needs motion after that leave.
        drop_pointer(Pointer::Move(point.0.saturating_sub(DRAG_OFFSET), point.1))?;
        self.wait(|s| s.left_origin)
            .context("Wayland drag did not leave the source")?;
        drop_pointer(Pointer::Move(point.0, point.1))?;
        self.wait(|s| s.copy && s.target)
            .context("Drop files onto a writable folder")
    }

    fn deliver(mut self, point: (i32, i32)) -> ResultType<()> {
        let pointer = POINTER.lock().unwrap();
        ensure!(!(self.cancelled)(), "File drop cancelled");
        drop_pointer(Pointer::Move(point.0, point.1))?;
        let origin = self.origin()?;
        let source = self.manager.create_data_source(&self.queue.handle(), ());
        source.offer(MIME.into());
        source.set_actions(DndAction::Copy);
        drop_pointer(Pointer::Press)?;
        let result = self.start(point, &origin, &source);
        if result.is_err() {
            source.destroy();
            if let Err(e) = self.queue.flush() {
                log::trace!("Failed to cancel Wayland drag: {e}");
            }
        }
        drop_pointer(Pointer::Release)?;
        drop(pointer);
        result?;
        self.wait(|s| s.done)
            .context("Wayland file drop did not finish")
    }
}

pub(crate) fn supported() -> bool {
    match Drag::connect(String::new(), &|| false) {
        Ok(_) => true,
        Err(e) => {
            log::trace!("Wayland file drops unavailable: {e}");
            false
        }
    }
}

pub(crate) fn drop_files(
    point: (i32, i32),
    urls: String,
    cancelled: &dyn Fn() -> bool,
) -> ResultType<()> {
    Drag::connect(urls, cancelled)?.deliver(point)
}
