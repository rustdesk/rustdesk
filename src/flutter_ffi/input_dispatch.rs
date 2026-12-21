use flutter_rust_bridge::{
    handler::{Executor, ReportDartErrorHandler, SimpleHandler, ThreadPoolExecutor},
    rust2dart::{IntoIntoDart, TaskCallback},
    IntoDart, SyncReturn, WrapInfo,
};
use hbb_common::{lazy_static, ResultType};
use std::{collections::VecDeque, panic::UnwindSafe, sync::Mutex};

pub(crate) struct InputExecutor;

lazy_static::lazy_static! {
    pub(crate) static ref FLUTTER_RUST_BRIDGE_HANDLER: SimpleHandler<InputExecutor, ReportDartErrorHandler> =
        SimpleHandler::new(InputExecutor, ReportDartErrorHandler);
}

// The bridge normally runs calls in parallel. A button release must not
// overtake its position or be overtaken by a later key or window event.
type Submit = Box<dyn FnOnce() + Send>;
static INPUT: Mutex<Option<VecDeque<Submit>>> = Mutex::new(None);

fn enqueue(submit: Submit) {
    let mut pending = INPUT.lock().unwrap();
    if let Some(queue) = pending.as_mut() {
        queue.push_back(submit);
        return;
    }
    *pending = Some(VecDeque::new());
    drop(pending);
    submit();
}

// Start the next call even if the bridge catches an error in this one.
struct NextInput;

impl Drop for NextInput {
    fn drop(&mut self) {
        let mut pending = INPUT.lock().unwrap();
        if let Some(submit) = pending.as_mut().and_then(VecDeque::pop_front) {
            drop(pending);
            submit();
        } else {
            *pending = None;
        }
    }
}

impl Executor for InputExecutor {
    fn execute<F, T, D>(&self, info: WrapInfo, task: F)
    where
        F: FnOnce(TaskCallback) -> ResultType<T> + Send + UnwindSafe + 'static,
        T: IntoIntoDart<D>,
        D: IntoDart,
    {
        let pool = ThreadPoolExecutor::new(ReportDartErrorHandler);
        if !matches!(
            info.debug_name,
            "session_send_mouse"
                | "session_send_pointer"
                | "session_handle_flutter_key_event"
                | "session_handle_flutter_raw_key_event"
                | "session_input_key"
        ) {
            return pool.execute(info, task);
        }
        enqueue(Box::new(move || {
            pool.execute(info, move |callback| {
                let _next = NextInput;
                task(callback)
            });
        }));
    }

    fn execute_sync<F, T>(&self, info: WrapInfo, task: F) -> ResultType<SyncReturn<T>>
    where
        F: FnOnce() -> ResultType<SyncReturn<T>> + UnwindSafe,
        T: IntoDart,
    {
        ThreadPoolExecutor::new(ReportDartErrorHandler).execute_sync(info, task)
    }
}

#[cfg(test)]
mod tests {
    use super::FLUTTER_RUST_BRIDGE_HANDLER;
    use flutter_rust_bridge::{FfiCallMode, Handler, WrapInfo};
    use std::{sync::mpsc, time::Duration};

    #[test]
    fn ctrl_drag_keeps_the_release_between_key_events() {
        const TIMEOUT: Duration = Duration::from_secs(3);
        let (send, events) = mpsc::channel();
        let (resume, wait) = mpsc::channel();
        let mut first = Some(wait);
        for (name, event) in [
            ("session_handle_flutter_key_event", "Ctrl down"),
            ("session_send_mouse", "drag release"),
            ("session_handle_flutter_raw_key_event", "Ctrl up"),
            ("session_get_toggle_option", "setting"),
        ] {
            let send = send.clone();
            let blocked = first.take();
            let info = WrapInfo {
                debug_name: name,
                mode: FfiCallMode::Normal,
                port: Some(0),
            };
            FLUTTER_RUST_BRIDGE_HANDLER.wrap::<_, _, _, ()>(info, move || {
                move |_| {
                    if let Some(wait) = blocked {
                        wait.recv_timeout(TIMEOUT)?;
                    }
                    send.send(event)?;
                    Ok(())
                }
            });
        }
        // While the first key is held up, an unrelated query must still run.
        let first = events.recv_timeout(TIMEOUT).unwrap();
        resume.send(()).unwrap();
        assert_eq!(first, "setting");
        for expected in ["Ctrl down", "drag release", "Ctrl up"] {
            assert_eq!(events.recv_timeout(TIMEOUT).unwrap(), expected);
        }
    }
}
