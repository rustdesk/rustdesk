#[cfg(not(target_os = "android"))]
use arboard::{ClipboardData, ClipboardFormat};
#[cfg(target_os = "linux")]
use arboard::{LinuxClipboardKind, SetExtLinux};
use hbb_common::{bail, log, ResultType};
use base::message_proto::*;
use std::{
    io::{self, Read},
    sync::{
        atomic::{AtomicUsize, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};

pub const CLIPBOARD_NAME: &'static str = "clipboard";
#[cfg(feature = "unix-file-copy-paste")]
pub const FILE_CLIPBOARD_NAME: &'static str = "file-clipboard";
pub const CLIPBOARD_INTERVAL: u64 = 333;

pub const OPTION_ALLOW_SYNC_CLIPBOARD_BETWEEN_SESSIONS: &str =
    "allow-sync-clipboard-between-sessions";

#[cfg(all(feature = "flutter", not(any(target_os = "android", target_os = "ios"))))]
pub fn is_sync_clipboard_between_sessions_enabled() -> bool {
    hbb_common::config::option2bool(
        OPTION_ALLOW_SYNC_CLIPBOARD_BETWEEN_SESSIONS,
        &hbb_common::config::LocalConfig::get_option(OPTION_ALLOW_SYNC_CLIPBOARD_BETWEEN_SESSIONS),
    )
}

// This format is used to store the flag in the clipboard.
const RUSTDESK_CLIPBOARD_OWNER_FORMAT: &'static str = "dyn.com.rustdesk.owner";

// Add special format for Excel XML Spreadsheet
const CLIPBOARD_FORMAT_EXCEL_XML_SPREADSHEET: &'static str = "XML Spreadsheet";

#[cfg(not(target_os = "android"))]
lazy_static::lazy_static! {
    static ref ARBOARD_MTX: Arc<Mutex<()>> = Arc::new(Mutex::new(()));
    // For updating in server and getting content in cm.
    // Clipboard on Linux is "server--clients" mode.
    // The clipboard content is owned by the server and passed to the clients when requested.
    // Plain text is the only exception, it does not require the server to be present.
    static ref CLIPBOARD_CTX: Arc<Mutex<Option<ClipboardContext>>> = Arc::new(Mutex::new(None));
}

#[cfg(not(target_os = "android"))]
const CLIPBOARD_GET_MAX_RETRY: usize = 3;
#[cfg(not(target_os = "android"))]
const CLIPBOARD_GET_RETRY_INTERVAL_DUR: Duration = Duration::from_millis(33);

#[cfg(not(target_os = "android"))]
fn valid_rgba_dimensions(width: i32, height: i32, data_len: usize) -> Option<(usize, usize)> {
    let width = usize::try_from(width).ok()?;
    let height = usize::try_from(height).ok()?;
    if width == 0 || height == 0 {
        return None;
    }
    let expected_len = width.checked_mul(height)?.checked_mul(4)?;
    (data_len == expected_len).then_some((width, height))
}

#[cfg(not(target_os = "android"))]
const SUPPORTED_FORMATS: &[ClipboardFormat] = &[
    ClipboardFormat::Text,
    ClipboardFormat::Html,
    ClipboardFormat::Rtf,
    ClipboardFormat::ImageRgba,
    ClipboardFormat::ImagePng,
    ClipboardFormat::ImageSvg,
    #[cfg(feature = "unix-file-copy-paste")]
    ClipboardFormat::FileUrl,
    ClipboardFormat::Special(CLIPBOARD_FORMAT_EXCEL_XML_SPREADSHEET),
    ClipboardFormat::Special(RUSTDESK_CLIPBOARD_OWNER_FORMAT),
];

#[cfg(not(target_os = "android"))]
pub fn check_clipboard(
    ctx: &mut Option<ClipboardContext>,
    side: ClipboardSide,
    force: bool,
) -> Option<Message> {
    let (msg, _) = read_clipboard_message(ctx, side, force)?;
    Some(msg)
}

/// Apps that copy through OLE, such as WinForms `Clipboard.SetImage` and PowerShell
/// `Set-Clipboard`, change the clipboard two or three times per copy: `OleSetClipboard` offers
/// the formats, then `OleFlushClipboard` renders them. Reading at every change sends the copy
/// more than once, and opening the clipboard before the app has flushed makes its copy fail
/// ("Requested Clipboard operation did not succeed").
///
/// Returns the clipboard sequence number to read at, or `None` to skip this change: `last_read`
/// already read it, or another writer took over during the wait and the notification of its change
/// reads it. While OLE owns the clipboard, this waits until the clipboard has been closed and
/// unchanged for `CLIPBOARD_SETTLE`, at most `MAX_WAIT`; any other owner, and a copy with files, is
/// read at once, as before.
#[cfg(target_os = "windows")]
pub fn settled_clipboard_seq(last_read: u32) -> Option<u32> {
    const CLIPBOARD_SETTLE: Duration = Duration::from_millis(200);
    const POLL: Duration = Duration::from_millis(20);
    const MAX_WAIT: Duration = Duration::from_secs(2);
    use std::time::Instant;
    use winapi::um::winuser::{
        GetClipboardSequenceNumber, GetOpenClipboardWindow, IsClipboardFormatAvailable, CF_HDROP,
    };
    // 0 means the sequence number is not available; read every change then.
    let mut seq = unsafe { GetClipboardSequenceNumber() };
    if seq != 0 && seq == last_read {
        return None;
    }
    // The file clipboard sends a file copy at once. Its text, sent later, would replace the files
    // on the peer.
    let has_files = || unsafe { IsClipboardFormatAvailable(CF_HDROP) } != 0;
    if has_files() {
        return Some(seq);
    }
    let start = Instant::now();
    let mut settled_from = start;
    while is_ole_clipboard_owner() {
        if settled_from.elapsed() >= CLIPBOARD_SETTLE || start.elapsed() >= MAX_WAIT {
            return Some(seq);
        }
        std::thread::sleep(POLL);
        let now = unsafe { GetClipboardSequenceNumber() };
        // A number seen after a takeover, or with files on offer, belongs to a new copy.
        if !is_ole_clipboard_owner() || has_files() {
            break;
        }
        // OleFlushClipboard keeps the clipboard open while it renders, without a new number.
        if now != seq || !unsafe { GetOpenClipboardWindow() }.is_null() {
            seq = now;
            settled_from = Instant::now();
        }
    }
    // A new copy is read by its own notification. Otherwise the OLE owner went away, or offered
    // files, without changing the clipboard.
    (unsafe { GetClipboardSequenceNumber() } == seq).then_some(seq)
}

#[cfg(target_os = "windows")]
fn is_ole_clipboard_owner() -> bool {
    use winapi::um::winuser::{GetClassNameW, GetClipboardOwner};
    let owner = unsafe { GetClipboardOwner() };
    if owner.is_null() {
        return false;
    }
    let mut class = [0u16; 32];
    let len = unsafe { GetClassNameW(owner, class.as_mut_ptr(), class.len() as _) };
    len > 0 && String::from_utf16_lossy(&class[..len as usize]) == "CLIPBRDWNDCLASS"
}

#[cfg(target_os = "linux")]
pub fn peek_clipboard(
    ctx: &mut Option<ClipboardContext>,
    side: ClipboardSide,
    force: bool,
) -> Option<Message> {
    let (msg, _) = read_clipboard_message(ctx, side, force)?;
    Some(msg)
}

#[cfg(not(target_os = "android"))]
fn read_clipboard_message(
    ctx: &mut Option<ClipboardContext>,
    side: ClipboardSide,
    force: bool,
) -> Option<(Message, MultiClipboards)> {
    if ctx.is_none() {
        *ctx = ClipboardContext::new().ok();
    }
    let ctx2 = ctx.as_mut()?;
    match ctx2.get(side, force) {
        Ok(content) => {
            if !content.is_empty() {
                let mut msg = Message::new();
                let clipboards = proto::create_multi_clipboards(content);
                msg.set_multi_clipboards(clipboards.clone());
                return Some((msg, clipboards));
            }
        }
        Err(e) => {
            log::error!("Failed to get clipboard content. {}", e);
        }
    }
    None
}

#[cfg(all(feature = "unix-file-copy-paste", target_os = "macos"))]
pub fn is_file_url_set_by_rustdesk(url: &Vec<String>) -> bool {
    if url.len() != 1 {
        return false;
    }
    url.iter()
        .next()
        .map(|s| {
            // `.rustdesk_<uuid>` in the per-user temporary folder, see `placeholder_dir()`.
            s.rsplit('/')
                .next()
                .and_then(|name| name.strip_prefix(".rustdesk_"))
                .map_or(false, |id| id.parse::<uuid::Uuid>().is_ok())
        })
        .unwrap_or(false)
}

#[cfg(all(test, feature = "unix-file-copy-paste", target_os = "macos"))]
mod placeholder_url_tests {
    use super::is_file_url_set_by_rustdesk;

    #[test]
    fn placeholder_in_user_temp_dir_is_not_synced_back() {
        let url = format!(
            "file:////var/folders/ab/cd/T/.rustdesk_{}",
            uuid::Uuid::new_v4()
        );
        assert!(is_file_url_set_by_rustdesk(&vec![url.clone()]));
        assert!(is_file_url_set_by_rustdesk(&vec![url[7..].to_string()]));
        assert!(!is_file_url_set_by_rustdesk(&vec![
            "file:///Users/me/report.pdf".to_string()
        ]));
    }
}

#[cfg(feature = "unix-file-copy-paste")]
pub fn check_clipboard_files(
    ctx: &mut Option<ClipboardContext>,
    side: ClipboardSide,
    force: bool,
) -> Option<Vec<String>> {
    if ctx.is_none() {
        *ctx = ClipboardContext::new().ok();
    }
    let ctx2 = ctx.as_mut()?;
    match ctx2.get_files(side, force) {
        Ok(Some(urls)) => {
            if !urls.is_empty() {
                return Some(urls);
            }
        }
        Err(e) => {
            log::error!("Failed to get clipboard file urls. {}", e);
        }
        _ => {}
    }
    None
}

#[cfg(all(target_os = "linux", feature = "unix-file-copy-paste"))]
pub fn update_clipboard_files(files: Vec<String>, side: ClipboardSide) {
    if !files.is_empty() {
        std::thread::spawn(move || {
            do_update_clipboard_(vec![ClipboardData::FileUrl(files)], side);
        });
    }
}

#[cfg(feature = "unix-file-copy-paste")]
pub fn try_empty_clipboard_files(_side: ClipboardSide, _conn_id: i32) {
    std::thread::spawn(move || {
        if let Err(e) = try_empty_clipboard_files_sync(_side, _conn_id) {
            log::error!("Failed to empty clipboard files: {}", e);
        }
    });
}

#[cfg(feature = "unix-file-copy-paste")]
pub fn try_empty_clipboard_files_sync(_side: ClipboardSide, _conn_id: i32) -> ResultType<()> {
    let mut ctx = CLIPBOARD_CTX.lock().unwrap();
    if ctx.is_none() {
        match ClipboardContext::new() {
            Ok(x) => {
                *ctx = Some(x);
            }
            Err(e) => {
                log::error!("Failed to create clipboard context: {}", e);
                bail!("Failed to create clipboard context: {}", e);
            }
        }
    }
    #[allow(unused_mut)]
    if let Some(mut ctx) = ctx.as_mut() {
        #[cfg(target_os = "linux")]
        {
            use clipboard::platform::unix;
            if unix::fuse::empty_local_files(_side == ClipboardSide::Client, _conn_id) {
                ctx.try_empty_clipboard_files(_side);
            }
        }
        #[cfg(target_os = "macos")]
        {
            ctx.try_empty_clipboard_files(_side);
            // No need to make sure the context is enabled.
            clipboard::ContextSend::proc(|context| -> ResultType<()> {
                if !context.empty_clipboard(_conn_id)? {
                    bail!("Failed to empty clipboard files for conn_id {}", _conn_id);
                }
                Ok(())
            })?;
        }
    }
    Ok(())
}

#[cfg(target_os = "windows")]
pub fn try_empty_clipboard_files(side: ClipboardSide, conn_id: i32) {
    log::debug!("try to empty {} cliprdr for conn_id {}", side, conn_id);
    let _ = clipboard::ContextSend::proc(|context| -> ResultType<()> {
        context.empty_clipboard(conn_id)?;
        Ok(())
    });
}

#[cfg(target_os = "windows")]
pub fn check_clipboard_cm() -> ResultType<MultiClipboards> {
    let mut ctx = CLIPBOARD_CTX.lock().unwrap();
    if ctx.is_none() {
        match ClipboardContext::new() {
            Ok(x) => {
                *ctx = Some(x);
            }
            Err(e) => {
                hbb_common::bail!("Failed to create clipboard context: {}", e);
            }
        }
    }
    if let Some(ctx) = ctx.as_mut() {
        let content = ctx.get(ClipboardSide::Host, false)?;
        let clipboards = proto::create_multi_clipboards(content);
        Ok(clipboards)
    } else {
        hbb_common::bail!("Failed to create clipboard context");
    }
}

struct ClipboardReservation<'a> {
    available: &'a AtomicUsize,
    bytes: usize,
}

impl Drop for ClipboardReservation<'_> {
    fn drop(&mut self) {
        self.available.fetch_add(self.bytes, Ordering::Relaxed);
    }
}

fn decompressed_size(content: &[u8], limit: usize) -> ResultType<usize> {
    use zstd::zstd_safe::{find_frame_compressed_size, get_frame_content_size};

    // RustDesk sends one sized frame. A header only describes the first frame.
    let size = match get_frame_content_size(content) {
        Ok(Some(size)) if find_frame_compressed_size(content) == Ok(content.len()) => size,
        _ => {
            // Count unsized or concatenated frames without growing an output buffer.
            // Cap the decoder's own history at 8 MiB (RustDesk level 3 uses up to 2 MiB).
            let mut decoder = zstd::Decoder::with_buffer(content)?;
            decoder.window_log_max(23)?;
            io::copy(&mut decoder.take(limit as u64 + 1), &mut io::sink())?
        }
    };
    Ok(usize::try_from(size)?)
}

fn decode_clipboards(
    clipboards: Vec<Clipboard>,
    message_limit: usize,
    available: &AtomicUsize,
) -> ResultType<(Vec<Clipboard>, ClipboardReservation<'_>)> {
    const MAX_DECOMPRESSED_ENTRY: usize = 256 * 1024 * 1024;
    let mut sizes = Vec::new();
    sizes.try_reserve_exact(clipboards.len())?;
    let mut total = 0;
    for cb in &clipboards {
        let limit = message_limit - total;
        let size = if cb.compress {
            match decompressed_size(&cb.content, MAX_DECOMPRESSED_ENTRY) {
                Ok(size) if size <= MAX_DECOMPRESSED_ENTRY => size,
                // Keep other formats, such as the PNG fallback for oversized RGBA.
                _ => 0,
            }
        } else {
            cb.content.len()
        };
        if size > limit {
            bail!("clipboard entry exceeds the remaining {limit} bytes");
        }
        total += size;
        sizes.push(size);
    }
    if available
        .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |n| {
            n.checked_sub(total)
        })
        .is_err()
    {
        bail!("too much clipboard data in flight");
    }
    let reservation = ClipboardReservation {
        available,
        bytes: total,
    };
    let mut decoded = clipboards;
    for (cb, size) in decoded.iter_mut().zip(sizes) {
        if cb.compress {
            let mut data = Vec::new();
            data.try_reserve_exact(size)?;
            cb.content = if size > 0
                && zstd::bulk::Decompressor::new()
                    .and_then(|mut d| d.decompress_to_buffer(&cb.content, &mut data))
                    .is_ok_and(|n| n == size)
            {
                data.into()
            } else {
                Default::default()
            };
            cb.compress = false;
        }
    }
    Ok((decoded, reservation))
}

fn decode_received_clipboards(
    clipboards: Vec<Clipboard>,
) -> Option<(Vec<Clipboard>, ClipboardReservation<'static>)> {
    // A copy can carry 256 MiB of RGBA and a similarly sized PNG, plus other formats.
    const MESSAGE_LIMIT: usize = 544 * 1024 * 1024;
    // Leave room for two concurrent 8K copies with both image formats.
    static AVAILABLE: AtomicUsize = AtomicUsize::new(576 * 1024 * 1024);
    match decode_clipboards(clipboards, MESSAGE_LIMIT, &AVAILABLE) {
        Ok(decoded) => Some(decoded),
        Err(err) => {
            hbb_common::throttled_log!(
                Duration::from_secs(60),
                warn,
                "Dropping clipboard message: {err}"
            );
            None
        }
    }
}

#[cfg(not(target_os = "android"))]
fn update_clipboard_(multi_clipboards: Vec<Clipboard>, side: ClipboardSide) {
    let Some((multi_clipboards, _reservation)) = decode_received_clipboards(multi_clipboards)
    else {
        return;
    };
    let to_update_data = proto::from_multi_clipboards(multi_clipboards);
    if to_update_data.is_empty() {
        return;
    }
    do_update_clipboard_(to_update_data, side);
}

#[cfg(not(target_os = "android"))]
fn do_update_clipboard_(mut to_update_data: Vec<ClipboardData>, side: ClipboardSide) {
    let mut ctx = CLIPBOARD_CTX.lock().unwrap();
    if ctx.is_none() {
        match ClipboardContext::new() {
            Ok(x) => {
                *ctx = Some(x);
            }
            Err(e) => {
                log::error!("Failed to create clipboard context: {}", e);
                return;
            }
        }
    }
    if let Some(ctx) = ctx.as_mut() {
        #[cfg(target_os = "linux")]
        keep_first_image(&mut to_update_data);
        to_update_data = append_owner_marker(to_update_data, side);
        if let Err(e) = ctx.set(&to_update_data) {
            log::debug!("Failed to set clipboard: {}", e);
        } else {
            log::debug!("{} updated on {}", CLIPBOARD_NAME, side);
        }
    }
}

#[cfg(not(target_os = "android"))]
fn append_owner_marker(mut data: Vec<ClipboardData>, side: ClipboardSide) -> Vec<ClipboardData> {
    let marker = ClipboardData::Special((
        RUSTDESK_CLIPBOARD_OWNER_FORMAT.to_owned(),
        side.get_owner_data(),
    ));
    // The Windows setter stops at the first format it fails to write, so a marker placed
    // last can be skipped, leaving content RustDesk no longer recognizes as its own.
    #[cfg(target_os = "windows")]
    data.insert(0, marker);
    #[cfg(not(target_os = "windows"))]
    data.push(marker);
    data
}

// A peer sends a copied image as both RGBA and PNG. arboard on Linux turns each into an
// `image/png` entry and serves only the first. X11 lists that target twice, so apps may paste
// the image twice. Dropping the later entry leaves every byte an app can read unchanged.
//
// Windows needs no filter: a format exists once on its clipboard, so the PNG only replaces the
// `image/png` written from the RGBA, and the RGBA still provides the CF_DIBV5 that many apps
// read alone. macOS needs none either: arboard writes an RGBA and a complete PNG of the same
// size into one pasteboard item, so apps paste the image once.
#[cfg(target_os = "linux")]
fn keep_first_image(data: &mut Vec<ClipboardData>) {
    let mut seen = false;
    data.retain(|c| {
        let image = matches!(
            c,
            ClipboardData::Image(arboard::ImageData::Rgba(_) | arboard::ImageData::Png(_))
        );
        let keep = !(image && seen);
        seen |= image;
        keep
    });
}

#[cfg(target_os = "linux")]
pub fn set_text_clipboard_with_owner_sync(text: &str, side: ClipboardSide) -> ResultType<()> {
    let mut ctx = CLIPBOARD_CTX.lock().unwrap();
    if ctx.is_none() {
        *ctx = Some(ClipboardContext::new()?);
    }
    let clipboard_ctx = match ctx.as_mut() {
        Some(ctx) => ctx,
        None => bail!("Failed to create clipboard context"),
    };
    let data = append_owner_marker(vec![ClipboardData::Text(text.to_owned())], side);
    clipboard_ctx.set_with_owner_marker_for_linux(&data)
}

#[cfg(not(target_os = "android"))]
pub fn update_clipboard(multi_clipboards: Vec<Clipboard>, side: ClipboardSide) {
    std::thread::spawn(move || {
        update_clipboard_(multi_clipboards, side);
    });
}

// The controlled side can send back the content it has just received: it writes the content to
// its clipboard and reads it again whenever the owner marker is missing or unreadable. Applying
// such a rebound takes the clipboard from the application that copied it, which breaks copy and
// paste in applications like Excel. Decide on what was actually sent instead of on the marker,
// which any process can rewrite. https://github.com/rustdesk/rustdesk/issues/16291
//
// Only Excel's clipboard content is handled. A copied Excel range carries the "XML Spreadsheet"
// format next to HTML/Text/Rtf and rendered image formats. That XML describes the copied cells
// completely, so when every text-like format comes back unchanged the image formats are
// representations of the same cells and the echo can be dropped even though images are not
// compared. Content copied in other applications is not suppressed.
//
// Windows only: that is where the rebound and the owner-marker failure it works around were
// reproduced.
#[cfg(target_os = "windows")]
const SENT_CLIPBOARDS_MAX: usize = 4;
// Covers a round trip plus the peer's clipboard polling, while a real copy of the same content on
// the peer is only mistaken for an echo within this window.
#[cfg(target_os = "windows")]
const SENT_CLIPBOARDS_TTL: Duration = Duration::from_secs(2);

#[cfg(target_os = "windows")]
#[derive(Default)]
struct SentClipboards {
    // Per-format fingerprints of each send, oldest first.
    records: std::collections::VecDeque<(std::time::Instant, Vec<u64>)>,
}

#[cfg(target_os = "windows")]
impl SentClipboards {
    // Fingerprints are computed by the caller, before the lock is taken.
    fn remember(&mut self, fingerprints: Vec<u64>, now: std::time::Instant) {
        if fingerprints.is_empty() {
            return;
        }
        self.records.push_back((now, fingerprints));
        while self.records.len() > SENT_CLIPBOARDS_MAX {
            self.records.pop_front();
        }
    }

    // Returns the formats that matched when `incoming` came back from what this process sent.
    fn matched_formats(
        &mut self,
        incoming: &[(u64, String)],
        now: std::time::Instant,
    ) -> Option<Vec<String>> {
        self.records
            .retain(|(sent_at, _)| now.saturating_duration_since(*sent_at) < SENT_CLIPBOARDS_TTL);
        if incoming.is_empty() {
            return None;
        }
        // Every incoming format has to match one format of the same send, but not the other way
        // around: a write that fails partway on the peer loses formats from the echo.
        let is_rebound = self.records.iter().any(|(_, sent)| {
            incoming
                .iter()
                .all(|(fingerprint, _)| sent.contains(fingerprint))
        });
        is_rebound.then(|| incoming.iter().map(|(_, name)| name.clone()).collect())
    }
}

#[cfg(target_os = "windows")]
lazy_static::lazy_static! {
    static ref SENT_CLIPBOARDS: Mutex<SentClipboards> = Mutex::new(SentClipboards::default());
}

#[cfg(target_os = "windows")]
fn has_excel_xml_spreadsheet(clipboards: &[Clipboard]) -> bool {
    use base::message_proto::ClipboardFormat as Format;
    clipboards.iter().any(|clipboard| {
        clipboard.format.enum_value() == Ok(Format::Special)
            && clipboard.special_name == CLIPBOARD_FORMAT_EXCEL_XML_SPREADSHEET
    })
}

#[cfg(target_os = "windows")]
fn clipboard_fingerprints(clipboards: &[Clipboard]) -> Vec<(u64, String)> {
    clipboards
        .iter()
        .filter_map(clipboard_fingerprint)
        .collect()
}

// Returns None for the formats that do not take part in the comparison: the owner marker, which is
// stored next to the content, and image/unknown formats, whose representation does not survive the
// write and read-back on the peer.
#[cfg(target_os = "windows")]
fn clipboard_fingerprint(clipboard: &Clipboard) -> Option<(u64, String)> {
    use base::message_proto::ClipboardFormat as Format;
    use std::hash::{Hash, Hasher};

    let name = match clipboard.format.enum_value() {
        Ok(Format::Text) => "Text".to_owned(),
        Ok(Format::Html) => "Html".to_owned(),
        Ok(Format::Rtf) => "Rtf".to_owned(),
        Ok(Format::Special) if clipboard.special_name == RUSTDESK_CLIPBOARD_OWNER_FORMAT => {
            return None
        }
        Ok(Format::Special) => format!("Special({})", clipboard.special_name),
        _ => return None,
    };
    // `compress` is per message, not part of the content's identity.
    let content: std::borrow::Cow<[u8]> = if clipboard.compress {
        hbb_common::compress::decompress(&clipboard.content).into()
    } else {
        (&clipboard.content[..]).into()
    };
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    clipboard.format.value().hash(&mut hasher);
    clipboard.special_name.hash(&mut hasher);
    content.hash(&mut hasher);
    Some((hasher.finish(), name))
}

/// Records the clipboard content about to be sent, so it can be recognized if the peer sends it
/// back. Only Excel content is recorded: see the comment above `SENT_CLIPBOARDS_MAX`.
#[cfg(target_os = "windows")]
pub fn remember_sent_clipboards(msg: &Message) {
    let clipboards: &[Clipboard] = match &msg.union {
        Some(message::Union::Clipboard(clipboard)) => std::slice::from_ref(clipboard),
        Some(message::Union::MultiClipboards(multi_clipboards)) => &multi_clipboards.clipboards,
        _ => return,
    };
    if !has_excel_xml_spreadsheet(clipboards) {
        return;
    }
    let fingerprints = clipboard_fingerprints(clipboards)
        .into_iter()
        .map(|(fingerprint, _)| fingerprint)
        .collect();
    SENT_CLIPBOARDS
        .lock()
        .unwrap()
        .remember(fingerprints, std::time::Instant::now());
}

/// Whether `clipboards` is Excel content this process sent to a peer moments ago.
#[cfg(target_os = "windows")]
pub fn is_recently_sent_clipboards(clipboards: &[Clipboard]) -> bool {
    if !has_excel_xml_spreadsheet(clipboards) {
        return false;
    }
    let incoming = clipboard_fingerprints(clipboards);
    let matched = SENT_CLIPBOARDS
        .lock()
        .unwrap()
        .matched_formats(&incoming, std::time::Instant::now());
    match matched {
        Some(formats) => {
            hbb_common::throttled_log!(
                Duration::from_secs(10),
                debug,
                "Ignored clipboard content sent by this client, matched formats: {}",
                formats.join(", ")
            );
            true
        }
        None => false,
    }
}

#[cfg(not(target_os = "android"))]
pub struct ClipboardContext {
    inner: arboard::Clipboard,
}

#[cfg(not(target_os = "android"))]
#[allow(unreachable_code)]
impl ClipboardContext {
    pub fn new() -> ResultType<ClipboardContext> {
        let board;
        #[cfg(not(target_os = "linux"))]
        {
            board = arboard::Clipboard::new()?;
        }
        #[cfg(target_os = "linux")]
        {
            let mut i = 1;
            loop {
                // Try 5 times to create clipboard
                // Arboard::new() connect to X server or Wayland compositor, which should be OK most times
                // But sometimes, the connection may fail, so we retry here.
                match arboard::Clipboard::new() {
                    Ok(x) => {
                        board = x;
                        break;
                    }
                    Err(e) => {
                        if i == 5 {
                            return Err(e.into());
                        } else {
                            std::thread::sleep(std::time::Duration::from_millis(30 * i));
                        }
                    }
                }
                i += 1;
            }
        }

        Ok(ClipboardContext { inner: board })
    }

    fn get_formats(&mut self, formats: &[ClipboardFormat]) -> ResultType<Vec<ClipboardData>> {
        // If there're multiple threads or processes trying to access the clipboard at the same time,
        // the previous clipboard owner will fail to access the clipboard.
        // `GetLastError()` will return `ERROR_CLIPBOARD_NOT_OPEN` (OSError(1418): Thread does not have a clipboard open) at this time.
        // See https://github.com/rustdesk-org/arboard/blob/747ab2d9b40a5c9c5102051cf3b0bb38b4845e60/src/platform/windows.rs#L34
        //
        // This is a common case on Windows, so we retry here.
        // Related issues:
        // https://github.com/rustdesk/rustdesk/issues/9263
        // https://github.com/rustdesk/rustdesk/issues/9222#issuecomment-2329233175
        for i in 0..CLIPBOARD_GET_MAX_RETRY {
            match self.inner.get_formats(formats) {
                Ok(data) => {
                    return Ok(data
                        .into_iter()
                        .filter(|c| !matches!(c, arboard::ClipboardData::None))
                        .collect())
                }
                Err(e) => match e {
                    arboard::Error::ClipboardOccupied => {
                        log::debug!("Failed to get clipboard formats, clipboard is occupied, retrying... {}", i + 1);
                        std::thread::sleep(CLIPBOARD_GET_RETRY_INTERVAL_DUR);
                    }
                    _ => {
                        log::error!("Failed to get clipboard formats, {}", e);
                        return Err(e.into());
                    }
                },
            }
        }
        bail!("Failed to get clipboard formats, clipboard is occupied, {CLIPBOARD_GET_MAX_RETRY} retries failed");
    }

    pub fn get(&mut self, side: ClipboardSide, force: bool) -> ResultType<Vec<ClipboardData>> {
        let data = self.get_formats_filter(SUPPORTED_FORMATS, side, force)?;
        // We have a separate service named `file-clipboard` to handle file copy-paste.
        // We need to read the file urls because file copy may set the other clipboard formats such as text.
        #[cfg(feature = "unix-file-copy-paste")]
        {
            if data.iter().any(|c| matches!(c, ClipboardData::FileUrl(_))) {
                return Ok(vec![]);
            }
        }
        Ok(data)
    }

    fn get_formats_filter(
        &mut self,
        formats: &[ClipboardFormat],
        side: ClipboardSide,
        force: bool,
    ) -> ResultType<Vec<ClipboardData>> {
        let _lock = ARBOARD_MTX.lock().unwrap();
        let data = self.get_formats(formats)?;
        if data.is_empty() {
            return Ok(data);
        }
        if !force {
            for c in data.iter() {
                if let ClipboardData::Special((s, d)) = c {
                    if s == RUSTDESK_CLIPBOARD_OWNER_FORMAT && side.is_owner(d) {
                        return Ok(vec![]);
                    }
                }
            }
        }
        Ok(data
            .into_iter()
            .filter(|c| match c {
                ClipboardData::Special((s, _)) => s != RUSTDESK_CLIPBOARD_OWNER_FORMAT,
                // Skip synchronizing empty text to the remote clipboard
                ClipboardData::Text(text) => !text.is_empty(),
                _ => true,
            })
            .collect())
    }

    #[cfg(feature = "unix-file-copy-paste")]
    pub fn get_files(
        &mut self,
        side: ClipboardSide,
        force: bool,
    ) -> ResultType<Option<Vec<String>>> {
        let data = self.get_formats_filter(
            &[
                ClipboardFormat::FileUrl,
                ClipboardFormat::Special(RUSTDESK_CLIPBOARD_OWNER_FORMAT),
            ],
            side,
            force,
        )?;
        Ok(data.into_iter().find_map(|c| match c {
            ClipboardData::FileUrl(urls) => Some(urls),
            _ => None,
        }))
    }

    fn set(&mut self, data: &[ClipboardData]) -> ResultType<()> {
        let _lock = ARBOARD_MTX.lock().unwrap();
        self.inner.set_formats(data)?;
        Ok(())
    }

    #[cfg(target_os = "linux")]
    fn set_with_owner_marker_for_linux(&mut self, data: &[ClipboardData]) -> ResultType<()> {
        let _lock = ARBOARD_MTX.lock().unwrap();
        self.inner
            .set()
            .clipboard(LinuxClipboardKind::Clipboard)
            .formats(data)?;
        if let Err(e) = self
            .inner
            .set()
            .clipboard(LinuxClipboardKind::Primary)
            .formats(data)
        {
            log::warn!("Failed to set PRIMARY clipboard with owner marker: {}", e);
        }
        Ok(())
    }

    #[cfg(all(feature = "unix-file-copy-paste", target_os = "macos"))]
    fn get_file_urls_set_by_rustdesk(
        data: Vec<ClipboardData>,
        _side: ClipboardSide,
    ) -> Vec<String> {
        for item in data.into_iter() {
            if let ClipboardData::FileUrl(urls) = item {
                if is_file_url_set_by_rustdesk(&urls) {
                    return urls;
                }
            }
        }
        vec![]
    }

    #[cfg(all(feature = "unix-file-copy-paste", target_os = "linux"))]
    fn get_file_urls_set_by_rustdesk(data: Vec<ClipboardData>, side: ClipboardSide) -> Vec<String> {
        let exclude_path =
            clipboard::platform::unix::fuse::get_exclude_paths(side == ClipboardSide::Client);
        data.into_iter()
            .filter_map(|c| match c {
                ClipboardData::FileUrl(urls) => Some(
                    urls.into_iter()
                        .filter(|s| s.starts_with(&*exclude_path))
                        .collect::<Vec<_>>(),
                ),
                _ => None,
            })
            .flatten()
            .collect::<Vec<_>>()
    }

    #[cfg(feature = "unix-file-copy-paste")]
    fn try_empty_clipboard_files(&mut self, side: ClipboardSide) {
        let _lock = ARBOARD_MTX.lock().unwrap();
        if let Ok(data) = self.get_formats(&[ClipboardFormat::FileUrl]) {
            let urls = Self::get_file_urls_set_by_rustdesk(data, side);
            if !urls.is_empty() {
                // FIXME:
                // The host-side clear file clipboard `let _ = self.inner.clear();`,
                // does not work on KDE Plasma for the installed version.

                // Don't use `base::platform::linux::is_kde()` here.
                // It's not correct in the server process.
                #[cfg(target_os = "linux")]
                let is_kde_x11 = base::platform::linux::is_kde_session()
                    && crate::platform::linux::is_x11();
                #[cfg(target_os = "macos")]
                let is_kde_x11 = false;
                let clear_holder_text = if is_kde_x11 {
                    "RustDesk placeholder to clear the file clipboard"
                } else {
                    ""
                }
                .to_string();
                self.inner
                    .set_formats(&[
                        ClipboardData::Text(clear_holder_text),
                        ClipboardData::Special((
                            RUSTDESK_CLIPBOARD_OWNER_FORMAT.to_owned(),
                            side.get_owner_data(),
                        )),
                    ])
                    .ok();
            }
        }
    }
}

pub fn is_support_multi_clipboard(peer_version: &str, peer_platform: &str) -> bool {
    use hbb_common::get_version_number;
    if get_version_number(peer_version) < get_version_number("1.3.0") {
        return false;
    }
    if ["", &hbb_common::whoami::Platform::Ios.to_string()].contains(&peer_platform) {
        return false;
    }
    if "Android" == peer_platform && get_version_number(peer_version) < get_version_number("1.3.3")
    {
        return false;
    }
    true
}

#[cfg(not(target_os = "android"))]
pub fn get_current_clipboard_msg(
    peer_version: &str,
    peer_platform: &str,
    side: ClipboardSide,
) -> Option<Message> {
    // Clipboard changes can be skipped while synchronization is disabled.
    #[cfg(target_os = "linux")]
    if !clipboard_listener::is_ready() {
        log::error!("Cannot read initial clipboard before the listener is ready");
        return None;
    }
    let ctx = match ClipboardContext::new() {
        Ok(ctx) => ctx,
        Err(err) => {
            log::error!("Failed to create clipboard context for initial sync: {}", err);
            return None;
        }
    };
    let (msg, multi_clipboards) = read_clipboard_message(&mut Some(ctx), side, true)?;
    if multi_clipboards.clipboards.is_empty() {
        return None;
    }

    if is_support_multi_clipboard(peer_version, peer_platform) {
        Some(msg)
    } else {
        // Find the first text clipboard and send it.
        multi_clipboards
            .clipboards
            .iter()
            .find(|c| c.format.enum_value() == Ok(base::message_proto::ClipboardFormat::Text))
            .map(|c| {
                let mut msg = Message::new();
                msg.set_clipboard(c.clone());
                msg
            })
    }
}

#[derive(PartialEq, Eq, Clone, Copy)]
pub enum ClipboardSide {
    Host,
    Client,
}

impl ClipboardSide {
    // 01: the clipboard is owned by the host
    // 10: the clipboard is owned by the client
    fn get_owner_data(&self) -> Vec<u8> {
        match self {
            ClipboardSide::Host => vec![0b01],
            ClipboardSide::Client => vec![0b10],
        }
    }

    fn is_owner(&self, data: &[u8]) -> bool {
        if data.len() == 0 {
            return false;
        }
        data[0] & 0b11 != 0
    }
}

impl std::fmt::Display for ClipboardSide {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ClipboardSide::Host => write!(f, "host"),
            ClipboardSide::Client => write!(f, "client"),
        }
    }
}

pub use proto::get_msg_if_not_support_multi_clip;
mod proto {
    #[cfg(not(target_os = "android"))]
    use arboard::ClipboardData;
    use hbb_common::{
        compress::{compress as compress_func, decompress},
    };
    use base::message_proto::{Clipboard, ClipboardFormat, Message, MultiClipboards};

    fn plain_to_proto(s: String, format: ClipboardFormat) -> Clipboard {
        let compressed = compress_func(s.as_bytes());
        let compress = compressed.len() < s.as_bytes().len();
        let content = if compress {
            compressed
        } else {
            s.bytes().collect::<Vec<u8>>()
        };
        Clipboard {
            compress,
            content: content.into(),
            format: format.into(),
            ..Default::default()
        }
    }

    #[cfg(not(target_os = "android"))]
    fn image_to_proto(a: arboard::ImageData) -> Clipboard {
        match &a {
            arboard::ImageData::Rgba(rgba) => {
                let compressed = compress_func(&a.bytes());
                let compress = compressed.len() < a.bytes().len();
                let content = if compress {
                    compressed
                } else {
                    a.bytes().to_vec()
                };
                Clipboard {
                    compress,
                    content: content.into(),
                    width: rgba.width as _,
                    height: rgba.height as _,
                    format: ClipboardFormat::ImageRgba.into(),
                    ..Default::default()
                }
            }
            arboard::ImageData::Png(png) => Clipboard {
                compress: false,
                content: png.to_owned().to_vec().into(),
                format: ClipboardFormat::ImagePng.into(),
                ..Default::default()
            },
            arboard::ImageData::Svg(_) => {
                let compressed = compress_func(&a.bytes());
                let compress = compressed.len() < a.bytes().len();
                let content = if compress {
                    compressed
                } else {
                    a.bytes().to_vec()
                };
                Clipboard {
                    compress,
                    content: content.into(),
                    format: ClipboardFormat::ImageSvg.into(),
                    ..Default::default()
                }
            }
        }
    }

    fn special_to_proto(d: Vec<u8>, s: String) -> Clipboard {
        let compressed = compress_func(&d);
        let compress = compressed.len() < d.len();
        let content = if compress {
            compressed
        } else {
            d
        };
        Clipboard {
            compress,
            content: content.into(),
            format: ClipboardFormat::Special.into(),
            special_name: s,
            ..Default::default()
        }
    }

    #[cfg(not(target_os = "android"))]
    fn clipboard_data_to_proto(data: ClipboardData) -> Option<Clipboard> {
        let d = match data {
            ClipboardData::Text(s) => plain_to_proto(s, ClipboardFormat::Text),
            ClipboardData::Rtf(s) => plain_to_proto(s, ClipboardFormat::Rtf),
            ClipboardData::Html(s) => plain_to_proto(s, ClipboardFormat::Html),
            ClipboardData::Image(a) => image_to_proto(a),
            ClipboardData::Special((s, d)) => special_to_proto(d, s),
            _ => return None,
        };
        Some(d)
    }

    #[cfg(not(target_os = "android"))]
    pub fn create_multi_clipboards(vec_data: Vec<ClipboardData>) -> MultiClipboards {
        MultiClipboards {
            clipboards: vec_data
                .into_iter()
                .filter_map(clipboard_data_to_proto)
                .collect(),
            ..Default::default()
        }
    }

    #[cfg(not(target_os = "android"))]
    fn from_clipboard(clipboard: Clipboard) -> Option<ClipboardData> {
        let data = if clipboard.compress {
            decompress(&clipboard.content)
        } else {
            clipboard.content.into()
        };
        match clipboard.format.enum_value() {
            Ok(ClipboardFormat::Text) => String::from_utf8(data).ok().map(ClipboardData::Text),
            Ok(ClipboardFormat::Rtf) => String::from_utf8(data).ok().map(ClipboardData::Rtf),
            Ok(ClipboardFormat::Html) => String::from_utf8(data).ok().map(ClipboardData::Html),
            Ok(ClipboardFormat::ImageRgba) => {
                let (width, height) =
                    super::valid_rgba_dimensions(clipboard.width, clipboard.height, data.len())?;
                Some(ClipboardData::Image(arboard::ImageData::rgba(
                    width,
                    height,
                    data.into(),
                )))
            }
            Ok(ClipboardFormat::ImagePng) => {
                Some(ClipboardData::Image(arboard::ImageData::png(data.into())))
            }
            Ok(ClipboardFormat::ImageSvg) => Some(ClipboardData::Image(arboard::ImageData::svg(
                String::from_utf8(data).unwrap_or_default(),
            ))),
            Ok(ClipboardFormat::Special)
                if clipboard.special_name == super::CLIPBOARD_FORMAT_EXCEL_XML_SPREADSHEET =>
            {
                Some(ClipboardData::Special((clipboard.special_name, data)))
            }
            _ => None,
        }
    }

    #[cfg(not(target_os = "android"))]
    pub fn from_multi_clipboards(multi_clipboards: Vec<Clipboard>) -> Vec<ClipboardData> {
        multi_clipboards
            .into_iter()
            .filter_map(from_clipboard)
            .collect()
    }

    pub fn get_msg_if_not_support_multi_clip(
        version: &str,
        platform: &str,
        multi_clipboards: &MultiClipboards,
    ) -> Option<Message> {
        if crate::clipboard::is_support_multi_clipboard(version, platform) {
            return None;
        }

        // Find the first text clipboard and send it.
        multi_clipboards
            .clipboards
            .iter()
            .find(|c| c.format.enum_value() == Ok(ClipboardFormat::Text))
            .map(|c| {
                let mut msg = Message::new();
                msg.set_clipboard(c.clone());
                msg
            })
    }

    #[cfg(all(test, not(target_os = "android")))]
    mod tests {
        use super::super::CLIPBOARD_FORMAT_EXCEL_XML_SPREADSHEET;
        use super::{from_clipboard, special_to_proto};
        use arboard::ClipboardData;

        #[test]
        fn preserves_uncompressed_special_clipboard_data() {
            let data = vec![0x01, 0x02, 0x03];
            let name = CLIPBOARD_FORMAT_EXCEL_XML_SPREADSHEET.to_owned();

            let clipboard = special_to_proto(data.clone(), name.clone());

            assert!(!clipboard.compress);
            assert_eq!(clipboard.content.as_ref(), data.as_slice());
            assert_eq!(clipboard.special_name, name);
            assert!(matches!(
                from_clipboard(clipboard),
                Some(ClipboardData::Special((restored_name, restored_data)))
                    if restored_name == name && restored_data == data
            ));
        }

        #[test]
        fn drops_unknown_special_formats() {
            let clipboard = special_to_proto(vec![0x01, 0x02, 0x03], "custom-format".to_owned());
            assert!(from_clipboard(clipboard).is_none());
        }
    }
}

#[cfg(test)]
mod decode_tests {
    use super::{decode_clipboards, AtomicUsize, Clipboard};

    fn compressed(text: &[u8]) -> Clipboard {
        Clipboard {
            compress: true,
            content: hbb_common::compress::compress(text).into(),
            ..Default::default()
        }
    }

    #[test]
    fn counts_compressed_and_plain_entries_together() {
        let available = AtomicUsize::new(68);
        let clips = vec![
            compressed(&[b'x'; 64]),
            Clipboard {
                content: b"text".as_slice().into(),
                ..Default::default()
            },
        ];
        assert!(decode_clipboards(clips.clone(), 67, &available).is_err());
        let (decoded, _reservation) = decode_clipboards(clips, 68, &available).unwrap();
        assert_eq!(&decoded[0].content[..], &[b'x'; 64]);
        assert_eq!(&decoded[1].content[..], b"text");
    }

    #[test]
    fn rejects_overlapping_messages_until_the_first_is_dropped() {
        let available = AtomicUsize::new(100);
        let decode = || decode_clipboards(vec![compressed(&[b'x'; 64])], 64, &available);
        let first = decode().unwrap();
        assert!(decode().is_err());
        drop(first);
        assert!(decode().is_ok());
    }

    #[test]
    fn counts_all_frames_in_a_stream() {
        let available = AtomicUsize::new(6);
        let mut clip = compressed(b"abc");
        let mut frames = clip.content.to_vec();
        frames.extend(zstd::encode_all(&b"def"[..], 0).unwrap());
        clip.content = frames.into();
        assert!(decode_clipboards(vec![clip.clone()], 5, &available).is_err());
        let (decoded, _reservation) = decode_clipboards(vec![clip], 6, &available).unwrap();
        assert_eq!(&decoded[0].content[..], b"abcdef");
    }
}

#[cfg(all(test, not(target_os = "android")))]
mod rgba_tests {
    use super::valid_rgba_dimensions;

    #[test]
    fn validates_dimensions_against_content_length() {
        assert_eq!(valid_rgba_dimensions(1, 1, 4), Some((1, 1)));
        assert_eq!(valid_rgba_dimensions(1, 1, 3), None);
        assert_eq!(valid_rgba_dimensions(-1, 1, 4), None);
        assert_eq!(valid_rgba_dimensions(0, 1, 0), None);
        assert_eq!(valid_rgba_dimensions(i32::MAX, i32::MAX, 4), None);
        #[cfg(target_pointer_width = "32")]
        assert_eq!(valid_rgba_dimensions(i32::MAX, 2, 0), None);
    }
}

#[cfg(all(test, target_os = "linux"))]
mod image_tests {
    use super::{keep_first_image, ClipboardData};
    use arboard::ImageData;

    fn rgba() -> ClipboardData {
        ClipboardData::Image(ImageData::rgba(1, 1, vec![0; 4].into()))
    }

    fn png() -> ClipboardData {
        ClipboardData::Image(ImageData::png(b"\x89PNG".to_vec().into()))
    }

    fn kinds(data: &[ClipboardData]) -> Vec<&'static str> {
        data.iter()
            .map(|c| match c {
                ClipboardData::Image(ImageData::Rgba(_)) => "rgba",
                ClipboardData::Image(ImageData::Png(_)) => "png",
                _ => "other",
            })
            .collect()
    }

    #[test]
    fn offers_first_image_when_peer_sends_rgba_and_png() {
        let mut data = vec![ClipboardData::Text("a".to_owned()), rgba(), png()];
        keep_first_image(&mut data);
        assert_eq!(kinds(&data), ["other", "rgba"]);

        let mut data = vec![png()];
        keep_first_image(&mut data);
        assert_eq!(kinds(&data), ["png"]);
    }
}

#[cfg(all(test, target_os = "windows"))]
mod sent_clipboards_tests {
    use super::{
        clipboard_fingerprints, is_recently_sent_clipboards, remember_sent_clipboards,
        SentClipboards, CLIPBOARD_FORMAT_EXCEL_XML_SPREADSHEET, RUSTDESK_CLIPBOARD_OWNER_FORMAT,
    };
    use base::message_proto::{Clipboard, ClipboardFormat, Message, MultiClipboards};
    use std::time::{Duration, Instant};

    fn text(content: &str, compress: bool) -> Clipboard {
        let content = if compress {
            hbb_common::compress::compress(content.as_bytes())
        } else {
            content.as_bytes().to_vec()
        };
        Clipboard {
            compress,
            content: content.into(),
            format: ClipboardFormat::Text.into(),
            ..Default::default()
        }
    }

    fn html(content: &str, compress: bool) -> Clipboard {
        let content = if compress {
            hbb_common::compress::compress(content.as_bytes())
        } else {
            content.as_bytes().to_vec()
        };
        Clipboard {
            compress,
            content: content.into(),
            format: ClipboardFormat::Html.into(),
            ..Default::default()
        }
    }

    fn excel_xml(content: &str) -> Clipboard {
        Clipboard {
            content: content.as_bytes().to_vec().into(),
            format: ClipboardFormat::Special.into(),
            special_name: CLIPBOARD_FORMAT_EXCEL_XML_SPREADSHEET.to_owned(),
            ..Default::default()
        }
    }

    fn image() -> Clipboard {
        Clipboard {
            content: vec![0x89, b'P', b'N', b'G'].into(),
            format: ClipboardFormat::ImagePng.into(),
            ..Default::default()
        }
    }

    fn owner_marker() -> Clipboard {
        Clipboard {
            content: vec![0b01].into(),
            format: ClipboardFormat::Special.into(),
            special_name: RUSTDESK_CLIPBOARD_OWNER_FORMAT.to_owned(),
            ..Default::default()
        }
    }

    fn fingerprints(clipboards: &[Clipboard]) -> Vec<(u64, String)> {
        clipboard_fingerprints(clipboards)
    }

    fn hashes(clipboards: &[Clipboard]) -> Vec<u64> {
        fingerprints(clipboards)
            .into_iter()
            .map(|(fingerprint, _)| fingerprint)
            .collect()
    }

    #[test]
    fn excel_content_coming_back_with_images_is_recognized() {
        // Long enough that the content is compressed when it is sent.
        let cells = "Excel cell ".repeat(64);
        let html_content = "<table><tr><td>Excel cell</td></tr></table>";
        let xml = "<Workbook xmlns=\"urn:schemas-microsoft-com:office:spreadsheet\"/>";
        let mut msg = Message::new();
        msg.set_multi_clipboards(MultiClipboards {
            clipboards: vec![
                text(&cells, true),
                html(html_content, true),
                excel_xml(xml),
                owner_marker(),
            ],
            ..Default::default()
        });
        remember_sent_clipboards(&msg);
        // The echo carries an image format, which is not compared: the spreadsheet formats
        // identify the same cells, so the message is dropped as a whole.
        assert!(is_recently_sent_clipboards(&[
            text(&cells, false),
            html(html_content, false),
            excel_xml(xml),
            image(),
        ]));
        // Different cells are applied even though the message still looks like Excel content.
        assert!(!is_recently_sent_clipboards(&[
            text("other cells", false),
            html("<table></table>", false),
            excel_xml("<Workbook/>"),
            image(),
        ]));
    }

    #[test]
    fn content_without_the_excel_format_is_applied() {
        let cells = "Excel cell ".repeat(64);
        let mut msg = Message::new();
        msg.set_multi_clipboards(MultiClipboards {
            clipboards: vec![text(&cells, true)],
            ..Default::default()
        });
        remember_sent_clipboards(&msg);
        assert!(!is_recently_sent_clipboards(&[text(&cells, false)]));
        assert!(!is_recently_sent_clipboards(&[text(&cells, false), image()]));
    }

    #[test]
    fn a_late_echo_of_an_older_copy_is_recognized() {
        let mut sent = SentClipboards::default();
        let now = Instant::now();
        sent.remember(hashes(&[text("first copy", false)]), now);
        sent.remember(
            hashes(&[text("second copy", false)]),
            now + Duration::from_millis(500),
        );
        assert!(sent
            .matched_formats(
                &fingerprints(&[text("first copy", false)]),
                now + Duration::from_millis(800)
            )
            .is_some());
    }

    #[test]
    fn content_copied_on_the_peer_is_applied() {
        let mut sent = SentClipboards::default();
        let now = Instant::now();
        sent.remember(hashes(&[text("copied here", false)]), now);
        assert!(sent
            .matched_formats(&fingerprints(&[text("copied there", false)]), now)
            .is_none());
        assert!(sent
            .matched_formats(&fingerprints(&[owner_marker()]), now)
            .is_none());
        assert!(sent
            .matched_formats(
                &fingerprints(&[text("copied here", false)]),
                now + Duration::from_secs(3)
            )
            .is_none());
    }
}

#[cfg(target_os = "android")]
pub fn handle_msg_clipboard(mut cb: Clipboard) {
    use hbb_common::protobuf::Message;

    if cb.compress {
        cb.content = bytes::Bytes::from(hbb_common::compress::decompress(&cb.content));
    }
    let multi_clips = MultiClipboards {
        clipboards: vec![cb],
        ..Default::default()
    };
    if let Ok(bytes) = multi_clips.write_to_bytes() {
        if let Err(err) = scrap::android::ffi::call_clipboard_manager_update_clipboard(&bytes) {
            hbb_common::throttled_log!(
                Duration::from_secs(60),
                warn,
                "Failed to update the Android clipboard: {err}"
            );
        }
    }
}

#[cfg(target_os = "android")]
pub fn handle_msg_multi_clipboards(mut mcb: MultiClipboards) {
    use hbb_common::protobuf::Message;

    let Some((clipboards, _reservation)) = decode_received_clipboards(mcb.clipboards) else {
        return;
    };
    mcb.clipboards = clipboards;
    if let Ok(bytes) = mcb.write_to_bytes() {
        if let Err(err) = scrap::android::ffi::call_clipboard_manager_update_clipboard(&bytes) {
            hbb_common::throttled_log!(
                Duration::from_secs(60),
                warn,
                "Failed to update the Android clipboard: {err}"
            );
        }
    }
    // A parameter outlives the locals, so free the decoded entries before the reservation.
    drop(mcb);
}

#[cfg(target_os = "android")]
pub fn get_clipboards_msg(client: bool) -> Option<Message> {
    let mut clipboards = scrap::android::ffi::get_clipboards(client)?;
    let mut msg = Message::new();
    for c in &mut clipboards.clipboards {
        let compressed = hbb_common::compress::compress(&c.content);
        let compress = compressed.len() < c.content.len();
        if compress {
            c.content = compressed.into();
        }
        c.compress = compress;
    }
    msg.set_multi_clipboards(clipboards);
    Some(msg)
}

// We need this mod to notify multiple subscribers when the clipboard changes.
// Because only one clipboard master(listener) can trigger the clipboard change event multiple listeners are created on Linux(x11).
// https://github.com/rustdesk-org/clipboard-master/blob/4fb62e5b62fb6350d82b571ec7ba94b3cd466695/src/master/x11.rs#L226
#[cfg(not(target_os = "android"))]
pub mod clipboard_listener {
    use clipboard_master::{CallbackResult, ClipboardHandler, Master, Shutdown};
    #[cfg(target_os = "linux")]
    use hbb_common::tokio::sync::watch;
    use hbb_common::{bail, log, ResultType};
    use std::{
        collections::HashMap,
        io,
        sync::atomic::{AtomicUsize, Ordering},
        sync::mpsc::{channel, Sender},
        sync::{Arc, Mutex},
        thread::JoinHandle,
    };

    lazy_static::lazy_static! {
        pub static ref CLIPBOARD_LISTENER: Arc<Mutex<ClipboardListener>> = Default::default();
    }

    static CLIPBOARD_GENERATION: AtomicUsize = AtomicUsize::new(0);

    pub enum ClipboardEvent {
        Changed,
        #[cfg(all(target_os = "linux", feature = "unix-file-copy-paste"))]
        InitialSelection,
        Stop,
        StopWithError(io::Error),
    }

    pub fn current_generation() -> usize {
        CLIPBOARD_GENERATION.load(Ordering::SeqCst)
    }

    #[cfg(target_os = "linux")]
    pub fn is_ready() -> bool {
        let listener = CLIPBOARD_LISTENER.lock().unwrap();
        let ready = listener
            .ready
            .as_ref()
            .map(|ready| *ready.borrow())
            .unwrap_or(false);
        ready
            && listener
                .handle
                .as_ref()
                .map(|(_, h)| !h.is_finished())
                .unwrap_or(false)
    }

    #[cfg(target_os = "linux")]
    pub async fn wait_for_ready() -> ResultType<()> {
        let Some(mut ready) = CLIPBOARD_LISTENER.lock().unwrap().ready.clone() else {
            bail!("Clipboard listener has not started");
        };
        let is_ready = *ready.borrow_and_update();
        if !is_ready {
            ready.changed().await?;
        }
        Ok(())
    }

    struct Handler {
        subscribers: Arc<Mutex<HashMap<String, Sender<ClipboardEvent>>>>,
        #[cfg(target_os = "linux")]
        ready: Option<watch::Sender<bool>>,
    }

    impl ClipboardHandler for Handler {
        #[cfg(target_os = "linux")]
        fn on_clipboard_ready(&mut self) {
            // A restart must invalidate older snapshots, including on X11 or an empty selection.
            CLIPBOARD_GENERATION.fetch_add(1, Ordering::SeqCst);
            if let Some(tx) = self.ready.take() {
                if let Err(err) = tx.send(true) {
                    log::debug!("Failed to report clipboard listener readiness: {}", err);
                }
            }
        }

        fn on_clipboard_change(&mut self) -> CallbackResult {
            // Empty or unsupported contents still invalidate an initial snapshot.
            CLIPBOARD_GENERATION.fetch_add(1, Ordering::SeqCst);
            let sub_lock = self.subscribers.lock().unwrap();
            for tx in sub_lock.values() {
                tx.send(ClipboardEvent::Changed).ok();
            }
            CallbackResult::Next
        }

        fn on_clipboard_initial_selection(&mut self) -> CallbackResult {
            // Only client file sync consumes this event; text initial sync is per session.
            #[cfg(all(target_os = "linux", feature = "unix-file-copy-paste"))]
            for tx in self.subscribers.lock().unwrap().values() {
                if let Err(err) = tx.send(ClipboardEvent::InitialSelection) {
                    log::debug!("Failed to notify initial clipboard selection: {}", err);
                }
            }
            CallbackResult::Next
        }

        fn on_clipboard_error(&mut self, error: io::Error) -> CallbackResult {
            let msg = format!("Clipboard listener error: {}", error);
            let sub_lock = self.subscribers.lock().unwrap();
            for tx in sub_lock.values() {
                tx.send(ClipboardEvent::StopWithError(io::Error::new(
                    io::ErrorKind::Other,
                    msg.clone(),
                )))
                .ok();
            }
            #[cfg(target_os = "linux")]
            if self.ready.is_some() {
                // Subscribers must receive the error before a failed startup stops.
                return CallbackResult::StopWithError(error);
            }
            CallbackResult::Next
        }
    }

    #[derive(Default)]
    pub struct ClipboardListener {
        subscribers: Arc<Mutex<HashMap<String, Sender<ClipboardEvent>>>>,
        handle: Option<(Shutdown, JoinHandle<()>)>,
        #[cfg(target_os = "linux")]
        ready: Option<watch::Receiver<bool>>,
    }

    pub fn subscribe(name: String, tx: Sender<ClipboardEvent>) -> ResultType<()> {
        log::info!("Subscribe clipboard listener: {}", &name);
        let mut listener_lock = CLIPBOARD_LISTENER.lock().unwrap();
        listener_lock
            .subscribers
            .lock()
            .unwrap()
            .insert(name.clone(), tx);

        cleanup_stale_listener(&mut listener_lock);
        if listener_lock.handle.is_none() {
            log::info!("Start clipboard listener thread");
            #[cfg(target_os = "linux")]
            let (tx_ready, rx_ready) = watch::channel(false);
            let handler = Handler {
                subscribers: listener_lock.subscribers.clone(),
                #[cfg(target_os = "linux")]
                ready: Some(tx_ready),
            };
            let (tx_start_res, rx_start_res) = channel();
            let h = start_clipboard_master_thread(handler, tx_start_res);
            let shutdown = match rx_start_res.recv() {
                Ok((Some(s), _)) => s,
                Ok((None, err)) => {
                    bail!(err);
                }

                Err(e) => {
                    bail!("Failed to create clipboard listener: {}", e);
                }
            };
            listener_lock.handle = Some((shutdown, h));
            #[cfg(target_os = "linux")]
            {
                // Initial-sync tasks await backend readiness without blocking the connection loop.
                listener_lock.ready = Some(rx_ready);
            }
            log::info!("Clipboard listener thread started");
        }

        log::info!("Clipboard listener subscribed: {}", name);
        Ok(())
    }

    fn cleanup_stale_listener(listener: &mut ClipboardListener) {
        if !listener
            .handle
            .as_ref()
            .map(|(_, h)| h.is_finished())
            .unwrap_or(false)
        {
            return;
        }
        if let Some((shutdown, h)) = listener.handle.take() {
            log::warn!("Cleaning up stale clipboard listener handle");
            if let Err(e) = h.join() {
                log::error!("Clipboard listener thread panicked during stale cleanup: {:?}", e);
            }
            drop(shutdown);
        }
    }

    pub fn unsubscribe(name: &str) {
        log::info!("Unsubscribe clipboard listener: {}", name);
        let mut listener_lock = CLIPBOARD_LISTENER.lock().unwrap();
        let is_empty = {
            let mut sub_lock = listener_lock.subscribers.lock().unwrap();
            if let Some(tx) = sub_lock.remove(name) {
                tx.send(ClipboardEvent::Stop).ok();
            }
            sub_lock.is_empty()
        };
        if is_empty {
            if let Some((shutdown, h)) = listener_lock.handle.take() {
                log::info!("Stop clipboard listener thread");
                shutdown.signal();
                h.join().ok();
                log::info!("Clipboard listener thread stopped");
            }
        }
        log::info!("Clipboard listener unsubscribed: {}", name);
    }

    fn start_clipboard_master_thread(
        handler: impl ClipboardHandler + Send + 'static,
        tx_start_res: Sender<(Option<Shutdown>, String)>,
    ) -> JoinHandle<()> {
        // https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-getmessage#:~:text=The%20window%20must%20belong%20to%20the%20current%20thread.
        let h = std::thread::spawn(move || match Master::new(handler) {
            Ok(mut master) => {
                tx_start_res
                    .send((Some(master.shutdown_channel()), "".to_owned()))
                    .ok();
                log::debug!("Clipboard listener started");
                if let Err(err) = master.run() {
                    log::error!("Failed to run clipboard listener: {}", err);
                } else {
                    log::debug!("Clipboard listener stopped");
                }
            }
            Err(err) => {
                tx_start_res
                    .send((
                        None,
                        format!("Failed to create clipboard listener: {}", err),
                    ))
                    .ok();
            }
        });
        h
    }
}
