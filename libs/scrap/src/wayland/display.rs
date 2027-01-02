use hbb_common::regex::Regex;
use lazy_static::lazy_static;
use std::sync::Mutex;
use std::{
    io::{ErrorKind, Read},
    os::unix::io::AsRawFd,
    process::{Command, Output, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    thread::JoinHandle,
    time::{Duration, Instant},
};
use tracing::warn;

use base::platform::linux::{get_wayland_displays, WaylandDisplayInfo};

lazy_static! {
    static ref DISPLAYS: Mutex<Option<Arc<Displays>>> = Mutex::new(None);
}

static MISSING_LOGICAL_SIZE_WARNED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

const COMMAND_TIMEOUT: Duration = Duration::from_millis(1000);
const READER_DRAIN_TIMEOUT: Duration = Duration::from_millis(500);

// drm builds only: an unnamed-endpoint failure there forks the probe child, and the pollers
// turn every few hundred milliseconds. Every other failure is one cheap in-process error.
#[cfg(feature = "drm")]
const FAILED_LOOKUP_BACKOFF: Duration = Duration::from_secs(5);

#[cfg(feature = "drm")]
static LAST_FAILED_LOOKUP: Mutex<Option<Instant>> = Mutex::new(None);

#[cfg(feature = "drm")]
static LOOKUP_FAILURE_WARNED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

pub struct Displays {
    pub primary: usize,
    pub displays: Vec<WaylandDisplayInfo>,
}

// We need this helper to run commands with a timeout, as some commands may hang.
// `kscreen-doctor -o` is known to hang when:
// 1. On Archlinux, Both GNOME and KDE Plasma are installed.
// 2. Run this command in a GNOME session.
struct Reader {
    stop: Arc<AtomicBool>,
    handle: JoinHandle<std::io::Result<Vec<u8>>>,
}

fn spawn_reader<R: Read + AsRawFd + Send + 'static>(mut pipe: R, label: &str) -> Reader {
    let fd = pipe.as_raw_fd();
    unsafe {
        let flags = hbb_common::libc::fcntl(fd, hbb_common::libc::F_GETFL);
        if flags < 0 {
            warn!(
                "Failed to query pipe flags for '{}': {}",
                label,
                std::io::Error::last_os_error()
            );
        } else if hbb_common::libc::fcntl(
            fd,
            hbb_common::libc::F_SETFL,
            flags | hbb_common::libc::O_NONBLOCK,
        ) < 0
        {
            warn!(
                "Failed to set pipe nonblocking for '{}': {}",
                label,
                std::io::Error::last_os_error()
            );
        }
    }
    let stop = Arc::new(AtomicBool::new(false));
    let stop_flag = stop.clone();
    // The nonblocking reader polls `stop`, so a timed-out collector can always join it and
    // close the pipe instead of leaking a thread and descriptor behind a surviving writer.
    let handle = std::thread::spawn(move || {
        let mut buf = Vec::new();
        let mut chunk = [0u8; 8192];
        loop {
            if stop_flag.load(Ordering::Acquire) {
                break;
            }
            match pipe.read(&mut chunk) {
                Ok(0) => break,
                Ok(n) => buf.extend_from_slice(&chunk[..n]),
                Err(err) if err.kind() == ErrorKind::Interrupted => continue,
                Err(err) if err.kind() == ErrorKind::WouldBlock => {
                    std::thread::sleep(Duration::from_millis(5));
                }
                Err(err) => return Err(err),
            }
        }
        Ok(buf)
    });
    Reader { stop, handle }
}

fn collect_reader(
    reader: Option<Reader>,
    label: &str,
    stream: &str,
    deadline: Instant,
) -> Option<Vec<u8>> {
    let Some(reader) = reader else {
        return Some(Vec::new());
    };
    while !reader.handle.is_finished() {
        if Instant::now() >= deadline {
            reader.stop.store(true, Ordering::Release);
            let _ = reader.handle.join();
            warn!("Timed out collecting {} of '{}'", stream, label);
            return None;
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    match reader.handle.join() {
        Ok(Ok(buf)) => Some(buf),
        Ok(Err(err)) => {
            warn!("Failed to read {} of '{}': {}", stream, label, err);
            None
        }
        Err(_) => {
            warn!("Reader thread for {} of '{}' panicked", stream, label);
            None
        }
    }
}

fn finish_readers(
    out: Option<Reader>,
    err: Option<Reader>,
    label: &str,
) -> Option<(Vec<u8>, Vec<u8>)> {
    let deadline = Instant::now() + READER_DRAIN_TIMEOUT;
    let stdout = collect_reader(out, label, "stdout", deadline);
    let stderr = collect_reader(err, label, "stderr", deadline);
    Some((stdout?, stderr?))
}

fn run_with_timeout(
    program: &str,
    args: &[&str],
    timeout: Duration,
    label: &str,
    report_failure: bool,
) -> Option<Output> {
    use std::os::unix::process::CommandExt;
    let mut child = Command::new(program)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        // Own process group, so a timeout also kills any descendants that inherited the pipes.
        .process_group(0)
        .spawn()
        .ok()?;
    let child_pgid = child.id() as hbb_common::libc::pid_t;
    let kill_group = || {
        if unsafe { hbb_common::libc::kill(-child_pgid, hbb_common::libc::SIGKILL) } != 0 {
            let err = std::io::Error::last_os_error();
            if err.raw_os_error() != Some(hbb_common::libc::ESRCH) {
                warn!("Failed to kill process group for '{}': {}", label, err);
            }
        }
    };
    // Drain both pipes while the child runs; otherwise a full pipe blocks it until the timeout.
    let out_reader = child.stdout.take().map(|pipe| spawn_reader(pipe, label));
    let err_reader = child.stderr.take().map(|pipe| spawn_reader(pipe, label));

    let start = Instant::now();
    loop {
        if let Ok(Some(_)) = child.try_wait() {
            // The leader is already reaped here, so its numeric PGID may have been reused by an
            // unrelated process group. Leave surviving writers to the bounded reader timeout.
            break;
        }
        if start.elapsed() >= timeout {
            warn!("{} command timed out after {:?}", label, timeout);
            kill_group();
            // The group signal normally takes the child too; target it separately in case it
            // left its group, then reap it so the reader cleanup below cannot hang on it.
            if let Err(e) = child.kill() {
                if e.raw_os_error() != Some(hbb_common::libc::ESRCH) {
                    warn!("Failed to kill child process for '{}': {}", label, e);
                }
            }
            if let Err(e) = child.wait() {
                warn!("Failed to wait for child process for '{}': {}", label, e);
            }
            let _ = finish_readers(out_reader, err_reader, label);
            return None;
        }
        std::thread::sleep(Duration::from_millis(30));
    }

    let status = match child.wait() {
        Ok(status) => status,
        Err(err) => {
            warn!("Failed to wait for child process for '{}': {}", label, err);
            let _ = finish_readers(out_reader, err_reader, label);
            return None;
        }
    };
    let (stdout, stderr) = finish_readers(out_reader, err_reader, label)?;
    let output = Output {
        status,
        stdout,
        stderr,
    };
    if !output.status.success() {
        if report_failure {
            warn!("{} command failed with status: {}", label, output.status);
        }
        return None;
    }
    Some(output)
}

// There are some limitations with xrandr method:
// 1. It only works when XWayland is running.
// 2. The distro may not have xrandr installed by default.
// 3. xrandr may not report "primary" in its output. eg. openSUSE Leap 15.6 KDE Plasma.
fn try_xrandr_primary() -> Option<String> {
    let output = run_with_timeout("xrandr", &[], COMMAND_TIMEOUT, "xrandr", false)?;
    if !output.status.success() {
        return None;
    }

    let text = String::from_utf8_lossy(&output.stdout);
    for line in text.lines() {
        if line.contains("primary") && line.contains("connected") {
            if let Some(name) = line.split_whitespace().next() {
                return Some(name.to_string());
            }
        }
    }
    None
}

fn try_kscreen_primary() -> Option<String> {
    if !base::platform::linux::is_kde_session() {
        return None;
    }

    let output = run_with_timeout(
        "kscreen-doctor",
        &["-o"],
        COMMAND_TIMEOUT,
        "kscreen-doctor -o",
        true,
    )?;
    if !output.status.success() {
        return None;
    }

    let text = String::from_utf8_lossy(&output.stdout);

    // Remove ANSI color codes
    let re_ansi = Regex::new(r"\x1b\[[0-9;]*m").ok()?;
    let clean_text = re_ansi.replace_all(&text, "");

    // Split the text into blocks, each starting with "Output:".
    // The first element of the split will be empty, so we skip it.
    for block in clean_text.split("Output:").skip(1) {
        // Check if this block describes the primary monitor.
        if block.contains("priority 1") {
            // The monitor name is the second piece of text in the block, after the ID.
            // e.g., " 1 eDP-1 enabled..." -> "eDP-1"
            if let Some(name) = block.split_whitespace().nth(1) {
                return Some(name.to_string());
            }
        }
    }

    None
}

fn try_gdbus_primary() -> Option<String> {
    let output = run_with_timeout(
        "gdbus",
        &[
            "call",
            "--session",
            "--dest",
            "org.gnome.Mutter.DisplayConfig",
            "--object-path",
            "/org/gnome/Mutter/DisplayConfig",
            "--method",
            "org.gnome.Mutter.DisplayConfig.GetCurrentState",
        ],
        COMMAND_TIMEOUT,
        "gdbus DisplayConfig.GetCurrentState",
        true,
    )?;

    if !output.status.success() {
        return None;
    }

    let text = String::from_utf8_lossy(&output.stdout);

    // Match logical monitor entries with primary=true
    // Pattern: (x, y, scale, transform, true, [('connector-name', ...), ...], ...)
    // Use regex to find entries where 5th field is true, then extract connector name
    // Example matched text: "(0, 0, 1.5, 0, true, [('HDMI-1', 'MHH', 'Monitor', '0x00000000')], ...)"
    let re = Regex::new(r"\([^()]*,\s*true,\s*\[\('([^']+)'").ok()?;

    if let Some(captures) = re.captures(&text) {
        return captures.get(1).map(|m| m.as_str().to_string());
    }

    None
}

fn get_primary_monitor() -> Option<String> {
    try_xrandr_primary()
        .or_else(try_kscreen_primary)
        .or_else(try_gdbus_primary)
}

#[cfg(feature = "drm")]
fn lookup_allowed(failed_at: Option<Instant>, now: Instant) -> bool {
    failed_at.map_or(true, |at| {
        now.saturating_duration_since(at) >= FAILED_LOOKUP_BACKOFF
    })
}

#[cfg(feature = "drm")]
fn backed_off() -> bool {
    let failed_at = *LAST_FAILED_LOOKUP.lock().unwrap();
    !lookup_allowed(failed_at, Instant::now())
}

// Mirrors the probe module's gate, latch included: connecting consumes WAYLAND_SOCKET, so a
// once-named endpoint must stay named for the life of the process.
#[cfg(feature = "drm")]
fn endpoint_named() -> bool {
    use std::sync::atomic::{AtomicBool, Ordering};
    static WAS_NAMED: AtomicBool = AtomicBool::new(false);
    let named = ["WAYLAND_DISPLAY", "WAYLAND_SOCKET"]
        .iter()
        .any(|key| std::env::var_os(key).is_some_and(|value| !value.is_empty()));
    if named {
        WAS_NAMED.store(true, Ordering::Release);
    }
    WAS_NAMED.load(Ordering::Acquire)
}

// Enumerates and keeps the failure stamp current. Suppresses nothing itself: one-shot callers
// (session init, pipewire) must always get a fresh read, or a transient failure latches.
fn enumerate_displays() -> hbb_common::ResultType<Vec<WaylandDisplayInfo>> {
    // Read before connecting, which consumes WAYLAND_SOCKET.
    #[cfg(feature = "drm")]
    let named = endpoint_named();
    let probed = get_wayland_displays();
    // Only the failure that would fork stamps; a named endpoint fails cheaply in-process.
    #[cfg(feature = "drm")]
    {
        *LAST_FAILED_LOOKUP.lock().unwrap() = (probed.is_err() && !named).then(Instant::now);
        if let Err(err) = &probed {
            if !LOOKUP_FAILURE_WARNED.swap(true, std::sync::atomic::Ordering::Relaxed) {
                warn!("Failed to get wayland displays: {}", err);
            }
        } else {
            LOOKUP_FAILURE_WARNED.store(false, std::sync::atomic::Ordering::Relaxed);
        }
    }
    probed
}

// True when a lookup now could neither hit the cache nor probe. Pollers skip their turn on
// it and keep their last published state; one-shot callers must not consult it.
#[cfg(feature = "drm")]
pub fn wayland_lookup_suppressed() -> bool {
    DISPLAYS.lock().unwrap().is_none() && backed_off()
}

// Whether any failure stamp exists, expired or not: pollers use it to tell a first failure
// from one that has already persisted across a backoff.
#[cfg(feature = "drm")]
pub fn wayland_failure_stamped() -> bool {
    LAST_FAILED_LOOKUP.lock().unwrap().is_some()
}

pub fn get_displays() -> Arc<Displays> {
    let mut lock = DISPLAYS.lock().unwrap();
    match lock.as_ref() {
        Some(displays) => displays.clone(),
        None => match enumerate_displays() {
            Ok(displays) => {
                let mut primary_index = None;
                if let Some(name) = get_primary_monitor() {
                    for (i, display) in displays.iter().enumerate() {
                        if display.name == name {
                            primary_index = Some(i);
                            break;
                        }
                    }
                };
                if primary_index.is_none() {
                    for (i, display) in displays.iter().enumerate() {
                        if display.x == 0 && display.y == 0 {
                            primary_index = Some(i);
                            break;
                        }
                    }
                }
                let displays = Arc::new(Displays {
                    primary: primary_index.unwrap_or(0),
                    displays,
                });
                *lock = Some(displays.clone());
                displays
            }
            Err(_err) => {
                #[cfg(not(feature = "drm"))]
                warn!("Failed to get wayland displays: {}", _err);
                Arc::new(Displays {
                    primary: 0,
                    displays: Vec::new(),
                })
            }
        },
    }
}

#[inline]
pub fn clear_wayland_displays_cache() {
    let _ = DISPLAYS.lock().unwrap().take();
    // The failure stamp survives on purpose: it describes the seat, not the cache, and the
    // capturer rebuild loop clears about once a second.
}

// Bumped ONLY by the layout-drift edge in display_service (its single owner), never by cache
// clears: session inits and hotplug workers clear the cache too, and a bump there tears down
// every OTHER live capturer on a multi-display session. A capturer records this at build and
// treats a later bump as "the layout changed under me, rebuild" — the only trigger a rotation
// has, since it changes neither the CRTC mode nor the framebuffer size (rustdesk#15886).
#[cfg(feature = "drm")]
static SNAPSHOT_GENERATION: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// Whether no snapshot has been cached: the signature of an enumeration that failed at session
/// build (an `Err` is deliberately not cached), as opposed to a session that started healthy.
#[cfg(feature = "drm")]
pub fn wayland_snapshot_missing() -> bool {
    DISPLAYS.lock().unwrap().is_none()
}

#[cfg(feature = "drm")]
pub fn bump_layout_generation() {
    SNAPSHOT_GENERATION.fetch_add(1, std::sync::atomic::Ordering::Release);
}

#[cfg(feature = "drm")]
pub fn wayland_snapshot_generation() -> u64 {
    SNAPSHOT_GENERATION.load(std::sync::atomic::Ordering::Acquire)
}

// Return (min_x, max_x, min_y, max_y)
pub fn get_desktop_rect_for_uinput() -> Option<(i32, i32, i32, i32)> {
    let wayland_displays = get_displays();
    desktop_rect_of(&wayland_displays.displays)
}

// The desktop rect and per-display logical rects, read live from the compositor in a single
// roundtrip (drm builds may skip a turn during the failure backoff). Skips the displays cache
// and the primary-monitor detection, cheap enough to poll. rustdesk/rustdesk#15601
pub fn get_layout_for_uinput_live() -> Option<((i32, i32, i32, i32), Vec<DisplayRect>)> {
    #[cfg(feature = "drm")]
    if backed_off() {
        return None;
    }
    match enumerate_displays() {
        Ok(displays) => {
            desktop_rect_of(&displays).map(|rect| (rect, logical_rects_of(&displays)))
        }
        Err(_err) => {
            #[cfg(not(feature = "drm"))]
            warn!("Failed to get wayland displays: {}", _err);
            None
        }
    }
}

fn desktop_rect_of(displays: &[WaylandDisplayInfo]) -> Option<(i32, i32, i32, i32)> {
    if displays.is_empty() {
        return None;
    }

    // For compatibility, if only one display, we use the physical size for `uinput`.
    // Otherwise, we use the logical size for `uinput`.
    if displays.len() == 1 {
        let d = &displays[0];
        let (w, h) = oriented_physical(d);
        return Some((d.x, d.x + w, d.y, d.y + h));
    }

    let mut min_x = i32::MAX;
    let mut min_y = i32::MAX;
    let mut max_x = i32::MIN;
    let mut max_y = i32::MIN;
    for d in displays.iter() {
        min_x = min_x.min(d.x);
        min_y = min_y.min(d.y);
        let size = if let Some(logical_size) = d.logical_size {
            logical_size
        } else if d.transform == 90 || d.transform == 270 {
            oriented_physical(d)
        } else {
            // When `logical_size` is None, we cannot obtain the correct desktop rectangle.
            // This may occur if the Wayland compositor does not provide logical size information,
            // or if display information is incomplete. We fall back to physical size, which provides
            // usable dimensions, but may not always be correct depending on compositor behavior.
            // Warn only once, the live path polls this while a session is active.
            if !MISSING_LOGICAL_SIZE_WARNED.swap(true, std::sync::atomic::Ordering::Relaxed) {
                warn!(
                    "Display at ({}, {}) is missing logical_size; falling back to physical size ({}, {}).",
                    d.x, d.y, d.width, d.height
                );
            }
            (d.width, d.height)
        };
        max_x = max_x.max(d.x + size.0);
        max_y = max_y.max(d.y + size.1);
    }
    Some((min_x, max_x, min_y, max_y))
}

/// One display's logical rectangle in the desktop coordinate space the client uses:
/// logical origin plus logical size, falling back to physical size when the compositor
/// reports no logical size (matching `desktop_rect_of`).
#[derive(Clone, Debug, PartialEq)]
pub struct DisplayRect {
    pub name: String,
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
    // Carried so the drift comparison sees 0<->180 and 90<->270 flips, whose rects are
    // otherwise identical; the remap itself matches by name and containment, never by this.
    pub transform: i32,
}

/// Physical size in delivered orientation: a 90/270 output scans out WxH but is captured,
/// advertised and pointed at as HxW.
fn oriented_physical(d: &WaylandDisplayInfo) -> (i32, i32) {
    if d.transform == 90 || d.transform == 270 {
        (d.height, d.width)
    } else {
        (d.width, d.height)
    }
}

/// The logical rectangles of a display list, for a caller that already has the list.
pub fn logical_rects_of_displays(displays: &[WaylandDisplayInfo]) -> Vec<DisplayRect> {
    logical_rects_of(displays)
}

fn logical_rects_of(displays: &[WaylandDisplayInfo]) -> Vec<DisplayRect> {
    // Match `desktop_rect_of`: a single display uses its physical size (its scale is
    // reported as 1.0 to the client), multiple displays use logical size. This keeps a
    // single display a no-op for the remap (its origin never shifts) and keeps the rects
    // in the same coordinate space the client's coordinates are expressed in.
    let single = displays.len() == 1;
    displays
        .iter()
        .map(|d| {
            let (w, h) = if single {
                oriented_physical(d)
            } else {
                d.logical_size.unwrap_or_else(|| oriented_physical(d))
            };
            DisplayRect {
                name: d.name.clone(),
                x: d.x,
                y: d.y,
                w,
                h,
                transform: d.transform,
            }
        })
        .collect()
}

// Per-display logical rects from the cached init snapshot. The client's injected
// coordinates are `local + origin` in this layout, so it is the baseline to map from.
pub fn get_display_rects_for_uinput() -> Vec<DisplayRect> {
    logical_rects_of(&get_displays().displays)
}

/// Remap an injected coordinate from the layout the client still believes in
/// (`baseline`, captured at session init) to the current compositor layout (`live`).
///
/// A single-display client sends whole-desktop coordinates: `local + baseline_origin[d]`
/// for whichever display `d` it is following. If that display's origin or logical size
/// has since changed (e.g. another monitor was rescaled, shifting this one), the
/// coordinate lands offset. We find the baseline display the point falls in, then map
/// the point into the same display's live rectangle, matched by connector name (or, when
/// the compositor reports no names, by index while the display count is unchanged).
///
/// Returns the input unchanged when the point is outside every baseline display or the
/// matched display is gone, so a failed match never moves the cursor further off than
/// leaving it alone. https://github.com/rustdesk/rustdesk/issues/15601
pub fn remap_to_live_layout(
    x: i32,
    y: i32,
    baseline: &[DisplayRect],
    live: &[DisplayRect],
) -> (i32, i32) {
    let Some((bi, b)) = baseline
        .iter()
        .enumerate()
        .find(|(_, r)| x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h)
    else {
        return (x, y);
    };
    let matched = if b.name.is_empty() {
        // Nameless compositor: index-match, but only while the count is unchanged. A
        // named display that is simply gone from the live layout must fall through to
        // "unchanged" below, not get index-matched to whatever now sits at its index.
        if baseline.len() == live.len() {
            live.get(bi)
        } else {
            None
        }
    } else {
        live.iter().find(|r| r.name == b.name)
    };
    let Some(l) = matched else {
        return (x, y);
    };
    // Map the point into the live rectangle, preserving position within the display so a
    // scale change on the followed display itself is corrected too, not only a shift.
    // Scale by (extent - 1) so both endpoints land exactly: the client clamps its
    // coordinate to `[origin, origin + w - 1]`, and mapping that span to the live span's
    // `[0, w' - 1]` keeps the far edge reachable (hot corners) in both directions, and
    // stays an exact shift when the size is unchanged.
    let nx = map_axis(x, b.x, b.w, l.x, l.w);
    let ny = map_axis(y, b.y, b.h, l.y, l.h);
    (nx, ny)
}

fn map_axis(v: i32, base_origin: i32, base_extent: i32, live_origin: i32, live_extent: i32) -> i32 {
    if base_extent <= 1 || live_extent <= 1 {
        return live_origin;
    }
    live_origin + ((v - base_origin) as i64 * (live_extent - 1) as i64 / (base_extent - 1) as i64) as i32
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn run_with_timeout_drains_output_larger_than_a_pipe() {
        let output = run_with_timeout(
            "sh",
            &["-c", "yes a | head -c 200000"],
            Duration::from_secs(2),
            "drain-test",
            true,
        )
        .expect("command filling its stdout pipe must not time out");
        assert_eq!(output.stdout.len(), 200000);
    }

    #[test]
    fn run_with_timeout_kills_descendants_and_bounds_reader_cleanup() {
        let start = Instant::now();
        let output = run_with_timeout(
            "sh",
            &["-c", "sleep 10 & wait"],
            Duration::from_millis(100),
            "descendant-test",
            true,
        );
        assert!(output.is_none());
        assert!(
            start.elapsed() < Duration::from_secs(5),
            "a descendant holding the output pipe must not block reader cleanup"
        );
    }

    fn display(
        x: i32,
        y: i32,
        width: i32,
        height: i32,
        logical_size: Option<(i32, i32)>,
    ) -> WaylandDisplayInfo {
        WaylandDisplayInfo {
            name: "".to_owned(),
            x,
            y,
            width,
            height,
            logical_size,
            refresh_rate: 60,
            transform: 0,
        }
    }

    #[test]
    fn test_desktop_rect_single_display_uses_physical_size() {
        let displays = [display(0, 0, 2880, 1800, Some((1859, 1162)))];
        assert_eq!(desktop_rect_of(&displays), Some((0, 2880, 0, 1800)));
    }

    #[test]
    fn test_desktop_rect_multi_display_uses_logical_size() {
        // Laptop panel at 155% below two stacked externals at 100%.
        let displays = [
            display(0, 718, 2880, 1800, Some((1859, 1162))),
            display(1859, 0, 1920, 1080, Some((1920, 1080))),
            display(1859, 1080, 1920, 1080, Some((1920, 1080))),
        ];
        assert_eq!(desktop_rect_of(&displays), Some((0, 3779, 0, 2160)));
    }

    #[test]
    fn a_single_rotated_display_swaps_the_uinput_rect() {
        // Review finding 1 on rustdesk#15889: the single-display branch served the unrotated
        // mode, so the pointer could not reach ~44% of a portrait screen.
        let mut d = display(0, 0, 1920, 1080, None);
        d.transform = 90;
        assert_eq!(desktop_rect_of(&[d.clone()]), Some((0, 1080, 0, 1920)));
        let rects = logical_rects_of(&[d]);
        assert_eq!((rects[0].w, rects[0].h), (1080, 1920));
    }

    fn rect(name: &str, x: i32, y: i32, w: i32, h: i32) -> DisplayRect {
        DisplayRect {
            name: name.to_owned(),
            x,
            y,
            w,
            h,
            transform: 0,
        }
    }

    // The reported failure: connect to the second display, rescale the primary.
    // Baseline: two 2560-wide displays side by side, both at 100%.
    // Live: the primary (DP-1) rescaled to 125% -> 2048 logical wide, so the second
    // display (DP-2) shifts left from x=2560 to x=2048. A client following DP-2 keeps
    // sending coordinates offset by DP-2's old origin (2560).
    #[test]
    fn test_remap_primary_rescale_shifts_second_display() {
        let baseline = [
            rect("DP-1", 0, 0, 2560, 1440),
            rect("DP-2", 2560, 0, 2560, 1440),
        ];
        let live = [
            rect("DP-1", 0, 0, 2048, 1440),
            rect("DP-2", 2048, 0, 2560, 1440),
        ];
        // Top-left of DP-2: client sends (2560, 0), should land at live DP-2 origin.
        assert_eq!(remap_to_live_layout(2560, 0, &baseline, &live), (2048, 0));
        // Middle of DP-2 keeps its fractional position.
        assert_eq!(
            remap_to_live_layout(3840, 720, &baseline, &live),
            (3328, 720)
        );
    }

    // The far edge of the followed display stays reachable when it is enlarged, so hot
    // corners keep working. Baseline DP-1 is 2048 wide, live DP-1 is 2560 wide; the
    // client's last column (2047) must map to the live last column (2559), not 2558.
    #[test]
    fn test_remap_enlarged_display_reaches_far_edge() {
        let baseline = [rect("DP-1", 0, 0, 2048, 1440), rect("DP-2", 2048, 0, 1920, 1080)];
        let live = [rect("DP-1", 0, 0, 2560, 1440), rect("DP-2", 2560, 0, 1920, 1080)];
        assert_eq!(remap_to_live_layout(2047, 0, &baseline, &live), (2559, 0));
        assert_eq!(remap_to_live_layout(0, 0, &baseline, &live), (0, 0));
    }

    // A single display uses physical size in both baseline and live (scale reported as
    // 1.0), so it never drifts and the remap is a no-op even across a rescale.
    #[test]
    fn test_logical_rects_single_display_uses_physical() {
        let displays = [display(0, 0, 2560, 1440, Some((2048, 1152)))];
        assert_eq!(
            logical_rects_of(&displays),
            vec![rect("", 0, 0, 2560, 1440)]
        );
    }
}
