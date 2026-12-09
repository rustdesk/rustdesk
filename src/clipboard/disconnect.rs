use super::ClipboardSide;
use crate::server::SessionKey;
use base::message_proto::Clipboard;
use hbb_common::{
    tokio::{
        sync::{watch, RwLock},
        task,
    },
    ResultType,
};
use std::sync::Mutex;

// Disconnect cleanup waits for accepted host writes from every connection.
static HOST_WRITES: RwLock<()> = RwLock::const_new(());

pub(crate) struct HostSession {
    id: i32,
    latest: watch::Sender<i32>,
}

impl HostSession {
    pub(crate) fn new(key: SessionKey, id: i32) -> Self {
        use std::collections::HashMap;
        lazy_static::lazy_static! {
            static ref SESSIONS: Mutex<HashMap<SessionKey, watch::Sender<i32>>> = Default::default();
        }
        // A connection holds a sender. A queued Wayland paste holds a receiver until it finishes.
        let mut sessions = SESSIONS.lock().unwrap();
        sessions.retain(|_, rounds| rounds.sender_count() > 1 || rounds.receiver_count() != 0);
        let latest = sessions
            .entry(key)
            .or_insert_with(|| watch::Sender::new(id));
        latest.send_modify(|current| *current = (*current).max(id));
        Self {
            id,
            latest: latest.clone(),
        }
    }

    #[cfg(target_os = "linux")]
    pub(crate) fn pending_paste(&self) -> watch::Receiver<i32> {
        self.latest.subscribe()
    }

    pub(crate) async fn clear_on_disconnect(self) {
        #[cfg(target_os = "linux")]
        if !crate::platform::is_x11() {
            // Each round has its own input worker. Drain their pastes without delaying screen lock.
            task::spawn(async move {
                if *self.latest.borrow() == self.id {
                    self.latest.closed().await;
                    self.clear().await;
                }
            });
            return;
        }
        self.clear().await;
    }

    async fn clear(self) {
        if let Err(error) = clear_host(move || *self.latest.borrow() > self.id).await {
            hbb_common::log::warn!("Failed to clear the host clipboard on disconnect: {error}");
        }
    }
}

#[cfg(not(target_os = "android"))]
type Publish = Box<dyn FnOnce() + Send>;

#[derive(Default)]
pub(crate) struct ClipboardWriter {
    #[cfg(not(target_os = "android"))]
    sender: Option<std::sync::mpsc::Sender<Publish>>,
}

impl ClipboardWriter {
    pub(crate) async fn update(&mut self, clipboards: Vec<Clipboard>, side: ClipboardSide) {
        let result = self
            .write(side, move || {
                #[cfg(not(target_os = "android"))]
                super::update_clipboard_(clipboards, side);
                #[cfg(target_os = "android")]
                super::handle_msg_multi_clipboards(base::message_proto::MultiClipboards {
                    clipboards,
                    ..Default::default()
                });
            })
            .await;
        if let Err(error) = result {
            hbb_common::throttled_log!(
                std::time::Duration::from_secs(60),
                warn,
                "Failed to queue clipboard update: {}",
                error
            );
        }
    }

    async fn write(
        &mut self,
        side: ClipboardSide,
        write: impl FnOnce() + Send + 'static,
    ) -> ResultType<()> {
        let pending = match side {
            ClipboardSide::Host => Some(HOST_WRITES.read().await),
            ClipboardSide::Client => None,
        };
        let publish = move || {
            let _pending = pending;
            write();
        };
        #[cfg(not(target_os = "android"))]
        self.enqueue(Box::new(publish))?;
        #[cfg(target_os = "android")]
        publish();
        Ok(())
    }

    #[cfg(not(target_os = "android"))]
    fn enqueue(&mut self, publish: Publish) -> ResultType<()> {
        let sender = match &self.sender {
            Some(sender) => sender,
            None => {
                let (sender, receiver) = std::sync::mpsc::channel::<Publish>();
                // Decode and publish in receive order without blocking the connection's I/O.
                std::thread::Builder::new().spawn(move || {
                    for publish in receiver {
                        publish();
                    }
                })?;
                self.sender.insert(sender)
            }
        };
        if sender.send(publish).is_err() {
            self.sender = None;
            hbb_common::bail!("Clipboard writer stopped");
        }
        Ok(())
    }
}

async fn clear_host(reconnected: impl Fn() -> bool + Send + 'static) -> ResultType<()> {
    if reconnected() {
        return Ok(());
    }
    let exclusive = HOST_WRITES.write().await;
    task::spawn_blocking(move || {
        let _exclusive = exclusive;
        if reconnected() {
            return Ok(());
        }
        clear()
    })
    .await?
}

#[cfg(target_os = "linux")]
fn clear() -> ResultType<()> {
    // RustDesk's paste-as-keystrokes path can place text in both CLIPBOARD and PRIMARY.
    super::set_text_clipboard_with_owner_sync("", super::ClipboardSide::Host)
}

#[cfg(not(any(target_os = "android", target_os = "linux")))]
fn clear() -> ResultType<()> {
    use super::{append_owner_marker, ClipboardContext, ClipboardSide, CLIPBOARD_CTX};
    use arboard::ClipboardData;

    let mut context = CLIPBOARD_CTX.lock().unwrap();
    let ctx = match context.as_mut() {
        Some(ctx) => ctx,
        None => context.insert(ClipboardContext::new()?),
    };
    // The usual host marker stops the empty update from being echoed to other controllers.
    ctx.set(&append_owner_marker(
        vec![ClipboardData::Text(String::new())],
        ClipboardSide::Host,
    ))
}

#[cfg(target_os = "android")]
fn clear() -> ResultType<()> {
    use base::message_proto::{Clipboard, MultiClipboards};
    use hbb_common::protobuf::Message;

    let update = MultiClipboards {
        clipboards: vec![Clipboard::new()],
        ..Default::default()
    };
    scrap::android::ffi::call_clipboard_manager_update_clipboard(&update.write_to_bytes()?)?;
    Ok(())
}

#[cfg(all(test, not(target_os = "android")))]
mod tests {
    use crate::clipboard::{ClipboardContext, ClipboardRead, ClipboardSide};
    use arboard::{ClipboardData, ClipboardFormat};
    use hbb_common::{futures::poll, tokio};
    use std::sync::mpsc;

    #[test]
    #[ignore = "requires an isolated desktop clipboard"]
    fn disconnect_clears_host_content_without_echoing_it() {
        let mut host = ClipboardContext::new().unwrap();
        host.set(&[
            ClipboardData::Text("copied on the host".into()),
            ClipboardData::Html("<b>copied on the host</b>".into()),
        ])
        .unwrap();
        assert_eq!(host.inner.get_text().unwrap(), "copied on the host");

        super::clear().unwrap();

        assert_eq!(host.inner.get_text().unwrap(), "");
        let rich = host.get_formats(&[ClipboardFormat::Html]).unwrap();
        assert!(rich
            .iter()
            .all(|item| matches!(item, ClipboardData::Html(html) if html.is_empty())));
        assert!(host
            .get(ClipboardSide::Host, ClipboardRead::Changed)
            .unwrap()
            .is_empty());

        let runtime = tokio::runtime::Builder::new_current_thread()
            .max_blocking_threads(1)
            .build()
            .unwrap();
        runtime.block_on(verify_pending_disconnect(&mut host));
    }

    async fn verify_pending_disconnect(host: &mut ClipboardContext) {
        let (publish, pending) = mpsc::channel();
        let (written, finished) = tokio::sync::oneshot::channel();
        let mut writer = super::ClipboardWriter::default();
        writer
            .write(ClipboardSide::Host, move || {
                pending.recv().unwrap();
                super::super::do_update_clipboard_(
                    vec![ClipboardData::Text("remote copy".into())],
                    ClipboardSide::Host,
                );
                written.send(()).unwrap();
            })
            .await
            .unwrap();
        let mut clear = std::pin::pin!(super::clear_host(|| false));
        assert!(poll!(clear.as_mut()).is_pending());
        // Drain any cleanup queued ahead of the pending write on the sole blocking worker.
        tokio::task::spawn_blocking(|| ()).await.unwrap();
        publish.send(()).unwrap();
        finished.await.unwrap();
        clear.await.unwrap();
        assert_eq!(host.inner.get_text().unwrap(), "");

        let (release, busy) = mpsc::channel();
        tokio::task::spawn_blocking(move || busy.recv().unwrap());
        let (reconnect, resumed) = mpsc::channel();
        let mut clear = std::pin::pin!(super::clear_host(move || resumed.try_recv().is_ok()));
        assert!(poll!(clear.as_mut()).is_pending());
        reconnect.send(()).unwrap();
        host.inner.set_text("replacement copy").unwrap();
        release.send(()).unwrap();
        clear.await.unwrap();
        assert_eq!(host.inner.get_text().unwrap(), "replacement copy");
    }
}
