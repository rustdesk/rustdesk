use base::message_proto::Clipboard;
use hbb_common::{
    tokio::{sync::RwLock, task},
    ResultType,
};

// A disconnect clear waits for accepted writes. Ordinary clipboard copies can still run concurrently.
static HOST_WRITES: RwLock<()> = RwLock::const_new(());

pub(crate) async fn update_host(clipboards: Vec<Clipboard>) {
    write_host(move || {
        #[cfg(not(target_os = "android"))]
        super::update_clipboard_(clipboards, super::ClipboardSide::Host);
        #[cfg(target_os = "android")]
        super::handle_msg_multi_clipboards(base::message_proto::MultiClipboards {
            clipboards,
            ..Default::default()
        });
    })
    .await;
}

async fn write_host(write: impl FnOnce() + Send + 'static) {
    let pending = HOST_WRITES.read().await;
    let publish = move || {
        let _pending = pending;
        write();
    };
    #[cfg(not(target_os = "android"))]
    std::thread::spawn(publish);
    #[cfg(target_os = "android")]
    publish();
}

pub(crate) async fn clear_host(reconnected: impl Fn() -> bool + Send + 'static) -> ResultType<()> {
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
        super::write_host(move || {
            pending.recv().unwrap();
            super::super::do_update_clipboard_(
                vec![ClipboardData::Text("remote copy".into())],
                ClipboardSide::Host,
            );
            written.send(()).unwrap();
        })
        .await;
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
