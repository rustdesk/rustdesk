//! Wayland outputs. wlroots compositors (sway, Hyprland, niri) take a black gamma ramp per
//! output, which they undo when this process goes away. KWin has no client gamma, so it gets a
//! black layer-shell surface per output instead, hidden from screen casts by `kwin.rs`.

use super::Blackout;
use hbb_common::{anyhow::anyhow, bail, libc, log, ResultType};
use std::{
    fs::File,
    os::{
        fd::{AsFd, AsRawFd, FromRawFd},
        unix::fs::MetadataExt,
    },
    time::{Duration, Instant},
};
use wayland_client::{
    backend::WaylandError,
    delegate_noop,
    globals::{registry_queue_init, GlobalListContents},
    protocol::{
        wl_buffer, wl_callback, wl_compositor, wl_output, wl_region, wl_registry, wl_shm,
        wl_shm_pool, wl_surface,
    },
    Connection, Dispatch, EventQueue, Proxy, QueueHandle,
};
use wayland_protocols::wp::viewporter::client::{wp_viewport, wp_viewporter};
use wayland_protocols_wlr::{
    gamma_control::v1::client::{
        zwlr_gamma_control_manager_v1 as gamma_manager, zwlr_gamma_control_v1 as gamma_control,
    },
    layer_shell::v1::client::{
        zwlr_layer_shell_v1 as layer_shell, zwlr_layer_surface_v1 as layer_surface,
    },
};

const START_TIMEOUT: Duration = Duration::from_secs(3);
/// An output whose cover failed and that is still announced after this long cannot be covered.
/// Removing an output also fails its cover, just before the global goes away.
const LOST_GRACE: Duration = Duration::from_secs(1);
/// Night-light tools that hold `zwlr_gamma_control_v1` (process names, which the kernel cuts
/// to 15 bytes). Hyprland 0.57 keeps a refused gamma request registered, and the output's gamma
/// then stays unavailable to every client until Hyprland restarts, so never ask while one runs.
const GAMMA_TOOLS: &[&str] = &[
    "gammastep",
    "wlsunset",
    "wl-gammarelay",
    "wl-gammactl",
    "redshift",
    "sunsetr",
];

#[derive(Clone, Copy, PartialEq)]
enum Cover {
    Gamma,
    Overlay,
}

struct Output {
    name: u32,
    output: wl_output::WlOutput,
    gamma: Option<gamma_control::ZwlrGammaControlV1>,
    overlay: Option<(
        wl_surface::WlSurface,
        layer_surface::ZwlrLayerSurfaceV1,
        wp_viewport::WpViewport,
    )>,
    covered: bool,
    failed: Option<Instant>,
}

impl Output {
    fn destroy(&mut self) {
        if let Some(gamma) = self.gamma.take() {
            gamma.destroy();
        }
        if let Some((surface, layer, viewport)) = self.overlay.take() {
            layer.destroy();
            viewport.destroy();
            surface.destroy();
        }
        if self.output.version() >= 3 {
            self.output.release();
        }
    }
}

struct State {
    cover: Cover,
    outputs: Vec<Output>,
    error: Option<String>,
    synced: bool,
    compositor: Option<wl_compositor::WlCompositor>,
    buffer: Option<wl_buffer::WlBuffer>,
    gamma_manager: Option<gamma_manager::ZwlrGammaControlManagerV1>,
    layer_shell: Option<layer_shell::ZwlrLayerShellV1>,
    viewporter: Option<wp_viewporter::WpViewporter>,
}

impl State {
    fn add_output(
        &mut self,
        registry: &wl_registry::WlRegistry,
        qh: &QueueHandle<Self>,
        name: u32,
        version: u32,
    ) {
        let output = registry.bind::<wl_output::WlOutput, _, _>(name, version.min(4), qh, ());
        let mut entry = Output {
            name,
            output,
            gamma: None,
            overlay: None,
            covered: false,
            failed: None,
        };
        match self.cover {
            Cover::Gamma => {
                if let Some(manager) = &self.gamma_manager {
                    entry.gamma = Some(manager.get_gamma_control(&entry.output, qh, name));
                }
            }
            Cover::Overlay => {
                if let (Some(compositor), Some(shell), Some(viewporter)) =
                    (&self.compositor, &self.layer_shell, &self.viewporter)
                {
                    let surface = compositor.create_surface(qh, ());
                    let region = compositor.create_region(qh, ());
                    surface.set_input_region(Some(&region));
                    region.destroy();
                    let viewport = viewporter.get_viewport(&surface, qh, ());
                    let layer = shell.get_layer_surface(
                        &surface,
                        Some(&entry.output),
                        layer_shell::Layer::Overlay,
                        "rustdesk-privacy".to_owned(),
                        qh,
                        name,
                    );
                    layer.set_anchor(
                        layer_surface::Anchor::Top
                            | layer_surface::Anchor::Bottom
                            | layer_surface::Anchor::Left
                            | layer_surface::Anchor::Right,
                    );
                    layer.set_exclusive_zone(-1);
                    layer.set_keyboard_interactivity(layer_surface::KeyboardInteractivity::None);
                    surface.commit();
                    entry.overlay = Some((surface, layer, viewport));
                }
            }
        }
        self.outputs.push(entry);
    }

    fn output(&mut self, name: u32) -> Option<&mut Output> {
        self.outputs.iter_mut().find(|output| output.name == name)
    }
}

/// The objects that keep every output black; dropping it lets the compositor show them again.
pub(super) struct Outputs {
    conn: Connection,
    queue: EventQueue<State>,
    state: State,
}

impl Outputs {
    fn new(cover: Cover) -> ResultType<Self> {
        let conn = Connection::connect_to_env()?;
        let (globals, queue) = registry_queue_init::<State>(&conn)?;
        let qh = queue.handle();
        let mut state = State {
            cover,
            outputs: Vec::new(),
            error: None,
            synced: false,
            compositor: None,
            buffer: None,
            gamma_manager: None,
            layer_shell: None,
            viewporter: None,
        };
        match cover {
            Cover::Gamma => {
                let hyprland = globals.contents().with_list(|list| {
                    list.iter()
                        .any(|global| global.interface.starts_with("hyprland_"))
                });
                if hyprland {
                    check_gamma_tools()?;
                }
                state.gamma_manager = Some(
                    globals
                        .bind(&qh, 1..=1, ())
                        .map_err(|_| anyhow!("the compositor has no gamma control"))?,
                );
            }
            Cover::Overlay => {
                state.compositor = Some(globals.bind(&qh, 4..=6, ())?);
                state.layer_shell = Some(globals.bind(&qh, 1..=4, ())?);
                state.viewporter = Some(globals.bind(&qh, 1..=1, ())?);
                let shm: wl_shm::WlShm = globals.bind(&qh, 1..=1, ())?;
                // One pixel, zero-filled: black. The viewport stretches it over the output.
                let pixel = memfd(4)?;
                let pool = shm.create_pool(pixel.as_fd(), 4, &qh, ());
                state.buffer =
                    Some(pool.create_buffer(0, 1, 1, 4, wl_shm::Format::Xrgb8888, &qh, ()));
                pool.destroy();
            }
        }
        for global in globals.contents().clone_list() {
            if global.interface == wl_output::WlOutput::interface().name {
                state.add_output(globals.registry(), &qh, global.name, global.version);
            }
        }
        let mut outputs = Self { conn, queue, state };
        outputs.wait_until(|state| {
            state
                .outputs
                .iter()
                .all(|output| output.covered || output.failed.is_some())
        })?;
        // Answered in order: any failure of the requests above has arrived once this is done.
        outputs.conn.display().sync(&qh, ());
        outputs.wait_until(|state| state.synced)?;
        if let Some(output) = outputs.state.outputs.iter().find(|output| !output.covered) {
            bail!(
                "output {} cannot be blacked out; another program may control it",
                output.name
            );
        }
        Ok(outputs)
    }

    pub(super) fn count(&self) -> usize {
        self.state.outputs.len()
    }

    fn wait_until(&mut self, done: impl Fn(&State) -> bool) -> ResultType<()> {
        let deadline = Instant::now() + START_TIMEOUT;
        loop {
            self.exchange(deadline.saturating_duration_since(Instant::now()))?;
            if done(&self.state) {
                return Ok(());
            }
            if Instant::now() >= deadline {
                bail!("the compositor did not answer in time");
            }
        }
    }

    /// Sends what is queued, then handles the events that arrive within `wait`.
    fn exchange(&mut self, wait: Duration) -> ResultType<()> {
        self.queue.dispatch_pending(&mut self.state)?;
        self.conn.flush()?;
        if let Some(guard) = self.queue.prepare_read() {
            let mut fd = libc::pollfd {
                fd: guard.connection_fd().as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            };
            let timeout = wait.as_millis().min(i32::MAX as u128) as i32;
            if unsafe { libc::poll(&mut fd, 1, timeout) } > 0 {
                match guard.read() {
                    Ok(_) => {}
                    Err(WaylandError::Io(err)) if err.kind() == std::io::ErrorKind::WouldBlock => {}
                    Err(err) => return Err(err.into()),
                }
            }
        }
        self.queue.dispatch_pending(&mut self.state)?;
        self.conn.flush()?;
        if let Some(err) = self.state.error.take() {
            bail!(err);
        }
        Ok(())
    }

    pub(super) fn tick(&mut self) -> ResultType<()> {
        self.exchange(Duration::ZERO)?;
        if let Some(output) = self
            .state
            .outputs
            .iter()
            .find(|output| output.failed.map_or(false, |at| at.elapsed() > LOST_GRACE))
        {
            bail!("output {} can no longer be blacked out", output.name);
        }
        Ok(())
    }
}

impl Drop for Outputs {
    fn drop(&mut self) {
        for output in &mut self.state.outputs {
            output.destroy();
        }
        if let Err(err) = self.conn.flush() {
            hbb_common::throttled_log!(
                super::LOG_INTERVAL,
                warn,
                "Privacy mode: failed to release the outputs: {}",
                err
            );
        }
    }
}

pub(super) fn is_gamma_supported() -> bool {
    let supported = || -> ResultType<bool> {
        let conn = Connection::connect_to_env()?;
        let (globals, _) = registry_queue_init::<State>(&conn)?;
        Ok(globals.contents().with_list(|list| {
            list.iter().any(|global| {
                global.interface == gamma_manager::ZwlrGammaControlManagerV1::interface().name
            })
        }))
    };
    supported().unwrap_or_else(|err| {
        log::info!("Privacy mode: Wayland gamma unavailable: {}", err);
        false
    })
}

/// wlroots compositors: zero gamma on every output.
pub(super) struct Gamma(Outputs);

impl Gamma {
    pub(super) fn start() -> ResultType<Self> {
        Ok(Self(Outputs::new(Cover::Gamma)?))
    }
}

impl Blackout for Gamma {
    fn tick(&mut self) -> ResultType<()> {
        self.0.tick()
    }
}

pub(super) fn start_overlay() -> ResultType<Outputs> {
    Outputs::new(Cover::Overlay)
}

fn check_gamma_tools() -> ResultType<()> {
    let uid = unsafe { libc::getuid() };
    for entry in std::fs::read_dir("/proc")?.flatten() {
        if entry.metadata().map_or(true, |meta| meta.uid() != uid) {
            continue;
        }
        let Ok(comm) = std::fs::read_to_string(entry.path().join("comm")) else {
            continue;
        };
        let comm = comm.trim();
        if let Some(tool) = GAMMA_TOOLS.iter().find(|tool| comm.starts_with(**tool)) {
            bail!(
                "{} controls the screen colours; close it to use privacy mode",
                tool
            );
        }
    }
    Ok(())
}

fn memfd(len: u64) -> ResultType<File> {
    let name = b"rustdesk-privacy\0".as_ptr() as *const libc::c_char;
    let fd = unsafe { libc::memfd_create(name, libc::MFD_CLOEXEC) };
    if fd < 0 {
        bail!("memfd_create: {}", std::io::Error::last_os_error());
    }
    let file = unsafe { File::from_raw_fd(fd) };
    file.set_len(len)?;
    Ok(file)
}

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for State {
    fn event(
        state: &mut Self,
        registry: &wl_registry::WlRegistry,
        event: wl_registry::Event,
        _: &GlobalListContents,
        _: &Connection,
        qh: &QueueHandle<Self>,
    ) {
        match event {
            wl_registry::Event::Global {
                name,
                interface,
                version,
            } if interface == wl_output::WlOutput::interface().name => {
                state.add_output(registry, qh, name, version);
            }
            wl_registry::Event::GlobalRemove { name } => {
                if let Some(index) = state.outputs.iter().position(|output| output.name == name) {
                    state.outputs.remove(index).destroy();
                }
            }
            _ => {}
        }
    }
}

impl Dispatch<gamma_control::ZwlrGammaControlV1, u32> for State {
    fn event(
        state: &mut Self,
        gamma: &gamma_control::ZwlrGammaControlV1,
        event: gamma_control::Event,
        name: &u32,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        match event {
            gamma_control::Event::GammaSize { size } => {
                // Three channels of `size` u16, zero-filled: black.
                match memfd(size as u64 * 6) {
                    Ok(ramp) => {
                        gamma.set_gamma(ramp.as_fd());
                        if let Some(output) = state.output(*name) {
                            output.covered = true;
                        }
                    }
                    Err(err) => state.error = Some(err.to_string()),
                }
            }
            gamma_control::Event::Failed => {
                let Some(output) = state.output(*name) else {
                    return;
                };
                output.covered = false;
                output.failed.get_or_insert_with(Instant::now);
            }
            _ => {}
        }
    }
}

impl Dispatch<layer_surface::ZwlrLayerSurfaceV1, u32> for State {
    fn event(
        state: &mut Self,
        layer: &layer_surface::ZwlrLayerSurfaceV1,
        event: layer_surface::Event,
        name: &u32,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        let buffer = state.buffer.clone();
        let Some(output) = state.output(*name) else {
            return;
        };
        match event {
            layer_surface::Event::Configure {
                serial,
                width,
                height,
            } => {
                layer.ack_configure(serial);
                if let Some((surface, _, viewport)) = &output.overlay {
                    viewport.set_destination(width as i32, height as i32);
                    surface.attach(buffer.as_ref(), 0, 0);
                    surface.damage_buffer(0, 0, 1, 1);
                    surface.commit();
                    output.covered = true;
                }
            }
            layer_surface::Event::Closed => {
                output.covered = false;
                output.failed.get_or_insert_with(Instant::now);
            }
            _ => {}
        }
    }
}

impl Dispatch<wl_callback::WlCallback, ()> for State {
    fn event(
        state: &mut Self,
        _: &wl_callback::WlCallback,
        _: wl_callback::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        state.synced = true;
    }
}

delegate_noop!(State: ignore wl_output::WlOutput);
delegate_noop!(State: ignore wl_compositor::WlCompositor);
delegate_noop!(State: ignore wl_shm::WlShm);
delegate_noop!(State: ignore wl_shm_pool::WlShmPool);
delegate_noop!(State: ignore wl_buffer::WlBuffer);
delegate_noop!(State: ignore wl_surface::WlSurface);
delegate_noop!(State: ignore wl_region::WlRegion);
delegate_noop!(State: ignore gamma_manager::ZwlrGammaControlManagerV1);
delegate_noop!(State: ignore layer_shell::ZwlrLayerShellV1);
delegate_noop!(State: ignore wp_viewporter::WpViewporter);
delegate_noop!(State: ignore wp_viewport::WpViewport);
