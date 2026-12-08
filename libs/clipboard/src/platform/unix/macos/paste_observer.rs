use super::pasteboard_context::PasteObserverInfo;
use fsevent::{self, StreamFlags};
use hbb_common::{log, ResultType};
use std::{
    sync::{
        mpsc::{channel, Receiver, RecvTimeoutError, Sender},
        Arc, Mutex,
    },
    thread,
    time::Duration,
};

enum FseventControl {
    Start,
    Stop,
    Exit,
}

struct FseventThreadInfo {
    tx: Sender<FseventControl>,
    handle: thread::JoinHandle<()>,
}

pub struct PasteObserver {
    exit: Arc<Mutex<bool>>,
    observer_info: Arc<Mutex<Option<PasteObserverInfo>>>,
    tx_handle_fsevent_thread: Option<FseventThreadInfo>,
    handle_observer_thread: Option<thread::JoinHandle<()>>,
}

impl Drop for PasteObserver {
    fn drop(&mut self) {
        *self.exit.lock().unwrap() = true;
        if let Some(handle_observer_thread) = self.handle_observer_thread.take() {
            handle_observer_thread.join().ok();
        }
        if let Some(tx_handle_fsevent_thread) = self.tx_handle_fsevent_thread.take() {
            tx_handle_fsevent_thread.tx.send(FseventControl::Exit).ok();
            tx_handle_fsevent_thread.handle.join().ok();
        }
    }
}

impl PasteObserver {
    const OBSERVE_TIMEOUT: Duration = Duration::from_secs(30);

    pub fn new() -> Self {
        Self {
            exit: Arc::new(Mutex::new(false)),
            observer_info: Default::default(),
            tx_handle_fsevent_thread: None,
            handle_observer_thread: None,
        }
    }

    pub fn init(&mut self, cb_pasted: fn(&PasteObserverInfo) -> ()) -> ResultType<()> {
        let (tx_observer, rx_observer) = channel::<fsevent::Event>();
        let handle_observer = Self::init_thread_observer(
            self.exit.clone(),
            self.observer_info.clone(),
            rx_observer,
            cb_pasted,
        );
        self.handle_observer_thread = Some(handle_observer);
        let (tx_control, rx_control) = channel::<FseventControl>();
        let handle_fsevent = Self::init_thread_fsevent(
            // Finder can paste into any folder the user can write to, on any volume.
            "/".to_string(),
            tx_observer,
            rx_control,
        );
        self.tx_handle_fsevent_thread = Some(FseventThreadInfo {
            tx: tx_control,
            handle: handle_fsevent,
        });
        Ok(())
    }

    #[inline]
    fn get_file_from_path(path: &String) -> String {
        let last_slash = path.rfind('/').or_else(|| path.rfind('\\'));
        match last_slash {
            Some(index) => path[index + 1..].to_string(),
            None => path.clone(),
        }
    }

    // Copying the placeholder clones it, and FSEvents reports that with the creation flag the
    // placeholder got earlier. FSEvents reports real paths, so `/tmp` shows up as `/private/tmp`.
    fn in_source_dir(path: &str, source_path: &str) -> bool {
        let real_dir = |p: &str| {
            let dir = std::path::Path::new(p).parent()?;
            std::fs::canonicalize(dir)
                .map_err(|e| {
                    hbb_common::throttled_log!(
                        Duration::from_secs(5),
                        warn,
                        "failed to resolve {}: {e}",
                        dir.display()
                    )
                })
                .ok()
        };
        let dir = real_dir(path);
        dir.is_some() && dir == real_dir(source_path)
    }

    // Every local account can list the placeholder's name in `/tmp`, and the stream covers the
    // whole disk, so a same-named file another account creates must not pick the paste target.
    fn created_by_current_user(path: &str) -> bool {
        use std::os::unix::fs::MetadataExt;
        match std::fs::symlink_metadata(path) {
            Ok(m) if m.uid() == unsafe { libc::geteuid() } => true,
            Ok(m) => {
                hbb_common::throttled_log!(
                    Duration::from_secs(5),
                    warn,
                    "ignore {path}: owned by uid {}",
                    m.uid()
                );
                false
            }
            Err(e) => {
                log::trace!("failed to stat {path}: {e}");
                false
            }
        }
    }

    fn init_thread_observer(
        exit: Arc<Mutex<bool>>,
        observer_info: Arc<Mutex<Option<PasteObserverInfo>>>,
        rx_observer: Receiver<fsevent::Event>,
        cb_pasted: fn(&PasteObserverInfo) -> (),
    ) -> thread::JoinHandle<()> {
        thread::spawn(move || loop {
            match rx_observer.recv_timeout(Duration::from_millis(300)) {
                Ok(event) => {
                    if (event.flag & StreamFlags::ITEM_CREATED) != StreamFlags::NONE
                        && (event.flag & StreamFlags::ITEM_REMOVED) == StreamFlags::NONE
                        && (event.flag & StreamFlags::IS_FILE) != StreamFlags::NONE
                    {
                        let source_file = observer_info
                            .lock()
                            .unwrap()
                            .as_ref()
                            .map(|x| Self::get_file_from_path(&x.source_path));
                        if let Some(source_file) = source_file {
                            let file = Self::get_file_from_path(&event.path);
                            if source_file == file {
                                if let Some(observer_info) = observer_info.lock().unwrap().as_mut()
                                {
                                    if Self::in_source_dir(&event.path, &observer_info.source_path)
                                    {
                                        continue;
                                    }
                                    if !Self::created_by_current_user(&event.path) {
                                        continue;
                                    }
                                    observer_info.target_path = event.path.clone();
                                    cb_pasted(observer_info);
                                }
                            }
                        }
                    }
                }
                Err(_) => {
                    if *(exit.lock().unwrap()) {
                        break;
                    }
                }
            }
        })
    }

    fn new_fsevent(dir: String, tx_observer: Sender<fsevent::Event>) -> fsevent::FsEvent {
        let mut evt = fsevent::FsEvent::new(vec![dir]);
        evt.observe_async(tx_observer).ok();
        evt
    }

    fn init_thread_fsevent(
        dir: String,
        tx_observer: Sender<fsevent::Event>,
        rx_control: Receiver<FseventControl>,
    ) -> thread::JoinHandle<()> {
        log::debug!("fsevent observe dir: {}", &dir);
        thread::spawn(move || {
            let mut fsevent = None;
            loop {
                match rx_control.recv_timeout(Self::OBSERVE_TIMEOUT) {
                    Ok(FseventControl::Start) => {
                        if fsevent.is_none() {
                            fsevent = Some(Self::new_fsevent(dir.clone(), tx_observer.clone()));
                        }
                    }
                    Ok(FseventControl::Stop) | Err(RecvTimeoutError::Timeout) => {
                        let _ = fsevent.as_mut().map(|e| e.shutdown_observe());
                        fsevent = None;
                    }
                    Ok(FseventControl::Exit) | Err(RecvTimeoutError::Disconnected) => {
                        break;
                    }
                }
            }
            log::info!("fsevent thread exit");
            let _ = fsevent.as_mut().map(|e| e.shutdown_observe());
        })
    }

    pub fn start(&mut self, observer_info: PasteObserverInfo) {
        if let Some(tx_handle_fsevent_thread) = self.tx_handle_fsevent_thread.as_ref() {
            self.observer_info.lock().unwrap().replace(observer_info);
            tx_handle_fsevent_thread.tx.send(FseventControl::Start).ok();
        }
    }

    pub fn stop(&mut self) {
        if let Some(tx_handle_fsevent_thread) = &self.tx_handle_fsevent_thread {
            self.observer_info = Default::default();
            tx_handle_fsevent_thread.tx.send(FseventControl::Stop).ok();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    static PASTED: Mutex<Option<Sender<String>>> = Mutex::new(None);

    fn on_pasted(info: &PasteObserverInfo) {
        if let Some(tx) = PASTED.lock().unwrap().as_ref() {
            tx.send(info.target_path.clone()).ok();
        }
    }

    #[test]
    fn paste_outside_home_dir_is_observed() {
        let (tx, rx) = channel();
        *PASTED.lock().unwrap() = Some(tx);
        // Not `TEMP_FILE_PREFIX`: a file left behind with it counts toward the limit that makes
        // `server_clip_file_` refuse file pastes.
        let name = format!("rustdesk-paste-observer-test-{}", uuid::Uuid::new_v4());
        let source = format!("/tmp/{name}");
        std::fs::File::create(&source).unwrap();
        // $TMPDIR is under /private/var/folders, outside the home directory.
        let target_dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        std::fs::create_dir(&target_dir).unwrap();
        let target = target_dir.join(&name);
        // FSEvents reports real paths: /private/var for /var.
        let expected = std::fs::canonicalize(&target_dir).unwrap().join(&name);

        let mut observer = PasteObserver::new();
        observer.init(on_pasted).unwrap();
        observer.start(PasteObserverInfo {
            source_path: source.clone(),
            ..Default::default()
        });
        thread::sleep(Duration::from_secs(1));
        // Like Finder, this clones the source, which raises an event for the source as well.
        std::fs::copy(&source, &target).unwrap();
        let pasted = rx.recv_timeout(Duration::from_secs(10));

        drop(observer);
        std::fs::remove_file(&source).ok();
        std::fs::remove_dir_all(&target_dir).ok();
        let pasted = pasted.expect("the paste was not observed");
        assert_eq!(std::path::PathBuf::from(pasted), expected);
    }
}
