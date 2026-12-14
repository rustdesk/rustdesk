//! Live per-output SDR diffuse white (`reference_lum`) watcher using Wayland
//! `wp_color_manager_v1` (`color-management-v1` staging protocol).
//!
//! Used by the unprivileged DRM capture consumer (`drm_capturer.rs`) to feed
//! `libdrmtap`'s `drmtap_set_sdr_white(ctx, nits)` so HDR -> SDR tone-mapping
//! tracks the compositor's live SDR brightness slider instead of assuming a
//! fixed 203 nits. Gated behind `wayland_probe` so non-DRM builds never compile
//! it, and strictly refuses to run as root (`euid == 0`).

use sctk::reexports::{
    client::{
        backend::WaylandError,
        protocol::{
            wl_callback::{self, WlCallback},
            wl_output::{self, WlOutput},
            wl_registry::{self, WlRegistry},
        },
        Connection, Dispatch, EventQueue, Proxy, QueueHandle,
    },
    protocols::wp::color_management::v1::client::{
        wp_color_management_output_v1::{self, WpColorManagementOutputV1},
        wp_color_manager_v1::{self, WpColorManagerV1},
        wp_image_description_info_v1::{self, WpImageDescriptionInfoV1},
        wp_image_description_v1::{self, WpImageDescriptionV1},
    },
};
use std::{
    collections::HashMap,
    os::{
        fd::{AsRawFd, FromRawFd, OwnedFd},
        unix::{ffi::OsStrExt, net::UnixStream},
    },
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

/// Total wall-clock budget for initial registry + `reference_lum` sync so a
/// stalled compositor can never block the DRM capture handshake.
const INITIAL_SYNC_BUDGET: Duration = Duration::from_millis(150);
/// Upper bound on non-blocking read/dispatch iterations per `poll_update()` so
/// a chatty compositor cannot starve the DRM frame receive loop.
const MAX_PUMP_ITERS: usize = 16;

/// Valid non-zero `drmtap_set_sdr_white()` range (nits), matching `drmtap.h`.
const MIN_SDR_WHITE_NITS: u32 = 10;
const MAX_SDR_WHITE_NITS: u32 = 10_000;

/// Extract the connector index from a DRM-typed HDMI name (`"HDMI-A-1"` -> `"1"`).
/// Only a single ASCII letter folds, so MST paths like `"DP-1-2"` stay distinct.
fn strip_hdmi_type(name: &str) -> Option<&str> {
    let rest = name.strip_prefix("HDMI-")?;
    let (kind, idx) = rest.split_once('-')?;
    if kind.len() == 1 && kind.as_bytes()[0].is_ascii_alphabetic() && !idx.is_empty() {
        Some(idx)
    } else {
        None
    }
}

/// Extract the numeric/index tail shared by `"HDMI-<n>"` and `"HDMI-<letter>-<n>"`.
fn hdmi_alias_index(name: &str) -> Option<&str> {
    strip_hdmi_type(name).or_else(|| {
        let rest = name.strip_prefix("HDMI-")?;
        (!rest.is_empty() && !rest.contains('-')).then_some(rest)
    })
}

/// Whether two DRM connector names can collide on the same Wayland output name
/// (identical names across cards, or distinct HDMI types like `"HDMI-A-1"` and
/// `"HDMI-B-1"` that both share the shortened `"HDMI-1"` alias).
pub fn connectors_may_collide(a: &str, b: &str) -> bool {
    if a.is_empty() || b.is_empty() {
        return false;
    }
    a == b || hdmi_alias_index(a).is_some_and(|idx| hdmi_alias_index(b) == Some(idx))
}

/// Match rank between a Wayland `wl_output.name` and a DRM connector name:
/// - `Some(2)`: exact match.
/// - `Some(1)`: unambiguous HDMI alias where one side is shortened `"HDMI-<n>"`
///   and the other is `"HDMI-<letter>-<n>"` (so `"HDMI-A-1"` and `"HDMI-B-1"`
///   never match each other, and `"DVI-D-1"` / `"DVI-I-1"` never alias).
/// - `None`: no match.
pub fn connector_match_rank(wl_name: &str, drm_name: &str) -> Option<u8> {
    if wl_name.is_empty() || drm_name.is_empty() {
        return None;
    }
    if wl_name == drm_name {
        return Some(2);
    }
    let alias = wl_name
        .strip_prefix("HDMI-")
        .is_some_and(|idx| strip_hdmi_type(drm_name) == Some(idx))
        || drm_name
            .strip_prefix("HDMI-")
            .is_some_and(|idx| strip_hdmi_type(wl_name) == Some(idx));
    alias.then_some(1)
}

/// Clamp/validate a Wayland `reference_lum` into a `drmtap_set_sdr_white()`
/// argument: `10..=10000` passes through, anything else maps to `0` (reset to
/// libdrmtap's BT.2408 203-nit default).
pub fn sanitize_sdr_white_nits(reference_lum: u32) -> u32 {
    if (MIN_SDR_WHITE_NITS..=MAX_SDR_WHITE_NITS).contains(&reference_lum) {
        reference_lum
    } else {
        0
    }
}

struct OutputEntry {
    wl_output: WlOutput,
    version: u32,
    name: Option<String>,
    cm_output: Option<WpColorManagementOutputV1>,
    active_desc: Option<WpImageDescriptionV1>,
    query_seq: u64,
    pending_lum: Option<u32>,
}

impl OutputEntry {
    fn destroy_proxies(&mut self) {
        if let Some(desc) = self.active_desc.take() {
            desc.destroy();
        }
        if let Some(cm_out) = self.cm_output.take() {
            cm_out.destroy();
        }
        if self.version >= 3 {
            self.wl_output.release();
        }
    }
}

struct WatcherState {
    target_connector: String,
    color_mgr: Option<WpColorManagerV1>,
    color_mgr_global: Option<u32>,
    outputs: HashMap<u32, OutputEntry>,
    matched_global: Option<u32>,
    sync_done: bool,
    /// Set once the matched output finishes at least one `get_information` -> `Done`
    /// cycle (or fails), so `connect()` stops syncing early even if `reference_lum` is 0.
    initial_settled: bool,
    /// Current effective SDR white nits (`0` = default 203).
    current_nits: u32,
    /// Last value returned to the caller via `take_update()`.
    reported_nits: u32,
}

impl WatcherState {
    fn new(target_connector: String) -> Self {
        Self {
            target_connector,
            color_mgr: None,
            color_mgr_global: None,
            outputs: HashMap::new(),
            matched_global: None,
            sync_done: false,
            initial_settled: false,
            current_nits: 0,
            reported_nits: 0,
        }
    }

    fn set_effective_nits(&mut self, nits: u32) {
        self.current_nits = nits;
    }

    fn take_update(&mut self) -> Option<u32> {
        if self.current_nits != self.reported_nits {
            self.reported_nits = self.current_nits;
            Some(self.current_nits)
        } else {
            None
        }
    }

    fn matched_rank(&self) -> u8 {
        self.matched_global
            .and_then(|g| self.outputs.get(&g))
            .and_then(|e| e.name.as_deref())
            .and_then(|n| connector_match_rank(n, &self.target_connector))
            .unwrap_or(0)
    }

    fn detach_color_proxies(&mut self, global_name: u32) {
        if let Some(entry) = self.outputs.get_mut(&global_name) {
            if let Some(desc) = entry.active_desc.take() {
                desc.destroy();
            }
            if let Some(cm_out) = entry.cm_output.take() {
                cm_out.destroy();
            }
            entry.query_seq = entry.query_seq.wrapping_add(1);
            entry.pending_lum = None;
        }
    }

    fn best_matching_output(&self) -> Option<u32> {
        let mut best: Option<(u8, u32)> = None;
        for (&global_name, entry) in &self.outputs {
            let Some(name) = entry.name.as_deref() else {
                continue;
            };
            let Some(rank) = connector_match_rank(name, &self.target_connector) else {
                continue;
            };
            if best.is_none_or(|(best_rank, _)| rank > best_rank) {
                best = Some((rank, global_name));
            }
        }
        best.map(|(_, g)| g)
    }

    fn attach_and_query(&mut self, qh: &QueueHandle<Self>, global_name: u32) {
        let Some(cm) = self.color_mgr.as_ref() else {
            return;
        };
        let Some(entry) = self.outputs.get_mut(&global_name) else {
            return;
        };
        if entry.cm_output.is_none() {
            entry.cm_output = Some(cm.get_output(&entry.wl_output, qh, global_name));
        }
        self.request_image_description(qh, global_name);
    }

    fn request_image_description(&mut self, qh: &QueueHandle<Self>, global_name: u32) {
        let Some(entry) = self.outputs.get_mut(&global_name) else {
            return;
        };
        let Some(cm_out) = entry.cm_output.as_ref() else {
            return;
        };
        if let Some(old_desc) = entry.active_desc.take() {
            old_desc.destroy();
        }
        entry.query_seq = entry.query_seq.wrapping_add(1);
        entry.pending_lum = None;
        let seq = entry.query_seq;
        entry.active_desc = Some(cm_out.get_image_description(qh, (global_name, seq)));
    }

    fn destroy_all(&mut self) {
        for entry in self.outputs.values_mut() {
            entry.destroy_proxies();
        }
        self.outputs.clear();
        if let Some(cm) = self.color_mgr.take() {
            cm.destroy();
        }
    }
}

impl Dispatch<WlCallback, ()> for WatcherState {
    fn event(
        state: &mut Self,
        _proxy: &WlCallback,
        event: wl_callback::Event,
        _data: &(),
        _conn: &Connection,
        _qh: &QueueHandle<Self>,
    ) {
        if matches!(event, wl_callback::Event::Done { .. }) {
            state.sync_done = true;
        }
    }
}

impl Dispatch<WlRegistry, ()> for WatcherState {
    fn event(
        state: &mut Self,
        registry: &WlRegistry,
        event: wl_registry::Event,
        _data: &(),
        _conn: &Connection,
        qh: &QueueHandle<Self>,
    ) {
        match event {
            wl_registry::Event::Global {
                name,
                interface,
                version,
            } => {
                if interface == WpColorManagerV1::interface().name && state.color_mgr.is_none() {
                    state.color_mgr = Some(registry.bind::<WpColorManagerV1, _, _>(name, 1, qh, ()));
                    state.color_mgr_global = Some(name);
                    if let Some(matched) = state.matched_global {
                        state.attach_and_query(qh, matched);
                    }
                } else if interface == WlOutput::interface().name {
                    let bind_ver = version.min(4);
                    let wl_output = registry.bind::<WlOutput, _, _>(name, bind_ver, qh, name);
                    state.outputs.insert(
                        name,
                        OutputEntry {
                            wl_output,
                            version: bind_ver,
                            name: None,
                            cm_output: None,
                            active_desc: None,
                            query_seq: 0,
                            pending_lum: None,
                        },
                    );
                }
            }
            wl_registry::Event::GlobalRemove { name } => {
                if state.color_mgr_global == Some(name) {
                    state.color_mgr_global = None;
                    for entry in state.outputs.values_mut() {
                        if let Some(desc) = entry.active_desc.take() {
                            desc.destroy();
                        }
                        if let Some(cm_out) = entry.cm_output.take() {
                            cm_out.destroy();
                        }
                        // Invalidate any in-flight `get_information` so a late `Done` cannot
                        // restore a stale value after manager teardown.
                        entry.query_seq = entry.query_seq.wrapping_add(1);
                        entry.pending_lum = None;
                    }
                    if let Some(cm) = state.color_mgr.take() {
                        cm.destroy();
                    }
                    state.set_effective_nits(0);
                    return;
                }
                if let Some(mut entry) = state.outputs.remove(&name) {
                    entry.destroy_proxies();
                }
                if state.matched_global == Some(name) {
                    state.set_effective_nits(0);
                    state.matched_global = state.best_matching_output();
                    if let Some(replacement) = state.matched_global {
                        state.attach_and_query(qh, replacement);
                    }
                }
            }
            _ => {}
        }
    }
}

impl Dispatch<WlOutput, u32> for WatcherState {
    fn event(
        state: &mut Self,
        _proxy: &WlOutput,
        event: wl_output::Event,
        global_name: &u32,
        _conn: &Connection,
        qh: &QueueHandle<Self>,
    ) {
        if let wl_output::Event::Name { name } = event {
            let new_rank = connector_match_rank(&name, &state.target_connector);
            if let Some(entry) = state.outputs.get_mut(global_name) {
                entry.name = Some(name);
            }
            if let Some(rank) = new_rank {
                if state.matched_global == Some(*global_name) || rank > state.matched_rank() {
                    if let Some(prev) = state.matched_global.filter(|&g| g != *global_name) {
                        state.detach_color_proxies(prev);
                        state.set_effective_nits(0);
                    }
                    state.matched_global = Some(*global_name);
                    state.attach_and_query(qh, *global_name);
                }
            }
        }
    }
}

impl Dispatch<WpColorManagerV1, ()> for WatcherState {
    fn event(
        _state: &mut Self,
        _proxy: &WpColorManagerV1,
        _event: wp_color_manager_v1::Event,
        _data: &(),
        _conn: &Connection,
        _qh: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<WpColorManagementOutputV1, u32> for WatcherState {
    fn event(
        state: &mut Self,
        _proxy: &WpColorManagementOutputV1,
        event: wp_color_management_output_v1::Event,
        global_name: &u32,
        _conn: &Connection,
        qh: &QueueHandle<Self>,
    ) {
        if matches!(
            event,
            wp_color_management_output_v1::Event::ImageDescriptionChanged
        ) && state.matched_global == Some(*global_name)
        {
            state.request_image_description(qh, *global_name);
        }
    }
}

impl Dispatch<WpImageDescriptionV1, (u32, u64)> for WatcherState {
    fn event(
        state: &mut Self,
        proxy: &WpImageDescriptionV1,
        event: wp_image_description_v1::Event,
        &(global_name, seq): &(u32, u64),
        _conn: &Connection,
        qh: &QueueHandle<Self>,
    ) {
        match event {
            wp_image_description_v1::Event::Ready { .. } => {
                if let Some(entry) = state.outputs.get_mut(&global_name) {
                    if entry.query_seq == seq {
                        entry.pending_lum = None;
                        let _info = proxy.get_information(qh, (global_name, seq));
                        entry.active_desc = None;
                    }
                }
                proxy.destroy();
            }
            wp_image_description_v1::Event::Failed { .. } => {
                if let Some(entry) = state.outputs.get_mut(&global_name) {
                    if entry.query_seq == seq {
                        entry.active_desc = None;
                        if state.matched_global == Some(global_name) {
                            state.initial_settled = true;
                            state.set_effective_nits(0);
                        }
                    }
                }
                proxy.destroy();
            }
            _ => {}
        }
    }
}

impl Dispatch<WpImageDescriptionInfoV1, (u32, u64)> for WatcherState {
    fn event(
        state: &mut Self,
        _proxy: &WpImageDescriptionInfoV1,
        event: wp_image_description_info_v1::Event,
        &(global_name, seq): &(u32, u64),
        _conn: &Connection,
        _qh: &QueueHandle<Self>,
    ) {
        match event {
            wp_image_description_info_v1::Event::Luminances { reference_lum, .. } => {
                if let Some(entry) = state.outputs.get_mut(&global_name) {
                    if entry.query_seq == seq {
                        entry.pending_lum = Some(reference_lum);
                    }
                }
            }
            wp_image_description_info_v1::Event::Done => {
                if state.matched_global == Some(global_name) {
                    if let Some(entry) = state.outputs.get(&global_name) {
                        if entry.query_seq == seq {
                            state.initial_settled = true;
                            let nits = entry
                                .pending_lum
                                .map(sanitize_sdr_white_nits)
                                .unwrap_or(0);
                            state.set_effective_nits(nits);
                        }
                    }
                }
            }
            wp_image_description_info_v1::Event::IccFile { icc, .. } => {
                // Close immediately so we never accumulate compositor ICC fds.
                drop(icc);
            }
            _ => {}
        }
    }
}

struct LiveConnection {
    conn: Connection,
    queue: EventQueue<WatcherState>,
    _registry: WlRegistry,
}

impl LiveConnection {
    fn pump_once(&mut self, state: &mut WatcherState, timeout_ms: i32) -> Result<bool, ()> {
        if self.queue.dispatch_pending(state).is_err() {
            return Err(());
        }
        if let Err(err) = self.conn.flush() {
            if !is_would_block(&err) {
                return Err(());
            }
        }
        let Some(guard) = self.queue.prepare_read() else {
            // Another reader queued events; dispatch them now.
            self.queue.dispatch_pending(state).map_err(|_| ())?;
            if let Err(err) = self.conn.flush() {
                if !is_would_block(&err) {
                    return Err(());
                }
            }
            return Ok(true);
        };
        let mut pfd = libc::pollfd {
            fd: guard.connection_fd().as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        // SAFETY: valid pointer to a single pollfd struct.
        let rc = unsafe { libc::poll(&mut pfd, 1, timeout_ms) };
        if rc < 0 {
            let err = std::io::Error::last_os_error();
            drop(guard);
            return if err.kind() == std::io::ErrorKind::Interrupted {
                Ok(false)
            } else {
                Err(())
            };
        }
        if rc == 0 {
            drop(guard);
            return Ok(false);
        }
        if (pfd.revents & libc::POLLIN) != 0 {
            match guard.read() {
                Ok(_) => {}
                Err(WaylandError::Io(e)) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    return Ok(false);
                }
                Err(_) => {
                    // Drain any events enqueued before EOF so queued IccFile fds are closed.
                    let _ = self.queue.dispatch_pending(state);
                    return Err(());
                }
            }
            self.queue.dispatch_pending(state).map_err(|_| ())?;
            let _ = self.conn.flush();
            return Ok(true);
        }
        drop(guard);
        if (pfd.revents & (libc::POLLHUP | libc::POLLERR | libc::POLLNVAL)) != 0 {
            return Err(());
        }
        Ok(false)
    }

    fn bounded_sync(&mut self, state: &mut WatcherState, deadline: Instant) -> Result<bool, ()> {
        state.sync_done = false;
        let qh = self.queue.handle();
        let _cb = self.conn.display().sync(&qh, ());
        while !state.sync_done {
            let now = Instant::now();
            if now >= deadline {
                return Ok(false);
            }
            let rem_ms = deadline
                .saturating_duration_since(now)
                .as_millis()
                .clamp(1, i32::MAX as u128) as i32;
            let _ = self.pump_once(state, rem_ms)?;
        }
        Ok(true)
    }
}

fn is_would_block(err: &WaylandError) -> bool {
    matches!(err, WaylandError::Io(e) if e.kind() == std::io::ErrorKind::WouldBlock)
}

/// Resolve the named Wayland compositor socket path without touching or
/// consuming any process-wide `WAYLAND_SOCKET` inherited fd.
fn wayland_socket_path() -> Option<PathBuf> {
    if std::env::var_os("WAYLAND_SOCKET").is_some_and(|v| !v.is_empty()) {
        return None;
    }
    let display = std::env::var_os("WAYLAND_DISPLAY").filter(|v| !v.is_empty())?;
    let display_path = PathBuf::from(&display);
    if display_path.is_absolute() {
        Some(display_path)
    } else {
        let runtime_dir = std::env::var_os("XDG_RUNTIME_DIR").filter(|v| !v.is_empty())?;
        Some(PathBuf::from(runtime_dir).join(display_path))
    }
}

/// Connect to a Unix domain socket in non-blocking mode bounded by `deadline`,
/// so a wedged compositor accept queue cannot block the DRM handshake.
fn connect_unix_nonblocking(path: &Path, deadline: Instant) -> Option<UnixStream> {
    let bytes = path.as_os_str().as_bytes();
    // SAFETY: sockaddr_un is POD and zero-initialization is valid.
    let mut addr: libc::sockaddr_un = unsafe { std::mem::zeroed() };
    addr.sun_family = libc::AF_UNIX as libc::sa_family_t;
    if bytes.is_empty() || bytes.len() >= addr.sun_path.len() || bytes.contains(&0) {
        return None;
    }
    for (dst, &src) in addr.sun_path.iter_mut().zip(bytes.iter()) {
        *dst = src as libc::c_char;
    }
    // SAFETY: standard POSIX socket creation.
    let fd = unsafe {
        libc::socket(
            libc::AF_UNIX,
            libc::SOCK_STREAM | libc::SOCK_NONBLOCK | libc::SOCK_CLOEXEC,
            0,
        )
    };
    if fd < 0 {
        return None;
    }
    // SAFETY: fd was just created and is owned exclusively here.
    let owned = unsafe { OwnedFd::from_raw_fd(fd) };
    let addr_len = std::mem::size_of::<libc::sockaddr_un>() as libc::socklen_t;
    // SAFETY: addr is a valid initialized sockaddr_un of length addr_len.
    let rc = unsafe {
        libc::connect(
            owned.as_raw_fd(),
            (&addr as *const libc::sockaddr_un).cast::<libc::sockaddr>(),
            addr_len,
        )
    };
    if rc < 0 {
        let errno = std::io::Error::last_os_error().raw_os_error();
        if errno != Some(libc::EINPROGRESS) && errno != Some(libc::EAGAIN) {
            return None;
        }
        loop {
            let now = Instant::now();
            if now >= deadline {
                return None;
            }
            let rem_ms = deadline
                .saturating_duration_since(now)
                .as_millis()
                .clamp(1, i32::MAX as u128) as i32;
            let mut pfd = libc::pollfd {
                fd: owned.as_raw_fd(),
                events: libc::POLLOUT,
                revents: 0,
            };
            // SAFETY: valid pointer to a single pollfd struct.
            let prc = unsafe { libc::poll(&mut pfd, 1, rem_ms) };
            if prc < 0 {
                if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
                    continue;
                }
                return None;
            }
            if prc == 0 {
                return None;
            }
            let mut so_err: libc::c_int = 0;
            let mut len = std::mem::size_of::<libc::c_int>() as libc::socklen_t;
            // SAFETY: valid pointers to c_int and socklen_t for SO_ERROR.
            let grc = unsafe {
                libc::getsockopt(
                    owned.as_raw_fd(),
                    libc::SOL_SOCKET,
                    libc::SO_ERROR,
                    (&mut so_err as *mut libc::c_int).cast(),
                    &mut len,
                )
            };
            if grc < 0 || so_err != 0 {
                return None;
            }
            break;
        }
    }
    Some(UnixStream::from(owned))
}

/// Non-blocking watcher for one DRM connector's live Wayland SDR diffuse white
/// (`wp_image_description_info_v1.luminances.reference_lum`).
///
/// Created once per `drm_capturer` session on the unprivileged receive thread;
/// `poll_update()` is non-blocking (0 ms `poll`, bounded iterations) and returns
/// `Some(nits)` only when the effective value changes.
pub struct WaylandSdrWhiteWatcher {
    live: Option<LiveConnection>,
    state: WatcherState,
}

impl WaylandSdrWhiteWatcher {
    /// Connect to the session Wayland compositor and watch `connector_name`.
    /// Returns `None` when running as root, when no Wayland session is present,
    /// or when the compositor does not advertise `wp_color_manager_v1`.
    pub fn connect(connector_name: &str) -> Option<Self> {
        if connector_name.is_empty() {
            return None;
        }
        // Never touch user-controlled WAYLAND_DISPLAY from a root process.
        if unsafe { libc::geteuid() } == 0 {
            return None;
        }
        let deadline = Instant::now() + INITIAL_SYNC_BUDGET;
        let sock_path = wayland_socket_path()?;
        let stream = connect_unix_nonblocking(&sock_path, deadline)?;
        let conn = Connection::from_socket(stream).ok()?;
        let queue: EventQueue<WatcherState> = conn.new_event_queue();
        let qh = queue.handle();
        let registry = conn.display().get_registry(&qh, ());
        let mut live = LiveConnection {
            conn,
            queue,
            _registry: registry,
        };
        let mut state = WatcherState::new(connector_name.to_string());

        // Round 1: receive wl_registry globals (wp_color_manager_v1 + wl_output).
        if !matches!(live.bounded_sync(&mut state, deadline), Ok(true)) {
            state.destroy_all();
            return None;
        }
        if state.color_mgr.is_none() {
            state.destroy_all();
            return None;
        }

        // Round 2: receive wl_output.name and issue get_output + get_image_description.
        if live.bounded_sync(&mut state, deadline).is_err() {
            state.destroy_all();
            return None;
        }
        // Rounds 3-4: if our target output matched, finish Ready -> get_information -> Done
        // within the same short deadline so frame 1 already gets the live SDR white.
        if state.matched_global.is_some() && !state.initial_settled {
            if live.bounded_sync(&mut state, deadline).is_err() {
                state.destroy_all();
                return None;
            }
        }
        if state.matched_global.is_some() && !state.initial_settled {
            if live.bounded_sync(&mut state, deadline).is_err() {
                state.destroy_all();
                return None;
            }
        }

        Some(Self {
            live: Some(live),
            state,
        })
    }

    /// Non-blocking check for updated `reference_lum` (e.g. after moving the
    /// compositor's HDR brightness slider). Returns `Some(nits)` only when the
    /// value changed since the last returned value (`0` resets to 203 nits).
    pub fn poll_update(&mut self) -> Option<u32> {
        if let Some(live) = self.live.as_mut() {
            for _ in 0..MAX_PUMP_ITERS {
                match live.pump_once(&mut self.state, 0) {
                    Ok(true) => continue,
                    Ok(false) => break,
                    Err(()) => {
                        log::debug!("drm: Wayland color-management watcher disconnected; resetting SDR white to default");
                        let _ = live.queue.dispatch_pending(&mut self.state);
                        self.state.destroy_all();
                        self.live = None;
                        self.state.set_effective_nits(0);
                        break;
                    }
                }
            }
        }
        self.state.take_update()
    }
}

impl Drop for WaylandSdrWhiteWatcher {
    fn drop(&mut self) {
        self.state.destroy_all();
        if let Some(live) = self.live.as_ref() {
            let _ = live.conn.flush();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{connector_match_rank, connectors_may_collide, sanitize_sdr_white_nits};

    #[test]
    fn connector_matching_prefers_exact_and_only_aliases_hdmi() {
        assert_eq!(connector_match_rank("HDMI-A-1", "HDMI-A-1"), Some(2));
        assert_eq!(connector_match_rank("HDMI-1", "HDMI-A-1"), Some(1));
        assert_eq!(connector_match_rank("HDMI-A-1", "HDMI-1"), Some(1));
        assert_eq!(connector_match_rank("HDMI-A-1", "HDMI-B-1"), None);
        assert_eq!(connector_match_rank("DP-2", "DP-2"), Some(2));
        assert_eq!(connector_match_rank("DP-2", "DP-1-2"), None);
        assert_eq!(connector_match_rank("DVI-I-1", "DVI-D-1"), None);
        assert_eq!(connector_match_rank("", "DP-2"), None);
        assert_eq!(connector_match_rank("DP-2", ""), None);
        assert!(connectors_may_collide("HDMI-A-1", "HDMI-B-1"));
        assert!(connectors_may_collide("HDMI-A-1", "HDMI-1"));
        assert!(!connectors_may_collide("HDMI-A-1", "HDMI-A-2"));
        assert!(!connectors_may_collide("DVI-D-1", "DVI-I-1"));
    }

    #[test]
    fn sanitize_sdr_white_enforces_libdrmtap_bounds() {
        assert_eq!(sanitize_sdr_white_nits(0), 0);
        assert_eq!(sanitize_sdr_white_nits(9), 0);
        assert_eq!(sanitize_sdr_white_nits(10), 10);
        assert_eq!(sanitize_sdr_white_nits(177), 177);
        assert_eq!(sanitize_sdr_white_nits(250), 250);
        assert_eq!(sanitize_sdr_white_nits(10_000), 10_000);
        assert_eq!(sanitize_sdr_white_nits(10_001), 0);
    }

    #[test]
    fn nonblocking_unix_connect_succeeds_and_rejects_missing_socket() {
        use std::{
            os::unix::net::UnixListener,
            time::{Duration, Instant},
        };

        let dir = std::env::temp_dir().join(format!(
            "rustdesk_wayland_color_test_{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let missing = dir.join("missing.sock");
        let deadline = Instant::now() + Duration::from_millis(100);
        assert!(super::connect_unix_nonblocking(&missing, deadline).is_none());

        let sock_path = dir.join("test.sock");
        let _listener = UnixListener::bind(&sock_path).unwrap();
        let stream = super::connect_unix_nonblocking(&sock_path, deadline);
        assert!(stream.is_some());
        drop(stream);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
