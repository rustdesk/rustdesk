use arboard::{ClipboardData, ClipboardFormat};
use clipboard_master::ClipboardEmptyCheck;
use hbb_common::ResultType;

#[derive(Clone)]
pub(crate) enum ClipboardRead {
    Initial,
    Changed,
    Cleared(usize, ClipboardEmptyCheck),
}

impl ClipboardRead {
    pub(super) fn empty_formats(
        self,
        formats: &[ClipboardFormat],
        current_generation: impl Fn() -> usize,
    ) -> ResultType<Vec<ClipboardData>> {
        if !formats
            .iter()
            .any(|format| matches!(format, ClipboardFormat::Text))
        {
            return Ok(Vec::new());
        }
        let cleared = match self {
            Self::Initial => false,
            // A newer change may contain only a format RustDesk cannot read.
            Self::Cleared(generation, still_empty) => {
                generation == current_generation()
                    && still_empty()?
                    && generation == current_generation()
            }
            #[cfg(target_os = "windows")]
            Self::Changed => crate::platform::windows::is_clipboard_empty()?,
            #[cfg(not(target_os = "windows"))]
            Self::Changed => false,
        };
        if cleared {
            Ok(vec![ClipboardData::Text(String::new())])
        } else {
            Ok(Vec::new())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::ClipboardRead;
    use crate::clipboard::{proto, RUSTDESK_CLIPBOARD_OWNER_FORMAT};
    use arboard::{ClipboardData, ClipboardFormat};
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    };

    const CURRENT: usize = 1;

    #[test]
    #[ignore = "requires an isolated desktop clipboard"]
    fn a_native_clear_only_reads_the_selection_that_reported_it() {
        use crate::clipboard::{clipboard_listener, ClipboardContext, ClipboardSide};

        let mut ctx = ClipboardContext::new().unwrap();
        ctx.inner
            .set_text("RustDesk clipboard test other seat")
            .unwrap();
        let generation = clipboard_listener::current_generation();
        let read = ClipboardRead::Cleared(generation, Arc::new(|| Ok(true)));
        let data = ctx.get(ClipboardSide::Client, read).unwrap();
        assert!(matches!(data.as_slice(), [ClipboardData::Text(text)] if text.is_empty()));

        let stale = ClipboardRead::Cleared(generation, Arc::new(|| Ok(false)));
        assert!(ctx.get(ClipboardSide::Client, stale).unwrap().is_empty());
    }

    #[test]
    #[ignore = "requires an isolated desktop clipboard"]
    fn cleared_rich_formats_do_not_produce_an_initial_message() {
        use crate::clipboard::{read_clipboard_message, ClipboardContext, ClipboardSide};

        let mut ctx = Some(ClipboardContext::new().unwrap());
        ctx.as_mut()
            .unwrap()
            .inner
            .set_formats(&[
                ClipboardData::Text(String::new()),
                ClipboardData::Html("<b>RustDesk clipboard test</b>".into()),
            ])
            .unwrap();
        let initial = |ctx: &mut _| {
            read_clipboard_message(ctx, ClipboardSide::Client, ClipboardRead::Initial)
        };
        assert!(initial(&mut ctx).is_some());
        ctx.as_mut()
            .unwrap()
            .inner
            .set_formats(&[
                ClipboardData::Text(String::new()),
                ClipboardData::Html(String::new()),
            ])
            .unwrap();
        assert!(initial(&mut ctx).is_none());
    }

    #[test]
    fn native_clear_sends_one_empty_text_entry() {
        let data = ClipboardRead::Cleared(CURRENT, Arc::new(|| Ok(true)))
            .empty_formats(&[ClipboardFormat::Text], || CURRENT)
            .unwrap();
        let message = proto::create_multi_clipboards(data);
        let received = proto::from_multi_clipboards(message.clipboards);
        assert!(matches!(received.as_slice(), [ClipboardData::Text(text)] if text.is_empty()));
    }

    #[test]
    fn initial_stale_and_non_text_reads_do_not_clear_the_peer() {
        let text = &[ClipboardFormat::Text];
        let owner = &[ClipboardFormat::Special(RUSTDESK_CLIPBOARD_OWNER_FORMAT)];
        for (read, formats) in [
            (ClipboardRead::Initial, text),
            (
                ClipboardRead::Cleared(CURRENT - 1, Arc::new(|| Ok(true))),
                text,
            ),
            (
                ClipboardRead::Cleared(CURRENT, Arc::new(|| Ok(false))),
                text,
            ),
            (
                ClipboardRead::Cleared(CURRENT, Arc::new(|| Ok(true))),
                owner,
            ),
            #[cfg(not(target_os = "windows"))]
            (ClipboardRead::Changed, text),
        ] {
            assert!(read.empty_formats(formats, || CURRENT).unwrap().is_empty());
        }

        let generation = Arc::new(AtomicUsize::new(CURRENT));
        let changed = generation.clone();
        let clear = ClipboardRead::Cleared(
            CURRENT,
            Arc::new(move || {
                changed.fetch_add(1, Ordering::SeqCst);
                Ok(true)
            }),
        );
        assert!(clear
            .empty_formats(text, || generation.load(Ordering::SeqCst))
            .unwrap()
            .is_empty());
    }
}
