use super::{InputMouse, MessageInput};
use crate::input::{MOUSE_TYPE_MASK, MOUSE_TYPE_MOVE};
use std::{
    sync::mpsc::{Receiver, RecvTimeoutError},
    time::Duration,
};

pub(super) struct InputReceiver {
    receiver: Receiver<MessageInput>,
    pending: Option<MessageInput>,
}

fn same_motion(a: &InputMouse, b: &InputMouse) -> bool {
    a.simulate == b.simulate
        && a.show_cursor == b.show_cursor
        && a.msg.mask == b.msg.mask
        && a.msg.modifiers == b.msg.modifiers
}

impl InputReceiver {
    pub(super) fn new(receiver: Receiver<MessageInput>) -> Self {
        Self {
            receiver,
            pending: None,
        }
    }

    pub(super) fn recv_timeout(
        &mut self,
        timeout: Duration,
    ) -> Result<MessageInput, RecvTimeoutError> {
        let mut event = match self.pending.take() {
            Some(event) => event,
            None => self.receiver.recv_timeout(timeout)?,
        };
        let MessageInput::Mouse(mouse) = &mut event else {
            return Ok(event);
        };
        if !mouse.simulate || mouse.msg.mask & MOUSE_TYPE_MASK != MOUSE_TYPE_MOVE {
            return Ok(event);
        }
        // Never wait for another position or skip the target of a click, wheel or key.
        for next in self.receiver.try_iter() {
            match next {
                MessageInput::Mouse(m) if same_motion(mouse, &m) => *mouse = m,
                other => {
                    // try_iter() already removed this event from the queue.
                    // For [drag(10), drag(20), release, move(30)], return drag(20) now,
                    // save the release for the next call, and leave move(30) queued.
                    self.pending = Some(other);
                    break;
                }
            }
        }
        Ok(event)
    }
}

#[cfg(test)]
mod tests {
    use super::super::{InputMouse, MessageInput, MouseEvent};
    use super::InputReceiver;
    use crate::input::{MOUSE_BUTTON_LEFT, MOUSE_TYPE_DOWN, MOUSE_TYPE_MOVE, MOUSE_TYPE_UP};
    use std::{sync::mpsc, time::Duration};

    fn mouse(mask: i32, x: i32) -> MessageInput {
        MessageInput::Mouse(InputMouse {
            msg: MouseEvent {
                mask,
                x,
                ..Default::default()
            },
            conn_id: 1,
            username: String::new(),
            argb: 0,
            simulate: true,
            show_cursor: false,
        })
    }

    #[test]
    fn queued_drag_keeps_the_drop_and_next_click_targets() {
        let (tx, rx) = mpsc::channel();
        let left = MOUSE_BUTTON_LEFT << 3;
        let down = (left | MOUSE_TYPE_DOWN, 0);
        let up = (left | MOUSE_TYPE_UP, 0);
        let drag = left | MOUSE_TYPE_MOVE;
        let drop_at = (drag, 640);
        let target = (MOUSE_TYPE_MOVE, 320);
        let moves = (1..=drop_at.1).map(|x| (drag, x));
        let stroke = [down].into_iter().chain(moves).chain([up]);
        for (mask, x) in stroke.chain([target, down, up]) {
            tx.send(mouse(mask, x)).unwrap();
        }
        drop(tx);
        let mut input = InputReceiver::new(rx);
        let mut events = Vec::new();
        while let Ok(MessageInput::Mouse(event)) = input.recv_timeout(Duration::ZERO) {
            events.push((event.msg.mask, event.msg.x));
        }
        assert_eq!(events, [down, drop_at, up, target, down, up]);
    }
}
