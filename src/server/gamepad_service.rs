use base::message_proto::GamepadEvent;
use hbb_common::{log, ResultType};
use std::{
    collections::HashMap,
    sync::mpsc::{self, Receiver, Sender},
    thread,
    time::Duration,
};

// XInput serves four controllers, so a peer cannot plug in more than that.
const MAX_PADS: u32 = 4;
// A peer sets the rate of both failures.
const ERROR_LOG_INTERVAL: Duration = Duration::from_secs(5);

/// The virtual controllers of one connection.
#[derive(Default)]
pub(super) struct Gamepads {
    // Dropping it ends the worker, which drops and so unplugs every virtual controller.
    tx: Option<Sender<GamepadEvent>>,
}

impl Gamepads {
    pub(super) fn send(&mut self, event: GamepadEvent) {
        // An unplug needs no worker when there is none, i.e. nothing is plugged in.
        if event.index >= MAX_PADS || (!event.connected && self.tx.is_none()) {
            return;
        }
        // Creating a virtual device blocks, so it stays off the connection's task.
        let tx = self.tx.get_or_insert_with(|| {
            let (tx, rx) = mpsc::channel();
            thread::spawn(move || run(rx, VirtualPad::new));
            tx
        });
        if tx.send(event).is_err() {
            self.tx = None;
        }
    }

    pub(super) fn unplug_all(&mut self) {
        self.tx = None;
    }
}

trait Pad {
    fn update(&mut self, event: &GamepadEvent) -> ResultType<()>;
}

fn run<P: Pad>(rx: Receiver<GamepadEvent>, plug: impl Fn() -> ResultType<P>) {
    // `None` marks a controller that failed to plug in, so it is not retried on every event.
    let mut pads: HashMap<u32, Option<P>> = HashMap::new();
    for event in rx {
        if !event.connected {
            pads.remove(&event.index);
            continue;
        }
        let pad = pads.entry(event.index).or_insert_with(|| {
            plug()
                .map_err(|err| {
                    hbb_common::throttled_log!(
                        ERROR_LOG_INTERVAL,
                        warn,
                        "Failed to plug in a virtual gamepad: {}",
                        err
                    )
                })
                .ok()
        });
        if let Some(pad) = pad {
            if let Err(err) = pad.update(&event) {
                hbb_common::throttled_log!(
                    ERROR_LOG_INTERVAL,
                    warn,
                    "Failed to update a virtual gamepad: {}",
                    err
                );
            }
        }
    }
}

fn axis(value: i32) -> i16 {
    value.clamp(i16::MIN.into(), i16::MAX.into()) as i16
}

fn trigger(value: u32) -> u8 {
    value.min(u8::MAX.into()) as u8
}

#[cfg(target_os = "windows")]
use windows_pad::VirtualPad;

#[cfg(target_os = "windows")]
pub(super) use windows_pad::is_supported;

#[cfg(target_os = "linux")]
use linux_pad::VirtualPad;

#[cfg(target_os = "linux")]
pub(super) use linux_pad::is_supported;

/// Virtual Xbox 360 controllers through the ViGEmBus driver, which the user installs.
#[cfg(target_os = "windows")]
mod windows_pad {
    use super::{axis, trigger, Pad};
    use base::message_proto::GamepadEvent;
    use hbb_common::ResultType;
    use vigem_client::{Client, TargetId, XButtons, XGamepad, Xbox360Wired};

    pub(in super::super) fn is_supported() -> bool {
        Client::connect().is_ok()
    }

    pub(super) struct VirtualPad(Xbox360Wired<Client>);

    impl VirtualPad {
        pub(super) fn new() -> ResultType<Self> {
            let mut target = Xbox360Wired::new(Client::connect()?, TargetId::XBOX360_WIRED);
            target.plugin()?;
            target.wait_ready()?;
            Ok(Self(target))
        }
    }

    impl Pad for VirtualPad {
        fn update(&mut self, event: &GamepadEvent) -> ResultType<()> {
            self.0.update(&XGamepad {
                buttons: XButtons {
                    raw: event.buttons as u16,
                },
                left_trigger: trigger(event.left_trigger),
                right_trigger: trigger(event.right_trigger),
                thumb_lx: axis(event.left_x),
                thumb_ly: axis(event.left_y),
                thumb_rx: axis(event.right_x),
                thumb_ry: axis(event.right_y),
            })?;
            Ok(())
        }
    }
}

/// Virtual controllers through uinput, shaped like the ones the kernel's xpad driver exposes.
#[cfg(target_os = "linux")]
mod linux_pad {
    use super::{axis, trigger, Pad};
    use base::message_proto::GamepadEvent;
    use evdev::{AbsoluteAxisType, BusType, EventType, Key};
    use hbb_common::{libc, ResultType};
    use std::{
        fs::{File, OpenOptions},
        io::{self, Write},
        os::unix::io::AsRawFd,
    };

    // From <linux/uinput.h>. The pinned `evdev` fork cannot declare absolute axes, so the
    // device is set up here.
    const UI_DEV_CREATE: u32 = 0x5501;
    const UI_SET_EVBIT: u32 = 0x4004_5564;
    const UI_SET_KEYBIT: u32 = 0x4004_5565;
    const UI_SET_ABSBIT: u32 = 0x4004_5567;

    // XInput button bit to evdev key. xpad reports X as BTN_NORTH and Y as BTN_WEST.
    const BUTTONS: [(u32, Key); 11] = [
        (0x0010, Key::BTN_START),
        (0x0020, Key::BTN_SELECT),
        (0x0040, Key::BTN_THUMBL),
        (0x0080, Key::BTN_THUMBR),
        (0x0100, Key::BTN_TL),
        (0x0200, Key::BTN_TR),
        (0x0400, Key::BTN_MODE),
        (0x1000, Key::BTN_SOUTH),
        (0x2000, Key::BTN_EAST),
        (0x4000, Key::BTN_NORTH),
        (0x8000, Key::BTN_WEST),
    ];

    // Axis, minimum, maximum.
    const AXES: [(AbsoluteAxisType, i32, i32); 8] = [
        (AbsoluteAxisType::ABS_X, -32768, 32767),
        (AbsoluteAxisType::ABS_Y, -32768, 32767),
        (AbsoluteAxisType::ABS_RX, -32768, 32767),
        (AbsoluteAxisType::ABS_RY, -32768, 32767),
        (AbsoluteAxisType::ABS_Z, 0, 255),
        (AbsoluteAxisType::ABS_RZ, 0, 255),
        (AbsoluteAxisType::ABS_HAT0X, -1, 1),
        (AbsoluteAxisType::ABS_HAT0Y, -1, 1),
    ];

    pub(in super::super) fn is_supported() -> bool {
        OpenOptions::new().write(true).open("/dev/uinput").is_ok()
    }

    fn ioctl(file: &File, request: u32, value: libc::c_int) -> io::Result<()> {
        // SAFETY: every request used here takes its argument by value, or ignores it.
        if unsafe { libc::ioctl(file.as_raw_fd(), request as _, value) } < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    /// # Safety
    ///
    /// `T` must have no padding bytes.
    unsafe fn as_bytes<T>(values: &[T]) -> &[u8] {
        std::slice::from_raw_parts(values.as_ptr().cast(), std::mem::size_of_val(values))
    }

    fn input_event(kind: EventType, code: u16, value: i32) -> libc::input_event {
        // SAFETY: a C struct of integers, for which all zeroes is valid.
        let mut event: libc::input_event = unsafe { std::mem::zeroed() };
        event.type_ = kind.0;
        event.code = code;
        event.value = value;
        event
    }

    /// Closing the file destroys the device.
    pub(super) struct VirtualPad(File);

    impl VirtualPad {
        pub(super) fn new() -> ResultType<Self> {
            let mut file = OpenOptions::new().write(true).open("/dev/uinput")?;
            // SAFETY: a C struct of integers, for which all zeroes is valid.
            let mut device: libc::uinput_user_dev = unsafe { std::mem::zeroed() };
            // The Xbox 360 identity is what games and SDL already have a mapping for.
            for (to, from) in device.name.iter_mut().zip(b"Microsoft X-Box 360 pad") {
                *to = *from as _;
            }
            device.id.bustype = BusType::BUS_USB.0;
            device.id.vendor = 0x045e;
            device.id.product = 0x028e;
            device.id.version = 0x0110;

            ioctl(&file, UI_SET_EVBIT, EventType::KEY.0.into())?;
            for (_, key) in BUTTONS {
                ioctl(&file, UI_SET_KEYBIT, key.code().into())?;
            }
            ioctl(&file, UI_SET_EVBIT, EventType::ABSOLUTE.0.into())?;
            for (code, min, max) in AXES {
                ioctl(&file, UI_SET_ABSBIT, code.0.into())?;
                device.absmin[usize::from(code.0)] = min;
                device.absmax[usize::from(code.0)] = max;
            }
            // SAFETY: `uinput_user_dev` is laid out without padding.
            file.write_all(unsafe { as_bytes(std::slice::from_ref(&device)) })?;
            ioctl(&file, UI_DEV_CREATE, 0)?;
            Ok(Self(file))
        }
    }

    impl Pad for VirtualPad {
        fn update(&mut self, event: &GamepadEvent) -> ResultType<()> {
            let pressed = |bit: u32| i32::from(event.buttons & bit != 0);
            // evdev counts down as positive, the protocol counts up.
            let inverted = |value: i32| i32::from(axis(value).saturating_neg());
            // In the order of `AXES`.
            let values: [i32; 8] = [
                axis(event.left_x).into(),
                inverted(event.left_y),
                axis(event.right_x).into(),
                inverted(event.right_y),
                trigger(event.left_trigger).into(),
                trigger(event.right_trigger).into(),
                pressed(0x0008) - pressed(0x0004),
                pressed(0x0002) - pressed(0x0001),
            ];
            let events: Vec<libc::input_event> = BUTTONS
                .iter()
                .map(|(bit, key)| input_event(EventType::KEY, key.code(), pressed(*bit)))
                .chain(
                    AXES.iter()
                        .zip(values)
                        .map(|((code, ..), value)| input_event(EventType::ABSOLUTE, code.0, value)),
                )
                .chain(std::iter::once(input_event(
                    EventType::SYNCHRONIZATION,
                    0,
                    0,
                )))
                .collect();
            // SAFETY: `input_event` is laid out without padding.
            self.0.write_all(unsafe { as_bytes(&events) })?;
            Ok(())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{cell::RefCell, rc::Rc};

    struct FakePad(Rc<RefCell<Vec<String>>>);

    impl Pad for FakePad {
        fn update(&mut self, event: &GamepadEvent) -> ResultType<()> {
            self.0
                .borrow_mut()
                .push(format!("update {}", event.buttons));
            Ok(())
        }
    }

    impl Drop for FakePad {
        fn drop(&mut self) {
            self.0.borrow_mut().push("unplug".to_owned());
        }
    }

    #[test]
    fn plugs_once_and_unplugs_on_disconnect_and_close() {
        let log = Rc::new(RefCell::new(Vec::new()));
        let (tx, rx) = mpsc::channel();
        for (connected, buttons) in [(true, 1), (true, 2), (false, 0), (true, 3)] {
            tx.send(GamepadEvent {
                connected,
                buttons,
                ..Default::default()
            })
            .unwrap();
        }
        drop(tx);
        run(rx, || {
            log.borrow_mut().push("plug".to_owned());
            Ok(FakePad(log.clone()))
        });
        assert_eq!(
            *log.borrow(),
            ["plug", "update 1", "update 2", "unplug", "plug", "update 3", "unplug"]
        );
    }
}
