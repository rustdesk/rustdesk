use super::{
    item_data_provider::create_pasteboard_file_url_provider,
    paste_observer::PasteObserver,
    paste_task::{FileContentsResponse, PasteTask},
};
use crate::{
    platform::unix::{
        filetype::FileDescription, OwnedFileUrlChangeCount, FILECONTENTS_FORMAT_NAME,
        FILEDESCRIPTORW_FORMAT_NAME,
    },
    send_data, ClipboardFile, CliprdrError, CliprdrServiceContext, ProgressPercent,
};
use hbb_common::{allow_err, bail, log, ResultType};
use objc2::{msg_send_id, rc::autoreleasepool, rc::Id, runtime::ProtocolObject, ClassType};
use objc2_app_kit::{NSPasteboard, NSPasteboardContentsOptions, NSPasteboardTypeFileURL};
use objc2_foundation::{NSArray, NSString};
use std::{
    io,
    path::Path,
    sync::{
        mpsc::{channel, Receiver, RecvTimeoutError, Sender},
        Arc, Mutex, MutexGuard,
    },
    thread,
    time::Duration,
};

lazy_static::lazy_static! {
    static ref PASTE_OBSERVER_INFO: Arc<Mutex<Option<PasteObserverInfo>>> = Default::default();
}
static PASTEBOARD_STATE: Mutex<OwnedFileUrlChangeCount> =
    Mutex::new(OwnedFileUrlChangeCount::new());

pub const TEMP_FILE_PREFIX: &str = ".rustdesk_";

// The paste observer watches the whole disk for the placeholder's name. Other accounts can list
// `/tmp`; they can neither list this per-user folder nor get its FSEvents, so they cannot learn the
// name and create a same-named file that would pick where the pasted files go.
pub(super) fn placeholder_dir() -> io::Result<String> {
    let mut buf = [0 as libc::c_char; libc::PATH_MAX as usize];
    let n = unsafe { libc::confstr(libc::_CS_DARWIN_USER_TEMP_DIR, buf.as_mut_ptr(), buf.len()) };
    if n == 0 || n > buf.len() {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "no per-user temporary folder",
        ));
    }
    let dir = unsafe { std::ffi::CStr::from_ptr(buf.as_ptr()) };
    Ok(dir.to_string_lossy().trim_end_matches('/').to_string())
}

#[derive(Default, Debug, Clone, PartialEq)]
pub(super) struct PasteObserverInfo {
    pub file_descriptor_id: i32,
    pub conn_id: i32,
    pub source_path: String,
    pub target_path: String,
}

impl PasteObserverInfo {
    fn exit_msg() -> Self {
        Self::default()
    }
}

struct ContextInfo {
    tx: Sender<io::Result<PasteObserverInfo>>,
    handle: thread::JoinHandle<()>,
}

pub struct PasteboardContext {
    pasteboard: Id<NSPasteboard>,
    observer: Arc<Mutex<PasteObserver>>,
    tx_handle: Option<ContextInfo>,
    tx_remove_file: Option<Sender<String>>,
    remove_file_handle: Option<thread::JoinHandle<()>>,
    tx_paste_task: Sender<FileContentsResponse>,
    paste_task: Arc<Mutex<PasteTask>>,
}

unsafe impl Send for PasteboardContext {}
unsafe impl Sync for PasteboardContext {}

impl Drop for PasteboardContext {
    fn drop(&mut self) {
        self.observer.lock().unwrap().stop();
        if let Some(tx_handle) = self.tx_handle.take() {
            if tx_handle.tx.send(Ok(PasteObserverInfo::exit_msg())).is_ok() {
                tx_handle.handle.join().ok();
            }
        }
    }
}

impl CliprdrServiceContext for PasteboardContext {
    fn set_is_stopped(&mut self) -> Result<(), CliprdrError> {
        Ok(())
    }

    fn empty_clipboard(&mut self, conn_id: i32) -> Result<bool, CliprdrError> {
        Ok(self.empty_clipboard_(conn_id))
    }

    fn server_clip_file(&mut self, conn_id: i32, msg: ClipboardFile) -> Result<(), CliprdrError> {
        self.server_clip_file_(conn_id, msg)
    }

    fn get_progress_percent(&self) -> Option<ProgressPercent> {
        self.paste_task.lock().unwrap().progress_percent()
    }

    fn cancel(&mut self) {
        self.paste_task.lock().unwrap().cancel();
    }
}

impl PasteboardContext {
    fn init(&mut self) {
        let (tx_remove_file, rx_remove_file) = channel();
        let handle_remove_file = Self::init_thread_remove_file(rx_remove_file);
        self.tx_remove_file = Some(tx_remove_file.clone());
        self.remove_file_handle = Some(handle_remove_file);

        let (tx, rx) = channel();
        let observer: Arc<Mutex<PasteObserver>> = self.observer.clone();
        let handle = Self::init_thread_observer(tx_remove_file, rx, observer);
        self.tx_handle = Some(ContextInfo { tx, handle });
    }

    fn init_thread_observer(
        tx_remove_file: Sender<String>,
        rx: Receiver<io::Result<PasteObserverInfo>>,
        observer: Arc<Mutex<PasteObserver>>,
    ) -> thread::JoinHandle<()> {
        let exit_msg = PasteObserverInfo::exit_msg();
        thread::spawn(move || loop {
            match rx.recv() {
                Ok(Ok(task_info)) => {
                    if task_info == exit_msg {
                        log::debug!("pasteboard item data provider: exit");
                        break;
                    }
                    tx_remove_file.send(task_info.source_path.clone()).ok();
                    observer.lock().unwrap().start(task_info);
                }
                Ok(Err(e)) => {
                    log::error!("pasteboard item data provider, inner error: {e}");
                }
                Err(e) => {
                    log::error!("pasteboard item data provider, error: {e}");
                    break;
                }
            }
        })
    }

    fn init_thread_remove_file(rx: Receiver<String>) -> thread::JoinHandle<()> {
        thread::spawn(move || {
            let mut cur_file: Option<String> = None;
            loop {
                match rx.recv_timeout(Duration::from_secs(30)) {
                    Ok(path) => {
                        if let Some(file) = cur_file.take() {
                            if !file.is_empty() {
                                std::fs::remove_file(&file).ok();
                            }
                        }
                        if !path.is_empty() {
                            cur_file = Some(path);
                        }
                    }
                    Err(e) => {
                        if let Some(file) = cur_file.take() {
                            if !file.is_empty() {
                                std::fs::remove_file(&file).ok();
                            }
                        }
                        if e == RecvTimeoutError::Disconnected {
                            break;
                        }
                    }
                }
            }
        })
    }

    // Just removing the file can also make paste option in the context menu disappear.
    fn empty_clipboard_(&mut self, _conn_id: i32) -> bool {
        self.tx_remove_file
            .as_ref()
            .map(|tx| tx.send("".to_string()).ok());
        true
    }

    fn temp_files_count() -> usize {
        let mut count = 0;
        if let Ok(entries) = placeholder_dir().and_then(std::fs::read_dir) {
            for entry in entries {
                if let Ok(entry) = entry {
                    let path = entry.path();
                    if path.is_file() {
                        if let Some(file_name) = path.file_name() {
                            if let Some(file_name_str) = file_name.to_str() {
                                if file_name_str.starts_with(TEMP_FILE_PREFIX) {
                                    count += 1;
                                }
                            }
                        }
                    }
                }
            }
        }
        count
    }

    fn server_clip_file_(&mut self, conn_id: i32, msg: ClipboardFile) -> Result<(), CliprdrError> {
        match msg {
            ClipboardFile::FormatList { format_list } => {
                let temp_files = Self::temp_files_count();
                if temp_files >= 3 {
                    // The temp files should be 0 or 1 in normal case.
                    // We should not continue to paste files if there are more than 3 temp files.
                    return Err(CliprdrError::CommonError {
                        description: format!(
                            "too many temp files, current: {}, limit: {}",
                            temp_files, 3
                        ),
                    });
                }

                let task_lock = self.paste_task.lock().unwrap();
                if !task_lock.is_finished() {
                    return Err(CliprdrError::CommonError {
                        description: "previous file paste task is not finished".to_string(),
                    });
                }
                self.handle_format_list(conn_id, format_list)?;
            }
            ClipboardFile::FormatDataResponse {
                msg_flags,
                format_data,
            } => {
                self.handle_format_data_response(conn_id, msg_flags, format_data)?;
            }
            ClipboardFile::FileContentsResponse {
                msg_flags,
                stream_id,
                requested_data,
            } => {
                self.handle_file_contents_response(conn_id, msg_flags, stream_id, requested_data)?;
            }
            ClipboardFile::TryEmpty => self.handle_try_empty(conn_id),
            _ => {}
        }
        Ok(())
    }

    fn handle_format_list(
        &self,
        conn_id: i32,
        format_list: Vec<(i32, String)>,
    ) -> Result<(), CliprdrError> {
        if let Some(tx_handle) = self.tx_handle.as_ref() {
            if !format_list
                .iter()
                .find(|(_, name)| name == FILECONTENTS_FORMAT_NAME)
                .map(|(id, _)| *id)
                .is_some()
            {
                return Err(CliprdrError::CommonError {
                    description: "no file contents format found".to_string(),
                });
            };
            let Some(file_descriptor_id) = format_list
                .iter()
                .find(|(_, name)| name == FILEDESCRIPTORW_FORMAT_NAME)
                .map(|(id, _)| *id)
            else {
                return Err(CliprdrError::CommonError {
                    description: "no file descriptor format found".to_string(),
                });
            };

            autoreleasepool(|_| self.set_clipboard_item(tx_handle, conn_id, file_descriptor_id))?;
        } else {
            return Err(CliprdrError::CommonError {
                description: "pasteboard context is not inited".to_string(),
            });
        }
        Ok(())
    }

    fn set_clipboard_item(
        &self,
        tx_handle: &ContextInfo,
        conn_id: i32,
        file_descriptor_id: i32,
    ) -> Result<(), CliprdrError> {
        let tx = tx_handle.tx.clone();
        let provider = create_pasteboard_file_url_provider(
            PasteObserverInfo {
                file_descriptor_id,
                conn_id,
                source_path: "".to_string(),
                target_path: "".to_string(),
            },
            tx,
        );
        unsafe {
            let types = NSArray::from_vec(vec![NSString::from_str(
                &NSPasteboardTypeFileURL.to_string(),
            )]);
            let item = objc2_app_kit::NSPasteboardItem::new();
            item.setDataProvider_forTypes(&ProtocolObject::from_id(provider), &types);
            let mut owned = PASTEBOARD_STATE.lock().unwrap();
            // Universal Clipboard would hand the placeholder to the user's other Macs, where it
            // replaces the file they copied.
            let change_count = self.pasteboard.prepareForNewContentsWithOptions(
                NSPasteboardContentsOptions::NSPasteboardContentsCurrentHostOnly,
            );
            if !self
                .pasteboard
                .writeObjects(&Id::cast(NSArray::from_vec(vec![item])))
            {
                owned.clear();
                return Err(CliprdrError::CommonError {
                    description: "failed to write objects".to_string(),
                });
            }
            owned.record(change_count);
        }
        Ok(())
    }

    fn handle_format_data_response(
        &self,
        conn_id: i32,
        msg_flags: i32,
        format_data: Vec<u8>,
    ) -> Result<(), CliprdrError> {
        log::debug!("handle format data response, msg_flags: {msg_flags}");
        if msg_flags != 0x1 {
            // return failure message?
        }

        let mut task_lock = self.paste_task.lock().unwrap();
        let target_dir = PASTE_OBSERVER_INFO
            .lock()
            .unwrap()
            .as_ref()
            .map(|task| task.target_path.clone());
        // unreachable in normal case
        let Some(target_dir) = target_dir.as_ref().map(|d| Path::new(d).parent()).flatten() else {
            return Err(CliprdrError::CommonError {
                description: "failed to get parent path".to_string(),
            });
        };
        // unreachable in normal case
        if !target_dir.exists() {
            return Err(CliprdrError::CommonError {
                description: "target path does not exist".to_string(),
            });
        }
        let target_dir = target_dir.to_owned();
        match FileDescription::parse_file_descriptors(format_data, conn_id) {
            Ok(files) => {
                task_lock.start(target_dir, files);
                Ok(())
            }
            Err(e) => {
                PASTE_OBSERVER_INFO
                    .lock()
                    .unwrap()
                    .replace(PasteObserverInfo::default());
                Err(e)
            }
        }
    }

    fn handle_file_contents_response(
        &self,
        conn_id: i32,
        msg_flags: i32,
        stream_id: i32,
        requested_data: Vec<u8>,
    ) -> Result<(), CliprdrError> {
        log::debug!("handle file contents response");
        self.tx_paste_task
            .send(FileContentsResponse {
                conn_id,
                msg_flags,
                stream_id,
                requested_data,
            })
            .ok();
        Ok(())
    }

    fn handle_try_empty(&mut self, conn_id: i32) {
        log::debug!("empty_clipboard called");
        let ret = self.empty_clipboard_(conn_id);
        log::debug!(
            "empty_clipboard called, conn_id {}, return {}",
            conn_id,
            ret
        );
    }
}

fn handle_paste_result(task_info: &PasteObserverInfo) {
    log::info!(
        "file {} is pasted to {}",
        &task_info.source_path,
        &task_info.target_path
    );
    if Path::new(&task_info.target_path).parent().is_none() {
        log::error!(
            "failed to get parent path of {}, no need to perform pasting",
            &task_info.target_path
        );
        return;
    }

    PASTE_OBSERVER_INFO
        .lock()
        .unwrap()
        .replace(task_info.clone());
    // to-do: add a timeout to clear data in `PASTE_OBSERVER_INFO`.
    std::fs::remove_file(&task_info.source_path).ok();
    std::fs::remove_file(&task_info.target_path).ok();
    let data = ClipboardFile::FormatDataRequest {
        requested_format_id: task_info.file_descriptor_id,
    };
    allow_err!(send_data(task_info.conn_id as _, data));
}

#[inline]
pub fn create_pasteboard_context() -> ResultType<Box<PasteboardContext>> {
    let pasteboard: Option<Id<NSPasteboard>> =
        unsafe { msg_send_id![NSPasteboard::class(), generalPasteboard] };
    let Some(pasteboard) = pasteboard else {
        bail!("failed to get general pasteboard");
    };
    let mut observer = PasteObserver::new();
    observer.init(handle_paste_result)?;
    let (tx, rx) = channel();
    let mut context = Box::new(PasteboardContext {
        pasteboard,
        observer: Arc::new(Mutex::new(observer)),
        tx_handle: None,
        tx_remove_file: None,
        remove_file_handle: None,
        tx_paste_task: tx,
        paste_task: Arc::new(Mutex::new(PasteTask::new(rx))),
    });
    context.init();
    Ok(context)
}

pub struct PasteboardLock(MutexGuard<'static, OwnedFileUrlChangeCount>);

impl PasteboardLock {
    pub fn is_rustdesk_file_url_current(&mut self) -> bool {
        self.matches_pasteboard_with(|| {
            autoreleasepool(|_| unsafe {
                let pasteboard: Option<Id<NSPasteboard>> =
                    msg_send_id![NSPasteboard::class(), generalPasteboard];
                pasteboard.map(|pb| pb.changeCount())
            })
        })
    }

    pub fn clear_file_url_change_count(&mut self) {
        self.0.clear();
    }

    fn matches_pasteboard_with<F>(&mut self, read_current: F) -> bool
    where
        F: FnOnce() -> Option<isize>,
    {
        self.0.matches_with(read_current)
    }
}

pub fn lock_pasteboard() -> PasteboardLock {
    PasteboardLock(PASTEBOARD_STATE.lock().unwrap())
}

#[cfg(test)]
mod tests {
    use super::*;
    use objc2::msg_send;

    #[test]
    fn change_count_check_skips_lazy_provider_until_external_read() {
        struct TempFileGuard(String);
        impl Drop for TempFileGuard {
            fn drop(&mut self) {
                if let Err(e) = std::fs::remove_file(&self.0) {
                    eprintln!("failed to remove temp file {}: {e}", self.0);
                }
            }
        }

        struct UniquePasteboardGuard(Id<NSPasteboard>);
        impl Drop for UniquePasteboardGuard {
            fn drop(&mut self) {
                PASTEBOARD_STATE
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .clear();
                let _: () = unsafe { msg_send![&*self.0, releaseGlobally] };
            }
        }

        let pasteboard: Option<Id<NSPasteboard>> =
            unsafe { msg_send_id![NSPasteboard::class(), pasteboardWithUniqueName] };
        let pasteboard = pasteboard.expect("failed to create unique pasteboard");
        let _pb_guard = UniquePasteboardGuard(pasteboard.clone());
        let (tx, rx) = channel();
        let (tx_paste_task, rx_paste_task) = channel();
        let context = PasteboardContext {
            pasteboard: pasteboard.clone(),
            observer: Arc::new(Mutex::new(PasteObserver::new())),
            tx_handle: Some(ContextInfo {
                tx,
                handle: thread::spawn(|| {}),
            }),
            tx_remove_file: None,
            remove_file_handle: None,
            tx_paste_task,
            paste_task: Arc::new(Mutex::new(PasteTask::new(rx_paste_task))),
        };

        let before_count = PasteboardContext::temp_files_count();
        autoreleasepool(|_| {
            context
                .set_clipboard_item(context.tx_handle.as_ref().unwrap(), 9, 7)
                .unwrap();
        });

        let tracked = {
            let mut pb_lock = lock_pasteboard();
            pb_lock.matches_pasteboard_with(|| Some(unsafe { pasteboard.changeCount() }))
        };
        assert!(tracked, "written lazy item should be tracked");
        assert!(
            rx.try_recv().is_err(),
            "changeCount check must not invoke lazy file-url provider"
        );
        assert_eq!(PasteboardContext::temp_files_count(), before_count);

        let url = unsafe { pasteboard.stringForType(NSPasteboardTypeFileURL) }
            .expect("external read should resolve lazy file URL")
            .to_string();
        let task_info = rx
            .try_recv()
            .expect("external read should notify provider channel")
            .expect("provider should create placeholder file");
        let _guard = TempFileGuard(task_info.source_path.clone());

        assert!(url.ends_with(&task_info.source_path));
        assert!(Path::new(&task_info.source_path).exists());

        let still_tracked = {
            let mut pb_lock = lock_pasteboard();
            pb_lock.clear_file_url_change_count();
            pb_lock.matches_pasteboard_with(|| Some(unsafe { pasteboard.changeCount() }))
        };
        assert!(!still_tracked);
    }
}
