use base::message_proto::GamepadEvent;
use gilrs::{Axis, Button, Gamepad, GamepadId, Gilrs};
use hbb_common::log;
use std::{
    sync::mpsc::{self, Receiver, RecvTimeoutError, Sender},
    thread,
    time::Duration,
};

const MAX_PADS: usize = 4;
const POLL_INTERVAL: Duration = Duration::from_millis(8);

// XInput XINPUT_GAMEPAD button bits, as `GamepadEvent.buttons` carries them.
const BUTTONS: [(Button, u32); 15] = [
    (Button::DPadUp, 0x0001),
    (Button::DPadDown, 0x0002),
    (Button::DPadLeft, 0x0004),
    (Button::DPadRight, 0x0008),
    (Button::Start, 0x0010),
    (Button::Select, 0x0020),
    (Button::LeftThumb, 0x0040),
    (Button::RightThumb, 0x0080),
    (Button::LeftTrigger, 0x0100),
    (Button::RightTrigger, 0x0200),
    (Button::Mode, 0x0400),
    (Button::South, 0x1000),
    (Button::East, 0x2000),
    (Button::West, 0x4000),
    (Button::North, 0x8000),
];

/// Reads the local controllers until dropped.
pub(super) struct Forwarder {
    _stop: Sender<()>,
}

impl Forwarder {
    pub(super) fn start(send: impl Fn(GamepadEvent) + Send + 'static) -> Self {
        let (stop, stopped) = mpsc::channel();
        thread::spawn(move || run(stopped, send));
        Self { _stop: stop }
    }
}

fn run(stopped: Receiver<()>, send: impl Fn(GamepadEvent)) {
    let mut gilrs = match Gilrs::new() {
        Ok(gilrs) => gilrs,
        Err(err) => {
            log::warn!("Failed to read local gamepads: {}", err);
            return;
        }
    };
    // The index in this array is the controller's index on the wire.
    let mut slots: [Option<(GamepadId, GamepadEvent)>; MAX_PADS] = Default::default();
    loop {
        // Draining the queue is what refreshes the cached controller state.
        while gilrs.next_event().is_some() {}
        for (index, slot) in slots.iter_mut().enumerate() {
            let gone = slot.as_ref().map_or(false, |(id, _)| {
                !gilrs.gamepads().any(|(connected, _)| connected == *id)
            });
            if gone {
                *slot = None;
                send(disconnected(index));
            }
        }
        for (id, gamepad) in gilrs.gamepads() {
            let Some(index) = slots
                .iter()
                .position(|slot| slot.as_ref().map_or(false, |(used, _)| *used == id))
                .or_else(|| slots.iter().position(Option::is_none))
            else {
                continue;
            };
            let event = snapshot(index, &gamepad);
            if slots[index]
                .as_ref()
                .map_or(true, |(_, sent)| *sent != event)
            {
                send(event.clone());
                slots[index] = Some((id, event));
            }
        }
        if stopped.recv_timeout(POLL_INTERVAL) != Err(RecvTimeoutError::Timeout) {
            break;
        }
    }
    // Forwarding was turned off, so the peer must not keep holding anything.
    for (index, slot) in slots.iter().enumerate() {
        if slot.is_some() {
            send(disconnected(index));
        }
    }
}

fn disconnected(index: usize) -> GamepadEvent {
    GamepadEvent {
        index: index as _,
        connected: false,
        ..Default::default()
    }
}

fn snapshot(index: usize, gamepad: &Gamepad) -> GamepadEvent {
    let stick = |axis| (gamepad.value(axis).clamp(-1.0, 1.0) * f32::from(i16::MAX)) as i32;
    let trigger = |button| {
        let value = gamepad.button_data(button).map_or(0.0, |data| data.value());
        (value.clamp(0.0, 1.0) * f32::from(u8::MAX)) as u32
    };
    GamepadEvent {
        index: index as _,
        connected: true,
        buttons: BUTTONS
            .iter()
            .filter(|(button, _)| gamepad.is_pressed(*button))
            .fold(0, |bits, (_, bit)| bits | bit),
        left_trigger: trigger(Button::LeftTrigger2),
        right_trigger: trigger(Button::RightTrigger2),
        left_x: stick(Axis::LeftStickX),
        left_y: stick(Axis::LeftStickY),
        right_x: stick(Axis::RightStickX),
        right_y: stick(Axis::RightStickY),
        ..Default::default()
    }
}
