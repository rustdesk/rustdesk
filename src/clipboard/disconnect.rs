use hbb_common::{tokio::task, ResultType};

pub(crate) async fn clear_host() -> ResultType<()> {
    task::spawn_blocking(clear).await?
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
    }
}
