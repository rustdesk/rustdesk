use base::{
    file_drop::{packet, MAX_READ},
    message_proto::{file_drop::Union, FileDrop, FileDropRead, Message},
};
use hbb_common::{
    anyhow::{anyhow, ensure},
    bytes::Bytes,
    log,
    tokio::{self, sync::Semaphore},
    ResultType,
};
use std::{
    sync::{
        mpsc::{self, Receiver, SyncSender},
        Arc, Weak,
    },
    time::Duration,
};

#[cfg(target_os = "linux")]
#[path = "unix/file_drop.rs"]
mod native;
#[cfg(target_os = "macos")]
#[path = "unix/macos/file_drop.rs"]
mod native;
#[cfg(windows)]
#[path = "windows/file_drop.rs"]
mod native;

// A single native drag can own the desktop pointer at a time.
static DESKTOP: Semaphore = Semaphore::const_new(1);
const READ_TIMEOUT: Duration = Duration::from_secs(30);

#[cfg(target_os = "linux")]
pub fn drop_in_progress() -> bool {
    DESKTOP.available_permits() == 0
}

type SendMessage = Box<dyn Fn(Message) -> ResultType<()> + Send>;

#[cfg(target_os = "linux")]
type WaylandDrop = fn((i32, i32), String, &dyn Fn() -> bool) -> ResultType<()>;

#[derive(Default)]
pub struct Target {
    pending: Option<(u64, Arc<SyncSender<Bytes>>)>,
    #[cfg(target_os = "linux")]
    pub wayland_drop: Option<WaylandDrop>,
}

impl Target {
    pub fn cancel(&mut self) {
        self.pending = None;
    }

    pub fn receive(&mut self, request: FileDrop, send: SendMessage) -> ResultType<()> {
        let id = request.id;
        match request.union {
            Some(Union::Start(start)) => {
                let Ok(permit) = DESKTOP.try_acquire() else {
                    return send(packet(
                        id,
                        Union::Error("Another drop is in progress".into()),
                    ));
                };
                let (tx, rx) = mpsc::sync_channel(1);
                let tx = Arc::new(tx);
                let pending = Arc::downgrade(&tx);
                self.pending = Some((id, tx));
                #[cfg(target_os = "linux")]
                let wayland_drop = self.wayland_drop;
                tokio::task::spawn_blocking(move || {
                    let mut reader = Reader {
                        id,
                        pending,
                        rx,
                        send,
                        buffer: Bytes::new(),
                        #[cfg(target_os = "linux")]
                        wayland_drop,
                        #[cfg(not(target_os = "linux"))]
                        error: None,
                    };
                    let result = native::perform(start, &mut reader);
                    drop(permit);
                    let reply = match result {
                        Ok(()) => Union::Done(true),
                        Err(error) => Union::Error(error.to_string()),
                    };
                    if let Err(error) = (reader.send)(packet(id, reply)) {
                        log::trace!("File drop result delivery failed: {error}");
                    }
                });
            }
            Some(Union::Data(data)) => {
                let Some((active, tx)) = &self.pending else {
                    return Err(anyhow!("No active file drop"));
                };
                ensure!(*active == id, "Mismatched file drop");
                ensure!(data.len() <= MAX_READ as usize, "Oversized file block");
                tx.try_send(data)
                    .map_err(|_| anyhow!("Unexpected file block"))?;
            }
            Some(Union::Error(_)) if self.pending.as_ref().map(|p| p.0) == Some(id) => {
                self.cancel()
            }
            _ => return Err(anyhow!("Unexpected file drop message")),
        }
        Ok(())
    }
}

struct Reader {
    id: u64,
    // Target owns the only sender. Revocation and disconnect both drop it.
    pending: Weak<SyncSender<Bytes>>,
    rx: Receiver<Bytes>,
    send: SendMessage,
    buffer: Bytes,
    #[cfg(target_os = "linux")]
    wayland_drop: Option<WaylandDrop>,
    #[cfg(not(target_os = "linux"))]
    error: Option<hbb_common::anyhow::Error>,
}

impl Reader {
    fn cancelled(&self) -> bool {
        self.pending.strong_count() == 0
    }

    fn read(&mut self, range: &Range) -> ResultType<()> {
        ensure!(!self.cancelled(), "File drop cancelled");
        let request = FileDropRead {
            index: range.index,
            offset: range.offset,
            length: range.length,
            ..Default::default()
        };
        (self.send)(packet(self.id, Union::Read(request)))?;
        let block = self.rx.recv_timeout(READ_TIMEOUT);
        ensure!(!self.cancelled(), "File drop cancelled");
        self.buffer = block?;
        ensure!(
            self.buffer.len() == range.length as usize,
            "Invalid file block size"
        );
        Ok(())
    }
}

#[repr(C)]
struct Range {
    offset: u64,
    index: u32,
    length: u32,
}
