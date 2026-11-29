use base::message_proto::GamepadEvent;
use std::{
    sync::mpsc::{self, Receiver, RecvTimeoutError, Sender},
    thread,
    time::Duration,
};

const MAX_PADS: usize = 4;
const POLL_INTERVAL: Duration = Duration::from_millis(8);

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
    let Some(mut source) = Source::new() else {
        return;
    };
    // The index in this array is the controller's index on the wire.
    let mut slots: [Option<(Id, GamepadEvent)>; MAX_PADS] = Default::default();
    loop {
        let pads = source.read();
        for (index, slot) in slots.iter_mut().enumerate() {
            let gone = slot
                .as_ref()
                .map_or(false, |(id, _)| !pads.iter().any(|(other, _)| other == id));
            if gone {
                *slot = None;
                send(disconnected(index));
            }
        }
        for (id, mut event) in pads {
            let Some(index) = slots
                .iter()
                .position(|slot| slot.as_ref().map_or(false, |(used, _)| *used == id))
                .or_else(|| slots.iter().position(Option::is_none))
            else {
                continue;
            };
            event.index = index as _;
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

/// -1.0..=1.0 as the protocol's stick range.
fn stick(value: f32) -> i32 {
    (value.clamp(-1.0, 1.0) * f32::from(i16::MAX)) as i32
}

/// 0.0..=1.0 as the protocol's trigger range.
fn trigger(value: f32) -> u32 {
    (value.clamp(0.0, 1.0) * f32::from(u8::MAX)) as u32
}

#[cfg(target_os = "windows")]
use xinput::{Id, Source};

#[cfg(target_os = "macos")]
use game_controller::{Id, Source};

#[cfg(target_os = "windows")]
mod xinput {
    use super::{stick, trigger};
    use base::message_proto::GamepadEvent;
    use gilrs::{Axis, Button, Gamepad, GamepadId, Gilrs};
    use hbb_common::log;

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

    pub(super) type Id = GamepadId;

    pub(super) struct Source(Gilrs);

    impl Source {
        pub(super) fn new() -> Option<Self> {
            Gilrs::new()
                .map_err(|err| log::warn!("Failed to read local gamepads: {}", err))
                .ok()
                .map(Self)
        }

        pub(super) fn read(&mut self) -> Vec<(Id, GamepadEvent)> {
            // Draining the queue is what refreshes the cached controller state.
            while self.0.next_event().is_some() {}
            self.0
                .gamepads()
                .map(|(id, gamepad)| (id, snapshot(&gamepad)))
                .collect()
        }
    }

    fn snapshot(gamepad: &Gamepad) -> GamepadEvent {
        let axis = |axis| stick(gamepad.value(axis));
        let analog = |button| trigger(gamepad.button_data(button).map_or(0.0, |data| data.value()));
        GamepadEvent {
            connected: true,
            buttons: BUTTONS
                .iter()
                .filter(|(button, _)| gamepad.is_pressed(*button))
                .fold(0, |bits, (_, bit)| bits | bit),
            left_trigger: analog(Button::LeftTrigger2),
            right_trigger: analog(Button::RightTrigger2),
            left_x: axis(Axis::LeftStickX),
            left_y: axis(Axis::LeftStickY),
            right_x: axis(Axis::RightStickX),
            right_y: axis(Axis::RightStickY),
            ..Default::default()
        }
    }
}

/// Apple's GameController framework, which decodes controllers that raw HID does not, such as
/// a DualSense over Bluetooth.
#[cfg(target_os = "macos")]
mod game_controller {
    use super::{stick, trigger};
    use base::message_proto::GamepadEvent;
    use objc::{
        class, msg_send,
        rc::autoreleasepool,
        runtime::{Object, Sel, BOOL, YES},
        sel, sel_impl,
    };

    #[link(name = "GameController", kind = "framework")]
    extern "C" {}

    pub(super) type Id = usize;

    pub(super) struct Source;

    impl Source {
        pub(super) fn new() -> Option<Self> {
            // SAFETY: the selector is checked first, as it only exists since macOS 11.3.
            unsafe {
                let class = class!(GCController);
                let selector = sel!(setShouldMonitorBackgroundEvents:);
                let responds: BOOL = msg_send![class, respondsToSelector: selector];
                if responds == YES {
                    // Otherwise input stops whenever another application is in front.
                    let () = msg_send![class, setShouldMonitorBackgroundEvents: YES];
                }
            }
            Some(Self)
        }

        // The framework refreshes these values from the main run loop, which the app runs.
        pub(super) fn read(&mut self) -> Vec<(Id, GamepadEvent)> {
            // SAFETY: the objects live at least as long as the surrounding pool.
            autoreleasepool(|| unsafe {
                let controllers: *mut Object = msg_send![class!(GCController), controllers];
                let count: usize = msg_send![controllers, count];
                (0..count)
                    .filter_map(|i| {
                        let controller: *mut Object = msg_send![controllers, objectAtIndex: i];
                        let pad: *mut Object = msg_send![controller, extendedGamepad];
                        (!pad.is_null()).then(|| (controller as Id, snapshot(pad)))
                    })
                    .collect()
            })
        }
    }

    /// An input element, or nil where the controller or this macOS version has none.
    ///
    /// # Safety
    ///
    /// `owner` must be nil or a live object, and `selector` a getter that returns an object.
    unsafe fn element(owner: *mut Object, selector: Sel) -> *mut Object {
        let responds: BOOL = msg_send![owner, respondsToSelector: selector];
        if responds == YES {
            msg_send![owner, performSelector: selector]
        } else {
            std::ptr::null_mut()
        }
    }

    /// # Safety
    ///
    /// `pad` must be a live `GCExtendedGamepad`.
    unsafe fn snapshot(pad: *mut Object) -> GamepadEvent {
        // A message to nil returns zero, so missing elements read as released.
        let value = |input: *mut Object| -> f32 { msg_send![input, value] };
        let axis = |thumbstick, selector| stick(value(element(element(pad, thumbstick), selector)));
        let dpad = element(pad, sel!(dpad));
        // XInput XINPUT_GAMEPAD button bits, as `GamepadEvent.buttons` carries them.
        let buttons = [
            (element(dpad, sel!(up)), 0x0001),
            (element(dpad, sel!(down)), 0x0002),
            (element(dpad, sel!(left)), 0x0004),
            (element(dpad, sel!(right)), 0x0008),
            (element(pad, sel!(buttonMenu)), 0x0010),
            (element(pad, sel!(buttonOptions)), 0x0020),
            (element(pad, sel!(leftThumbstickButton)), 0x0040),
            (element(pad, sel!(rightThumbstickButton)), 0x0080),
            (element(pad, sel!(leftShoulder)), 0x0100),
            (element(pad, sel!(rightShoulder)), 0x0200),
            (element(pad, sel!(buttonHome)), 0x0400),
            (element(pad, sel!(buttonA)), 0x1000),
            (element(pad, sel!(buttonB)), 0x2000),
            (element(pad, sel!(buttonX)), 0x4000),
            (element(pad, sel!(buttonY)), 0x8000),
        ]
        .iter()
        .filter(|(button, _)| {
            let pressed: BOOL = msg_send![*button, isPressed];
            pressed == YES
        })
        .fold(0, |bits, (_, bit)| bits | bit);
        GamepadEvent {
            connected: true,
            buttons,
            left_trigger: trigger(value(element(pad, sel!(leftTrigger)))),
            right_trigger: trigger(value(element(pad, sel!(rightTrigger)))),
            left_x: axis(sel!(leftThumbstick), sel!(xAxis)),
            left_y: axis(sel!(leftThumbstick), sel!(yAxis)),
            right_x: axis(sel!(rightThumbstick), sel!(xAxis)),
            right_y: axis(sel!(rightThumbstick), sel!(yAxis)),
            ..Default::default()
        }
    }
}
