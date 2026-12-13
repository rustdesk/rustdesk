// OpenHarmony platform support for the controller (主控端) and controlled (被控端) builds.
//
// Mirrors the Android client's platform surface for controller sessions while
// providing controlled-side input injection (mouse, keyboard, touch) and
// cursor position reporting (`INPUT_MONITORING`) through `libohinput.so`.

/// Android-compatible sample rate constant referenced by shared code paths.
pub const PA_SAMPLE_RATE: u32 = 48000;

/// Placeholder username; the real identity comes from the ArkTS layer via
/// `DEVICE_NAME` (same as Android).
pub fn get_active_username() -> String {
    "ohos".into()
}

#[derive(Default)]
pub struct WakeLock;

impl WakeLock {
    pub fn new(_tag: &str) -> Self {
        // Audio/screen wakelocks are managed by the ArkTS/Flutter layer
        // (`window.setWindowKeepScreenOn`) on OpenHarmony.
        Self
    }
}

#[inline]
pub fn is_prelogin() -> bool {
    false
}

// ---------------------------------------------------------------------------
// Input injection & cursor reporting (被控端 keyboard / mouse / touch)
//
// HarmonyOS lets an app inject input through `libohinput.so` after one of:
//   * the user grants the per-process "injection" dialog (API 20+), or
//   * the app holds `ohos.permission.CONTROL_DEVICE` (manual_settings, PC/2in1,
//     API 26+), in which case no dialog is shown at all.
// The permission is a restricted ACL permission, so the signing profile must
// carry it; `query_control_device` and the Flutter ACL bridge report whether
// the system grants it.
// ---------------------------------------------------------------------------

use std::{
    collections::VecDeque,
    ffi::{c_char, c_int, c_void},
    sync::{
        atomic::{AtomicBool, AtomicI32, Ordering},
        Arc, Condvar, Mutex, OnceLock,
    },
    time::Duration,
};

use base::message_proto::{
    key_event, pointer_device_event, touch_event, ControlKey, CursorPosition, KeyEvent,
    KeyboardMode, Message, MouseEvent, PointerDeviceEvent,
};
use hbb_common::{get_time, log, ResultType};

use crate::server::service::{EmptyExtraFieldService, GenericService, Reset};

pub const NAME_CURSOR: &'static str = "";
pub const NAME_POS: &'static str = "mouse_pos";
pub const NAME_WINDOW_FOCUS: &'static str = "";

const INVALID_CURSOR_POS: i32 = i32::MIN;
const CLOCK_MONOTONIC: c_int = 1;

const LIB_INPUT: &str = "libohinput.so";

const INPUT_RESULT_SUCCESS: i32 = 0;
const INPUT_PERMISSION_DENIED: i32 = 201;
const INPUT_RESULT_AUTHORIZED: i32 = 3900007;

const INJECTION_UNAUTHORIZED: i32 = 0;
const INJECTION_AUTHORIZED: i32 = 2;

const KEY_ACTION_DOWN: i32 = 1;
const KEY_ACTION_UP: i32 = 2;

const MOUSE_ACTION_MOVE: i32 = 1;
const MOUSE_ACTION_BUTTON_DOWN: i32 = 2;
const MOUSE_ACTION_BUTTON_UP: i32 = 3;
const MOUSE_ACTION_AXIS_BEGIN: i32 = 4;
const MOUSE_ACTION_AXIS_UPDATE: i32 = 5;
const MOUSE_ACTION_AXIS_END: i32 = 6;

const TOUCH_ACTION_DOWN: i32 = 1;
const TOUCH_ACTION_MOVE: i32 = 2;
const TOUCH_ACTION_UP: i32 = 3;

/// One wheel click is 15 degrees here, not a line count: the system injector
/// takes the same unit as `ohos-input mouse-scroll`.
const WHEEL_DEGREES_PER_CLICK: f32 = 15.0;
/// Real wheel input is scaled by the "scroll rows per notch" preference before
/// ArkUI turns degrees into offsets (`MousePreferenceAccessor::DEFAULT_ROWS`),
/// and synthetic events skip that step, so they would scroll a third as far.
const WHEEL_ROWS_PER_CLICK: f32 = 3.0;
const MAX_WHEEL_CLICKS: i32 = 100;

const MOUSE_BUTTON_OHOS_NONE: i32 = -1;
const MOUSE_BUTTON_OHOS_LEFT: i32 = 0;
const MOUSE_BUTTON_OHOS_MIDDLE: i32 = 1;
const MOUSE_BUTTON_OHOS_RIGHT: i32 = 2;
const MOUSE_BUTTON_OHOS_FORWARD: i32 = 3;
const MOUSE_BUTTON_OHOS_BACK: i32 = 4;

const MOUSE_AXIS_VERTICAL: i32 = 0;
const MOUSE_AXIS_HORIZONTAL: i32 = 1;

// OpenHarmony key codes (multimodalinput/oh_key_code.h).
const KEYCODE_VOLUME_UP: i32 = 16;
const KEYCODE_VOLUME_DOWN: i32 = 17;
const KEYCODE_POWER: i32 = 18;
const KEYCODE_VOLUME_MUTE: i32 = 22;
const KEYCODE_0: i32 = 2000;
const KEYCODE_DPAD_UP: i32 = 2012;
const KEYCODE_DPAD_DOWN: i32 = 2013;
const KEYCODE_DPAD_LEFT: i32 = 2014;
const KEYCODE_DPAD_RIGHT: i32 = 2015;
const KEYCODE_A: i32 = 2017;
const KEYCODE_COMMA: i32 = 2043;
const KEYCODE_PERIOD: i32 = 2044;
const KEYCODE_ALT_LEFT: i32 = 2045;
const KEYCODE_ALT_RIGHT: i32 = 2046;
const KEYCODE_SHIFT_LEFT: i32 = 2047;
const KEYCODE_SHIFT_RIGHT: i32 = 2048;
const KEYCODE_TAB: i32 = 2049;
const KEYCODE_SPACE: i32 = 2050;
const KEYCODE_ENTER: i32 = 2054;
const KEYCODE_DEL: i32 = 2055;
const KEYCODE_GRAVE: i32 = 2056;
const KEYCODE_MINUS: i32 = 2057;
const KEYCODE_EQUALS: i32 = 2058;
const KEYCODE_LEFT_BRACKET: i32 = 2059;
const KEYCODE_RIGHT_BRACKET: i32 = 2060;
const KEYCODE_BACKSLASH: i32 = 2061;
const KEYCODE_SEMICOLON: i32 = 2062;
const KEYCODE_APOSTROPHE: i32 = 2063;
const KEYCODE_SLASH: i32 = 2064;
const KEYCODE_MENU: i32 = 2067;
const KEYCODE_PAGE_UP: i32 = 2068;
const KEYCODE_PAGE_DOWN: i32 = 2069;
const KEYCODE_ESCAPE: i32 = 2070;
const KEYCODE_FORWARD_DEL: i32 = 2071;
const KEYCODE_CTRL_LEFT: i32 = 2072;
const KEYCODE_CTRL_RIGHT: i32 = 2073;
const KEYCODE_CAPS_LOCK: i32 = 2074;
const KEYCODE_SCROLL_LOCK: i32 = 2075;
const KEYCODE_META_LEFT: i32 = 2076;
const KEYCODE_META_RIGHT: i32 = 2077;
const KEYCODE_SYSRQ: i32 = 2079;
const KEYCODE_BREAK: i32 = 2080;
const KEYCODE_MOVE_HOME: i32 = 2081;
const KEYCODE_MOVE_END: i32 = 2082;
const KEYCODE_INSERT: i32 = 2083;
const KEYCODE_F1: i32 = 2090;
const KEYCODE_NUM_LOCK: i32 = 2102;
const KEYCODE_NUMPAD_0: i32 = 2103;
const KEYCODE_NUMPAD_DIVIDE: i32 = 2113;
const KEYCODE_NUMPAD_MULTIPLY: i32 = 2114;
const KEYCODE_NUMPAD_SUBTRACT: i32 = 2115;
const KEYCODE_NUMPAD_ADD: i32 = 2116;
const KEYCODE_NUMPAD_DOT: i32 = 2117;
const KEYCODE_NUMPAD_COMMA: i32 = 2118;
const KEYCODE_NUMPAD_ENTER: i32 = 2119;
const KEYCODE_NUMPAD_EQUALS: i32 = 2120;

#[repr(C)]
struct Timespec {
    tv_sec: i64,
    tv_nsec: i64,
}

extern "C" {
    fn clock_gettime(clk_id: c_int, tp: *mut Timespec) -> c_int;
}

fn monotonic_us() -> i64 {
    let mut ts = Timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    let rc = unsafe { clock_gettime(CLOCK_MONOTONIC, &mut ts) };
    if rc == 0 {
        ts.tv_sec
            .saturating_mul(1_000_000)
            .saturating_add(ts.tv_nsec / 1_000)
    } else {
        -1
    }
}

// ohos.permission.CONTROL_DEVICE (manual_settings, API 26, PC/2in1) lets the
// injector skip the per-process consent dialog. The library is resolved
// lazily so older images still fall back to OH_Input_RequestInjection.
const LIB_ACCESS_CONTROL: &str = "libability_access_control.so";
const CONTROL_DEVICE_PERMISSION: &[u8] = b"ohos.permission.CONTROL_DEVICE\0";

type FnCheckSelfPermission = extern "C" fn(*const c_char) -> bool;

fn load_check_self_permission() -> Option<FnCheckSelfPermission> {
    let lib = hbb_common::dlopen::symbor::Library::open(LIB_ACCESS_CONTROL).ok()?;
    let sym = unsafe {
        lib.symbol::<FnCheckSelfPermission>("OH_AT_CheckSelfPermission")
            .ok()
            .map(|s| *s)?
    };
    std::mem::forget(lib);
    Some(sym)
}

static CHECK_SELF_PERMISSION: OnceLock<Option<FnCheckSelfPermission>> = OnceLock::new();

fn query_control_device() -> bool {
    let f = CHECK_SELF_PERMISSION.get_or_init(load_check_self_permission);
    let granted = (*f)
        .map(|f| f(CONTROL_DEVICE_PERMISSION.as_ptr() as *const c_char))
        .unwrap_or(false);
    CONTROL_DEVICE.store(if granted { 1 } else { 0 }, Ordering::Relaxed);
    granted
}

fn control_device_cached() -> bool {
    match CONTROL_DEVICE.load(Ordering::Relaxed) {
        1 => true,
        0 => false,
        _ => query_control_device(),
    }
}

type FnRequestInjection = extern "C" fn(Option<extern "C" fn(i32)>) -> i32;
type FnQueryStatus = extern "C" fn(*mut i32) -> i32;
type FnCreateKey = extern "C" fn() -> *mut c_void;
type FnDestroyKey = extern "C" fn(*mut *mut c_void);
type FnSetKeyAction = extern "C" fn(*mut c_void, i32);
type FnSetKeyCode = extern "C" fn(*mut c_void, i32);
type FnInjectKey = extern "C" fn(*const c_void) -> i32;
type FnSetKeyActionTime = extern "C" fn(*mut c_void, i64);

type FnCreateMouse = extern "C" fn() -> *mut c_void;
type FnDestroyMouse = extern "C" fn(*mut *mut c_void);
type FnSetMouseAction = extern "C" fn(*mut c_void, i32);
type FnSetMouseButton = extern "C" fn(*mut c_void, i32);
type FnSetMouseAxisType = extern "C" fn(*mut c_void, i32);
type FnSetMouseAxisValue = extern "C" fn(*mut c_void, f32);
type FnSetMouseDisplayId = extern "C" fn(*mut c_void, i32);
type FnSetMouseDisplayX = extern "C" fn(*mut c_void, i32);
type FnSetMouseDisplayY = extern "C" fn(*mut c_void, i32);
type FnSetMouseGlobalX = extern "C" fn(*mut c_void, i32);
type FnSetMouseGlobalY = extern "C" fn(*mut c_void, i32);
type FnInjectMouse = extern "C" fn(*const c_void) -> i32;
type FnSetMouseActionTime = extern "C" fn(*mut c_void, i64);

type FnCreateTouch = extern "C" fn() -> *mut c_void;
type FnDestroyTouch = extern "C" fn(*mut *mut c_void);
type FnSetTouchAction = extern "C" fn(*mut c_void, i32);
type FnSetTouchFingerId = extern "C" fn(*mut c_void, i32);
type FnSetTouchCoord = extern "C" fn(*mut c_void, i32);
type FnSetTouchActionTime = extern "C" fn(*mut c_void, i64);
type FnInjectTouch = extern "C" fn(*const c_void) -> i32;

type FnGetMouseCoord = unsafe extern "C" fn(*const c_void) -> i32;
type MouseMonitorCb = unsafe extern "C" fn(*const c_void);
type FnMouseMonitor = unsafe extern "C" fn(MouseMonitorCb) -> i32;
type FnGetPointerLocation = unsafe extern "C" fn(*mut i32, *mut f64, *mut f64) -> i32;

#[derive(Clone, Copy)]
struct InputApi {
    request_injection: Option<FnRequestInjection>,
    query_status: Option<FnQueryStatus>,
    create_key: FnCreateKey,
    destroy_key: FnDestroyKey,
    set_key_action: FnSetKeyAction,
    set_key_code: FnSetKeyCode,
    inject_key: FnInjectKey,
    set_key_action_time: Option<FnSetKeyActionTime>,

    create_mouse: FnCreateMouse,
    destroy_mouse: FnDestroyMouse,
    set_mouse_action: FnSetMouseAction,
    set_mouse_button: FnSetMouseButton,
    set_mouse_axis_type: FnSetMouseAxisType,
    set_mouse_axis_value: FnSetMouseAxisValue,
    set_mouse_display_id: FnSetMouseDisplayId,
    set_mouse_display_x: FnSetMouseDisplayX,
    set_mouse_display_y: FnSetMouseDisplayY,
    set_mouse_global_x: Option<FnSetMouseGlobalX>,
    set_mouse_global_y: Option<FnSetMouseGlobalY>,
    inject_mouse_global: Option<FnInjectMouse>,
    inject_mouse: Option<FnInjectMouse>,
    set_mouse_action_time: Option<FnSetMouseActionTime>,

    create_touch: Option<FnCreateTouch>,
    destroy_touch: Option<FnDestroyTouch>,
    set_touch_action: Option<FnSetTouchAction>,
    set_touch_finger_id: Option<FnSetTouchFingerId>,
    set_touch_display_x: Option<FnSetTouchCoord>,
    set_touch_display_y: Option<FnSetTouchCoord>,
    set_touch_action_time: Option<FnSetTouchActionTime>,
    inject_touch: Option<FnInjectTouch>,

    get_mouse_x: Option<FnGetMouseCoord>,
    get_mouse_y: Option<FnGetMouseCoord>,
    add_mouse_monitor: Option<FnMouseMonitor>,
    remove_mouse_monitor: Option<FnMouseMonitor>,
    get_pointer_location: Option<FnGetPointerLocation>,
}

static INPUT_API: OnceLock<Option<InputApi>> = OnceLock::new();
static INJECTION_STATUS: AtomicI32 = AtomicI32::new(INJECTION_UNAUTHORIZED);
// -1 unknown, 0 not granted, 1 granted.
static CONTROL_DEVICE: AtomicI32 = AtomicI32::new(-1);
static CONTROL_DEVICE_GRANTED: AtomicBool = AtomicBool::new(false);
static SHIFT_DOWN: AtomicBool = AtomicBool::new(false);
static DISPLAY_W: AtomicI32 = AtomicI32::new(0);
static DISPLAY_H: AtomicI32 = AtomicI32::new(0);
static WHEEL_EVENTS: AtomicI32 = AtomicI32::new(0);
static LAST_X: AtomicI32 = AtomicI32::new(0);
static LAST_Y: AtomicI32 = AtomicI32::new(0);
static LAST_CURSOR_X: AtomicI32 = AtomicI32::new(INVALID_CURSOR_POS);
static LAST_CURSOR_Y: AtomicI32 = AtomicI32::new(INVALID_CURSOR_POS);
static LAST_PEER_INPUT: Mutex<(i32, i64)> = Mutex::new((0, 0));
static MONITOR_ACTIVE: AtomicBool = AtomicBool::new(false);
static POINTER_LOC_DENIED: AtomicBool = AtomicBool::new(false);
static MOUSE_LOGGED: AtomicBool = AtomicBool::new(false);
static MOUSE_BUTTON_LOGGED: AtomicBool = AtomicBool::new(false);
static MOUSE_BUTTON_UP_LOGGED: AtomicBool = AtomicBool::new(false);
static DRAG_MOVE_LOGGED: AtomicBool = AtomicBool::new(false);
// Logical button currently held down, so drag moves and a mask-less UP know it
// immediately on the incoming connection thread.
static LAST_BUTTON: AtomicI32 = AtomicI32::new(MOUSE_BUTTON_OHOS_NONE);
// Physical button currently injected down on the worker thread for safe release.
static WORKER_HELD_BUTTON: AtomicI32 = AtomicI32::new(MOUSE_BUTTON_OHOS_NONE);
static KEY_EVENTS: AtomicI32 = AtomicI32::new(0);
// Keys this process pressed and has not released yet. A connection that ends
// between a down and its up leaves the key held down in the system, and the
// lock screen then drops every later key while the stale one keeps repeating.
static PRESSED_KEYS: Mutex<Vec<i32>> = Mutex::new(Vec::new());
static KEY_EVENT_LOGGED: AtomicBool = AtomicBool::new(false);

enum InputOp {
    MouseMove {
        x: i32,
        y: i32,
        button: i32,
    },
    MouseButton {
        button: i32,
        down: bool,
        x: i32,
        y: i32,
        modifiers: Vec<i32>,
    },
    MouseScroll {
        x: i32,
        y: i32,
        dx: i32,
        dy: i32,
        rows: f32,
        raw_x: i32,
        raw_y: i32,
        evt_type: i32,
    },
    Key {
        code: i32,
        down: bool,
        needs_shift: bool,
        modifiers: Vec<i32>,
    },
    KeyPress {
        code: i32,
        needs_shift: bool,
        modifiers: Vec<i32>,
    },
    Touch {
        action: i32,
        finger_id: i32,
        x: i32,
        y: i32,
    },
    ReleasePressedInput,
}

#[derive(Default)]
struct InputQueue {
    // Latest `(x, y, button)` coalesced move so drag button state survives coalescing.
    pending_move: Option<(i32, i32, i32)>,
    ops: VecDeque<InputOp>,
}

struct InputWorker {
    queue: Mutex<InputQueue>,
    cond: Condvar,
}

static INPUT_WORKER: OnceLock<Arc<InputWorker>> = OnceLock::new();

fn worker() -> &'static Arc<InputWorker> {
    INPUT_WORKER.get_or_init(|| {
        let w = Arc::new(InputWorker {
            queue: Mutex::new(InputQueue::default()),
            cond: Condvar::new(),
        });
        let w_thread = Arc::clone(&w);
        if let Err(e) = std::thread::Builder::new()
            .name("ohos-input".into())
            .spawn(move || input_worker_loop(w_thread))
        {
            log::error!("ohos input: failed to spawn input worker thread: {}", e);
        }
        w
    })
}

fn enqueue_move(x: i32, y: i32, button: i32) {
    let w = worker();
    let mut q = w.queue.lock().unwrap();
    q.pending_move = Some((x, y, button));
    w.cond.notify_one();
}

fn enqueue_mouse_op(op: InputOp) {
    let w = worker();
    let mut q = w.queue.lock().unwrap();
    if let Some((x, y, button)) = q.pending_move.take() {
        q.ops.push_back(InputOp::MouseMove { x, y, button });
    }
    q.ops.push_back(op);
    w.cond.notify_one();
}

fn enqueue_op(op: InputOp) {
    let w = worker();
    let mut q = w.queue.lock().unwrap();
    q.ops.push_back(op);
    w.cond.notify_one();
}

fn input_worker_loop(w: Arc<InputWorker>) {
    loop {
        let (op, pending_move) = {
            let mut q = w.queue.lock().unwrap();
            while q.ops.is_empty() && q.pending_move.is_none() {
                q = w.cond.wait(q).unwrap();
            }
            if let Some(op) = q.ops.pop_front() {
                (Some(op), None)
            } else {
                (None, q.pending_move.take())
            }
        };

        if let Some(op) = op {
            execute_input_op(op);
        } else if let Some((x, y, button)) = pending_move {
            inject_mouse_move(x, y, button);
        }
    }
}

fn execute_input_op(op: InputOp) {
    match op {
        InputOp::MouseMove { x, y, button } => {
            inject_mouse_move(x, y, button);
        }
        InputOp::MouseButton {
            button,
            down,
            x,
            y,
            modifiers,
        } => {
            if down {
                with_temp_mods(&modifiers, || {
                    inject_mouse_button(button, true, x, y);
                });
            } else {
                inject_mouse_button(button, false, x, y);
            }
        }
        InputOp::MouseScroll {
            x,
            y,
            dx,
            dy,
            rows,
            raw_x,
            raw_y,
            evt_type,
        } => {
            let logging = WHEEL_EVENTS.fetch_add(1, Ordering::Relaxed) < 5;
            let mut rc = (-1, -1);
            if dy != 0 {
                rc = inject_mouse_wheel(MOUSE_AXIS_VERTICAL, dy, rows, x, y);
            }
            if dx != 0 {
                rc = inject_mouse_wheel(MOUSE_AXIS_HORIZONTAL, dx, rows, x, y);
            }
            if logging {
                log::info!(
                    "ohos input: wheel x={} y={} type={} axis rc=({}, {})",
                    raw_x,
                    raw_y,
                    evt_type,
                    rc.0,
                    rc.1
                );
            }
        }
        InputOp::Key {
            code,
            down,
            needs_shift,
            modifiers,
        } => {
            if down {
                with_temp_mods(&modifiers, || {
                    let shift_held = PRESSED_KEYS
                        .lock()
                        .map(|keys| {
                            keys.contains(&KEYCODE_SHIFT_LEFT)
                                || keys.contains(&KEYCODE_SHIFT_RIGHT)
                        })
                        .unwrap_or(false);
                    let wrap_shift = needs_shift && !shift_held;
                    if wrap_shift {
                        inject_key(KEYCODE_SHIFT_LEFT, true);
                    }
                    inject_key(code, true);
                    if wrap_shift {
                        inject_key(KEYCODE_SHIFT_LEFT, false);
                    }
                });
            } else {
                inject_key(code, false);
            }
        }
        InputOp::KeyPress {
            code,
            needs_shift,
            modifiers,
        } => {
            with_temp_mods(&modifiers, || {
                let shift_held = PRESSED_KEYS
                    .lock()
                    .map(|keys| {
                        keys.contains(&KEYCODE_SHIFT_LEFT)
                            || keys.contains(&KEYCODE_SHIFT_RIGHT)
                    })
                    .unwrap_or(false);
                let wrap_shift = needs_shift && !shift_held;
                if wrap_shift {
                    inject_key(KEYCODE_SHIFT_LEFT, true);
                }
                inject_key(code, true);
                std::thread::sleep(Duration::from_millis(2));
                inject_key(code, false);
                if wrap_shift {
                    inject_key(KEYCODE_SHIFT_LEFT, false);
                }
            });
        }
        InputOp::Touch {
            action,
            finger_id,
            x,
            y,
        } => {
            inject_touch(action, finger_id, x, y);
        }
        InputOp::ReleasePressedInput => {
            execute_release_pressed_input();
        }
    }
}

fn load_api() -> Option<InputApi> {
    let lib = match hbb_common::dlopen::symbor::Library::open(LIB_INPUT) {
        Ok(lib) => lib,
        Err(e) => {
            log::warn!("ohos input: failed to load {}: {}", LIB_INPUT, e);
            return None;
        }
    };
    macro_rules! load_sym {
        ($name:literal, $ty:ty) => {
            match unsafe { lib.symbol::<$ty>($name) } {
                Ok(sym) => *sym,
                Err(e) => {
                    log::warn!("ohos input: missing symbol {}: {}", $name, e);
                    return None;
                }
            }
        };
    }
    macro_rules! load_opt {
        ($name:literal, $ty:ty) => {
            unsafe { lib.symbol::<$ty>($name).ok().map(|sym| *sym) }
        };
    }
    let inject_mouse_global = load_opt!("OH_Input_InjectMouseEventGlobal", FnInjectMouse);
    let inject_mouse = load_opt!("OH_Input_InjectMouseEvent", FnInjectMouse);
    if inject_mouse_global.is_none() && inject_mouse.is_none() {
        log::warn!("ohos input: missing mouse inject symbol");
        return None;
    }
    let api = InputApi {
        request_injection: load_opt!("OH_Input_RequestInjection", FnRequestInjection),
        query_status: load_opt!("OH_Input_QueryAuthorizedStatus", FnQueryStatus),
        create_key: load_sym!("OH_Input_CreateKeyEvent", FnCreateKey),
        destroy_key: load_sym!("OH_Input_DestroyKeyEvent", FnDestroyKey),
        set_key_action: load_sym!("OH_Input_SetKeyEventAction", FnSetKeyAction),
        set_key_code: load_sym!("OH_Input_SetKeyEventKeyCode", FnSetKeyCode),
        inject_key: load_sym!("OH_Input_InjectKeyEvent", FnInjectKey),
        // Optional: without a valid action time the system gesture recognizer
        // discards clicks and drags even though InjectMouseEvent returns 0.
        set_key_action_time: load_opt!("OH_Input_SetKeyEventActionTime", FnSetKeyActionTime),

        create_mouse: load_sym!("OH_Input_CreateMouseEvent", FnCreateMouse),
        destroy_mouse: load_sym!("OH_Input_DestroyMouseEvent", FnDestroyMouse),
        set_mouse_action: load_sym!("OH_Input_SetMouseEventAction", FnSetMouseAction),
        set_mouse_button: load_sym!("OH_Input_SetMouseEventButton", FnSetMouseButton),
        set_mouse_axis_type: load_sym!("OH_Input_SetMouseEventAxisType", FnSetMouseAxisType),
        set_mouse_axis_value: load_sym!("OH_Input_SetMouseEventAxisValue", FnSetMouseAxisValue),
        set_mouse_display_id: load_sym!("OH_Input_SetMouseEventDisplayId", FnSetMouseDisplayId),
        set_mouse_display_x: load_sym!("OH_Input_SetMouseEventDisplayX", FnSetMouseDisplayX),
        set_mouse_display_y: load_sym!("OH_Input_SetMouseEventDisplayY", FnSetMouseDisplayY),
        set_mouse_global_x: load_opt!("OH_Input_SetMouseEventGlobalX", FnSetMouseGlobalX),
        set_mouse_global_y: load_opt!("OH_Input_SetMouseEventGlobalY", FnSetMouseGlobalY),
        inject_mouse_global,
        inject_mouse,
        set_mouse_action_time: load_opt!("OH_Input_SetMouseEventActionTime", FnSetMouseActionTime),

        create_touch: load_opt!("OH_Input_CreateTouchEvent", FnCreateTouch),
        destroy_touch: load_opt!("OH_Input_DestroyTouchEvent", FnDestroyTouch),
        set_touch_action: load_opt!("OH_Input_SetTouchEventAction", FnSetTouchAction),
        set_touch_finger_id: load_opt!("OH_Input_SetTouchEventFingerId", FnSetTouchFingerId),
        set_touch_display_x: load_opt!("OH_Input_SetTouchEventDisplayX", FnSetTouchCoord),
        set_touch_display_y: load_opt!("OH_Input_SetTouchEventDisplayY", FnSetTouchCoord),
        set_touch_action_time: load_opt!("OH_Input_SetTouchEventActionTime", FnSetTouchActionTime),
        inject_touch: load_opt!("OH_Input_InjectTouchEvent", FnInjectTouch),

        get_mouse_x: load_opt!("OH_Input_GetMouseEventDisplayX", FnGetMouseCoord),
        get_mouse_y: load_opt!("OH_Input_GetMouseEventDisplayY", FnGetMouseCoord),
        add_mouse_monitor: load_opt!("OH_Input_AddMouseEventMonitor", FnMouseMonitor),
        remove_mouse_monitor: load_opt!("OH_Input_RemoveMouseEventMonitor", FnMouseMonitor),
        get_pointer_location: load_opt!("OH_Input_GetPointerLocation", FnGetPointerLocation),
    };
    // The symbols stay valid only while the library is loaded; keep it mapped
    // for the lifetime of the process.
    std::mem::forget(lib);
    log::info!("ohos input: loaded {}", LIB_INPUT);
    Some(api)
}

fn api() -> Option<&'static InputApi> {
    INPUT_API.get_or_init(load_api).as_ref()
}

extern "C" fn on_injection_authorized(status: i32) {
    log::info!("ohos input: authorization result {}", status);
    INJECTION_STATUS.store(status, Ordering::SeqCst);
    crate::ohos_ffi::push_input_authorized_event(status);
}

/// Ask the system to show the injection authorization dialog. Returns the
/// `Input_Result` from `OH_Input_RequestInjection`; on success the final
/// answer arrives through the `server_input_authorized` event.
pub fn request_input_injection() -> i32 {
    // The user grants CONTROL_DEVICE in Settings while this process is still
    // alive, so re-check here (once per share start) instead of trusting the
    // cached value.
    if CONTROL_DEVICE_GRANTED.load(Ordering::SeqCst) || query_control_device() {
        log::info!("ohos input: CONTROL_DEVICE granted, skipping injection dialog");
        INJECTION_STATUS.store(INJECTION_AUTHORIZED, Ordering::SeqCst);
        crate::ohos_ffi::push_input_authorized_event(INJECTION_AUTHORIZED);
        return INPUT_RESULT_AUTHORIZED;
    }
    let Some(api) = api() else {
        return -1;
    };
    let Some(request_injection) = api.request_injection else {
        return -1;
    };
    let rc = (request_injection)(Some(on_injection_authorized));
    log::info!("ohos input: request injection -> {}", rc);
    if rc == INPUT_RESULT_AUTHORIZED {
        INJECTION_STATUS.store(INJECTION_AUTHORIZED, Ordering::SeqCst);
        crate::ohos_ffi::push_input_authorized_event(INJECTION_AUTHORIZED);
    }
    rc
}

/// Whether injected events will actually reach the system. The grant can land
/// after a session opens (a client reconnects at launch while the consent
/// dialog is up), so this is checked per event instead of when the connection
/// is accepted; `on_injection_authorized` flips the cached value.
fn is_authorized() -> bool {
    CONTROL_DEVICE_GRANTED.load(Ordering::SeqCst)
        || INJECTION_STATUS.load(Ordering::SeqCst) == INJECTION_AUTHORIZED
        || control_device_cached()
}

/// Current injection permission: 0 unauthorized, 1 authorizing, 2 authorized.
pub fn input_injection_status() -> i32 {
    if CONTROL_DEVICE_GRANTED.load(Ordering::SeqCst) || control_device_cached() {
        return INJECTION_AUTHORIZED;
    }
    if let Some(api) = api() {
        if let Some(query_status) = api.query_status {
            let mut status = INJECTION_UNAUTHORIZED;
            if (query_status)(&mut status) == INPUT_RESULT_SUCCESS {
                INJECTION_STATUS.store(status, Ordering::SeqCst);
                return status;
            }
        }
    }
    INJECTION_STATUS.load(Ordering::SeqCst)
}

/// Updates the `ohos.permission.CONTROL_DEVICE` grant state from the Flutter
/// host ACL bridge.
pub fn set_control_device_granted(granted: bool) {
    CONTROL_DEVICE_GRANTED.store(granted, Ordering::SeqCst);
}

/// Whether controlled-side input injection is currently authorized via the
/// Flutter ACL bridge, `OH_AT_CheckSelfPermission`, or `OH_Input_QueryAuthorizedStatus`.
pub fn is_ohos_input_authorized() -> bool {
    CONTROL_DEVICE_GRANTED.load(Ordering::SeqCst)
        || query_control_device()
        || input_injection_status() == INJECTION_AUTHORIZED
}

/// Host input permission status for Flutter (`2` = authorized, `0` = unauthorized).
pub fn host_input_status() -> i32 {
    if is_ohos_input_authorized() {
        INJECTION_AUTHORIZED
    } else {
        INJECTION_UNAUTHORIZED
    }
}

// ---------------------------------------------------------------------------
// Cursor position reporting (`ohos.permission.INPUT_MONITORING`)
// ---------------------------------------------------------------------------

unsafe extern "C" fn on_mouse_monitor(ev: *const c_void) {
    if ev.is_null() {
        return;
    }
    if let Some(api) = api() {
        if let (Some(get_x), Some(get_y)) = (api.get_mouse_x, api.get_mouse_y) {
            let x = get_x(ev);
            let y = get_y(ev);
            LAST_CURSOR_X.store(x, Ordering::Relaxed);
            LAST_CURSOR_Y.store(y, Ordering::Relaxed);
        }
    }
}

pub fn start_cursor_monitor() {
    POINTER_LOC_DENIED.store(false, Ordering::Relaxed);
    if MONITOR_ACTIVE.load(Ordering::SeqCst) {
        return;
    }
    let Some(api) = api() else {
        return;
    };
    if let Some(add_monitor) = api.add_mouse_monitor {
        let rc = unsafe { add_monitor(on_mouse_monitor) };
        if rc == INPUT_RESULT_SUCCESS {
            MONITOR_ACTIVE.store(true, Ordering::SeqCst);
            log::info!("ohos input: cursor monitor started");
        } else {
            log::info!(
                "ohos input: OH_Input_AddMouseEventMonitor returned {}; fallback to GetPointerLocation when available",
                rc
            );
        }
    }
    if let Some(get_loc) = api.get_pointer_location {
        let mut display_id: i32 = 0;
        let mut dx: f64 = 0.0;
        let mut dy: f64 = 0.0;
        let rc = unsafe { get_loc(&mut display_id, &mut dx, &mut dy) };
        if rc == INPUT_RESULT_SUCCESS {
            LAST_CURSOR_X.store(dx.round() as i32, Ordering::Relaxed);
            LAST_CURSOR_Y.store(dy.round() as i32, Ordering::Relaxed);
        } else if rc == INPUT_PERMISSION_DENIED {
            POINTER_LOC_DENIED.store(true, Ordering::Relaxed);
        }
    }
}

pub fn stop_cursor_monitor() {
    if MONITOR_ACTIVE.swap(false, Ordering::SeqCst) {
        if let Some(api) = api() {
            if let Some(remove_monitor) = api.remove_mouse_monitor {
                let rc = unsafe { remove_monitor(on_mouse_monitor) };
                if rc != INPUT_RESULT_SUCCESS {
                    log::warn!(
                        "ohos input: OH_Input_RemoveMouseEventMonitor failed: rc={}",
                        rc
                    );
                } else {
                    log::info!("ohos input: cursor monitor stopped");
                }
            }
        }
    }
    LAST_CURSOR_X.store(INVALID_CURSOR_POS, Ordering::Relaxed);
    LAST_CURSOR_Y.store(INVALID_CURSOR_POS, Ordering::Relaxed);
}

#[inline]
fn update_peer_input(conn: i32) {
    if let Ok(mut lock) = LAST_PEER_INPUT.lock() {
        *lock = (conn, get_time());
    }
}

struct StatePos {
    cursor_pos: (i32, i32),
}

impl Default for StatePos {
    fn default() -> Self {
        Self {
            cursor_pos: (INVALID_CURSOR_POS, INVALID_CURSOR_POS),
        }
    }
}

impl Reset for StatePos {
    fn reset(&mut self) {
        self.cursor_pos = (INVALID_CURSOR_POS, INVALID_CURSOR_POS);
    }
}

impl StatePos {
    #[inline]
    fn is_valid(&self) -> bool {
        self.cursor_pos.0 != INVALID_CURSOR_POS && self.cursor_pos.1 != INVALID_CURSOR_POS
    }

    #[inline]
    fn is_moved(&self, x: i32, y: i32) -> bool {
        self.is_valid() && (self.cursor_pos.0 != x || self.cursor_pos.1 != y)
    }
}

pub fn new_pos() -> GenericService {
    let svc = EmptyExtraFieldService::new(NAME_POS.to_owned(), false);
    GenericService::repeat::<StatePos, _, _>(&svc.clone(), 33, run_pos);
    svc.sp
}

fn run_pos(sp: EmptyExtraFieldService, state: &mut StatePos) -> ResultType<()> {
    let mut x = LAST_CURSOR_X.load(Ordering::Relaxed);
    let mut y = LAST_CURSOR_Y.load(Ordering::Relaxed);

    if (!MONITOR_ACTIVE.load(Ordering::Relaxed)
        || x == INVALID_CURSOR_POS
        || y == INVALID_CURSOR_POS)
        && !POINTER_LOC_DENIED.load(Ordering::Relaxed)
    {
        if let Some(api) = api() {
            if let Some(get_loc) = api.get_pointer_location {
                let mut display_id: i32 = 0;
                let mut dx: f64 = 0.0;
                let mut dy: f64 = 0.0;
                let rc = unsafe { get_loc(&mut display_id, &mut dx, &mut dy) };
                if rc == INPUT_RESULT_SUCCESS {
                    x = dx.round() as i32;
                    y = dy.round() as i32;
                    LAST_CURSOR_X.store(x, Ordering::Relaxed);
                    LAST_CURSOR_Y.store(y, Ordering::Relaxed);
                } else if rc == INPUT_PERMISSION_DENIED {
                    POINTER_LOC_DENIED.store(true, Ordering::Relaxed);
                }
            }
        }
    }

    if x == INVALID_CURSOR_POS || y == INVALID_CURSOR_POS {
        return Ok(());
    }

    if state.is_moved(x, y) {
        let mut msg_out = Message::new();
        msg_out.set_cursor_position(CursorPosition {
            x,
            y,
            ..Default::default()
        });
        let (peer_conn, peer_time) = *LAST_PEER_INPUT.lock().unwrap();
        let recent_peer = get_time() - peer_time < 300;
        if !recent_peer {
            sp.send_without(msg_out, 0);
        } else if peer_conn > 0 {
            sp.send_without(msg_out, peer_conn);
        }
    }
    state.cursor_pos = (x, y);

    sp.snapshot(|sps| {
        let mut msg_out = Message::new();
        msg_out.set_cursor_position(CursorPosition {
            x: state.cursor_pos.0,
            y: state.cursor_pos.1,
            ..Default::default()
        });
        sps.send(msg_out);
        Ok(())
    })?;
    Ok(())
}

/// Screen size in px, as reported by ArkTS when capture starts.
pub fn set_display_size(width: i32, height: i32) {
    DISPLAY_W.store(width, Ordering::Relaxed);
    DISPLAY_H.store(height, Ordering::Relaxed);
}

fn clamp_to_display(x: i32, y: i32) -> (i32, i32) {
    let w = DISPLAY_W.load(Ordering::Relaxed);
    let h = DISPLAY_H.load(Ordering::Relaxed);
    // 0 means "not set" to the injector, so keep the pointer inside 1..size.
    let x = if w > 1 { x.clamp(1, w - 1) } else { x.max(1) };
    let y = if h > 1 { y.clamp(1, h - 1) } else { y.max(1) };
    (x, y)
}

fn report(action: &str, rc: i32) {
    if rc != INPUT_RESULT_SUCCESS {
        hbb_common::throttled_log!(
            Duration::from_secs(60),
            warn,
            "ohos input: {} failed, rc={}",
            action,
            rc
        );
    }
}

fn is_modifier_keycode(code: i32) -> bool {
    matches!(
        code,
        KEYCODE_ALT_LEFT
            | KEYCODE_ALT_RIGHT
            | KEYCODE_SHIFT_LEFT
            | KEYCODE_SHIFT_RIGHT
            | KEYCODE_CTRL_LEFT
            | KEYCODE_CTRL_RIGHT
            | KEYCODE_META_LEFT
            | KEYCODE_META_RIGHT
    )
}

fn with_temp_mods<F: FnOnce()>(modifiers: &[i32], f: F) {
    let mut temp_mods = Vec::new();
    for &code in modifiers {
        if is_modifier_keycode(code) {
            let already_down = PRESSED_KEYS
                .lock()
                .map(|keys| keys.contains(&code))
                .unwrap_or(false);
            if !already_down {
                inject_key(code, true);
                temp_mods.push(code);
            }
        }
    }
    f();
    for code in temp_mods.into_iter().rev() {
        inject_key(code, false);
    }
}

fn inject_key(code: i32, down: bool) {
    let Some(api) = api() else {
        return;
    };
    if !is_authorized() {
        hbb_common::throttled_log!(
            Duration::from_secs(60),
            info,
            "ohos input: injection not authorized yet, key event dropped"
        );
        return;
    }
    unsafe {
        let mut ev = (api.create_key)();
        if ev.is_null() {
            return;
        }
        (api.set_key_action)(ev, if down { KEY_ACTION_DOWN } else { KEY_ACTION_UP });
        (api.set_key_code)(ev, code);
        if let Some(set_time) = api.set_key_action_time {
            set_time(ev, monotonic_us());
        }
        let rc = (api.inject_key)(ev);
        (api.destroy_key)(&mut ev);
        if rc == INPUT_RESULT_SUCCESS {
            track_pressed_key(code, down);
        }
        if KEY_EVENTS.fetch_add(1, Ordering::Relaxed) < 12 {
            log::info!("ohos input: key code {} down={} rc={}", code, down, rc);
        }
        report("key", rc);
    }
}

fn track_pressed_key(code: i32, down: bool) {
    let Ok(mut keys) = PRESSED_KEYS.lock() else {
        return;
    };
    if down {
        if !keys.contains(&code) {
            keys.push(code);
        }
    } else if let Some(pos) = keys.iter().position(|pressed| *pressed == code) {
        keys.remove(pos);
    }
}

fn execute_release_pressed_input() {
    let keys = match PRESSED_KEYS.lock() {
        Ok(mut keys) => std::mem::take(&mut *keys),
        Err(_) => Vec::new(),
    };
    for code in keys {
        inject_key(code, false);
    }
    SHIFT_DOWN.store(false, Ordering::Relaxed);
    let button = WORKER_HELD_BUTTON.swap(MOUSE_BUTTON_OHOS_NONE, Ordering::Relaxed);
    if button != MOUSE_BUTTON_OHOS_NONE {
        inject_mouse_button(button, false, 0, 0);
    }
}

/// Release every key and mouse button this process still holds down. Called
/// when a session ends: the peer may disconnect before sending the matching
/// key up, and a key left down makes the system repeat it forever, which in
/// turn blocks the lock screen from accepting any further input.
pub fn release_pressed_input() {
    SHIFT_DOWN.store(false, Ordering::Relaxed);
    LAST_BUTTON.store(MOUSE_BUTTON_OHOS_NONE, Ordering::Relaxed);
    if INPUT_WORKER.get().is_none() {
        return;
    }
    enqueue_op(InputOp::ReleasePressedInput);
}

fn is_axis_action(action: i32) -> bool {
    action == MOUSE_ACTION_AXIS_BEGIN
        || action == MOUSE_ACTION_AXIS_UPDATE
        || action == MOUSE_ACTION_AXIS_END
}

fn send_mouse(action: i32, button: i32, axis_type: i32, axis_value: f32, x: i32, y: i32) -> i32 {
    let Some(api) = api() else {
        return -1;
    };
    if !is_authorized() {
        hbb_common::throttled_log!(
            Duration::from_secs(60),
            info,
            "ohos input: injection not authorized yet, mouse event dropped"
        );
        return -1;
    }
    unsafe {
        let mut ev = (api.create_mouse)();
        if ev.is_null() {
            return -1;
        }
        (api.set_mouse_action)(ev, action);
        if button != MOUSE_BUTTON_OHOS_NONE {
            (api.set_mouse_button)(ev, button);
        }
        if is_axis_action(action) {
            (api.set_mouse_axis_type)(ev, axis_type);
            (api.set_mouse_axis_value)(ev, axis_value);
        }
        (api.set_mouse_display_id)(ev, 0);
        (api.set_mouse_display_x)(ev, x);
        (api.set_mouse_display_y)(ev, y);
        if let Some(set_gx) = api.set_mouse_global_x {
            set_gx(ev, x);
        }
        if let Some(set_gy) = api.set_mouse_global_y {
            set_gy(ev, y);
        }
        if let Some(set_time) = api.set_mouse_action_time {
            set_time(ev, monotonic_us());
        }
        let rc = if let Some(inject_global) = api.inject_mouse_global {
            inject_global(ev)
        } else if let Some(inject) = api.inject_mouse {
            inject(ev)
        } else {
            -1
        };
        if !MOUSE_LOGGED.swap(true, Ordering::Relaxed) {
            log::info!("ohos input: mouse action {} at ({}, {}) rc={}", action, x, y, rc);
        }
        (api.destroy_mouse)(&mut ev);
        report("mouse", rc);
        rc
    }
}

/// `button` is the button held during a drag. OpenHarmony's window move/drag
/// controller only continues a drag while the move event carries that button;
/// a move without it is a plain hover and ends the drag where it started.
fn inject_mouse_move(x: i32, y: i32, button: i32) {
    let (x, y) = clamp_to_display(x, y);
    if button != MOUSE_BUTTON_OHOS_NONE && !DRAG_MOVE_LOGGED.swap(true, Ordering::Relaxed) {
        log::info!("ohos input: drag move button {} at ({}, {})", button, x, y);
    }
    send_mouse(
        MOUSE_ACTION_MOVE,
        button,
        MOUSE_AXIS_VERTICAL,
        0.0,
        x,
        y,
    );
}

/// The Flutter client sends button events without coordinates, only the
/// button mask. Reuse the last move position instead of the display origin so
/// the click lands where the pointer already is.
fn inject_mouse_button(button: i32, down: bool, x: i32, y: i32) {
    let (x, y) = if x > 0 && y > 0 {
        (x, y)
    } else {
        (
            LAST_X.load(Ordering::Relaxed),
            LAST_Y.load(Ordering::Relaxed),
        )
    };
    let (x, y) = clamp_to_display(x, y);
    let action = if down {
        WORKER_HELD_BUTTON.store(button, Ordering::Relaxed);
        MOUSE_ACTION_BUTTON_DOWN
    } else {
        MOUSE_ACTION_BUTTON_UP
    };
    if down {
        if !MOUSE_BUTTON_LOGGED.swap(true, Ordering::Relaxed) {
            log::info!("ohos input: button {} down at ({}, {})", button, x, y);
        }
    } else if !MOUSE_BUTTON_UP_LOGGED.swap(true, Ordering::Relaxed) {
        log::info!("ohos input: button {} up at ({}, {})", button, x, y);
    }
    send_mouse(action, button, MOUSE_AXIS_VERTICAL, 0.0, x, y);
    if !down {
        WORKER_HELD_BUTTON.store(MOUSE_BUTTON_OHOS_NONE, Ordering::Relaxed);
    }
}

/// A wheel notch is a whole axis gesture: BEGIN opens it, each UPDATE carries
/// one notch worth of delta, END closes it. ArkUI (`PanRecognizer`) only turns
/// UPDATE/END axis values into scroll offset, so the value must not sit on
/// BEGIN - that is why an axis value on the opening event scrolls nothing.
/// `clicks` is the number of notches, sign included.
fn inject_mouse_wheel(
    axis_type: i32,
    clicks: i32,
    rows: f32,
    x: i32,
    y: i32,
) -> (i32, i32) {
    let count = clicks.clamp(-MAX_WHEEL_CLICKS, MAX_WHEEL_CLICKS);
    if count == 0 {
        return (-1, -1);
    }
    let step = WHEEL_DEGREES_PER_CLICK * rows;
    let step = if count > 0 { step } else { -step };
    let rc_begin = send_mouse(
        MOUSE_ACTION_AXIS_BEGIN,
        MOUSE_BUTTON_OHOS_NONE,
        axis_type,
        0.0,
        x,
        y,
    );
    for _ in 0..count.abs() {
        send_mouse(
            MOUSE_ACTION_AXIS_UPDATE,
            MOUSE_BUTTON_OHOS_NONE,
            axis_type,
            step,
            x,
            y,
        );
    }
    let rc_end = send_mouse(
        MOUSE_ACTION_AXIS_END,
        MOUSE_BUTTON_OHOS_NONE,
        axis_type,
        0.0,
        x,
        y,
    );
    (rc_begin, rc_end)
}

fn inject_touch(action: i32, finger_id: i32, x: i32, y: i32) {
    let Some(api) = api() else {
        return;
    };
    let (
        Some(create_touch),
        Some(destroy_touch),
        Some(set_touch_action),
        Some(set_touch_finger_id),
        Some(set_touch_x),
        Some(set_touch_y),
        Some(inject_touch),
    ) = (
        api.create_touch,
        api.destroy_touch,
        api.set_touch_action,
        api.set_touch_finger_id,
        api.set_touch_display_x,
        api.set_touch_display_y,
        api.inject_touch,
    )
    else {
        return;
    };
    if !is_authorized() {
        hbb_common::throttled_log!(
            Duration::from_secs(60),
            info,
            "ohos input: injection not authorized yet, touch event dropped"
        );
        return;
    }
    unsafe {
        let mut ev = create_touch();
        if ev.is_null() {
            return;
        }
        set_touch_action(ev, action);
        set_touch_finger_id(ev, finger_id);
        set_touch_x(ev, x);
        set_touch_y(ev, y);
        if let Some(set_time) = api.set_touch_action_time {
            set_time(ev, monotonic_us());
        }
        let rc = inject_touch(ev);
        destroy_touch(&mut ev);
        report("touch", rc);
    }
}

fn map_button(buttons: i32) -> Option<i32> {
    use crate::common::input::*;
    if buttons & MOUSE_BUTTON_LEFT != 0 {
        Some(MOUSE_BUTTON_OHOS_LEFT)
    } else if buttons & MOUSE_BUTTON_RIGHT != 0 {
        Some(MOUSE_BUTTON_OHOS_RIGHT)
    } else if buttons & MOUSE_BUTTON_WHEEL != 0 {
        Some(MOUSE_BUTTON_OHOS_MIDDLE)
    } else if buttons & MOUSE_BUTTON_BACK != 0 {
        Some(MOUSE_BUTTON_OHOS_BACK)
    } else if buttons & MOUSE_BUTTON_FORWARD != 0 {
        Some(MOUSE_BUTTON_OHOS_FORWARD)
    } else {
        None
    }
}

fn collect_modifiers(
    modifiers: &[hbb_common::protobuf::EnumOrUnknown<ControlKey>],
) -> Vec<i32> {
    let mut out = Vec::with_capacity(modifiers.len());
    for m in modifiers {
        if let Ok(ck) = m.enum_value() {
            if let Some(code) = control_key_code(ck) {
                if is_modifier_keycode(code) && !out.contains(&code) {
                    out.push(code);
                }
            }
        }
    }
    out
}

/// Feed a RustDesk `MouseEvent` into the coalesced async system injector.
pub fn handle_mouse(evt: &MouseEvent) {
    use crate::common::input::*;
    let evt_type = evt.mask & MOUSE_TYPE_MASK;
    let buttons = evt.mask >> 3;
    match evt_type {
        MOUSE_TYPE_MOVE => {
            // An absolute move carries no button bits (`send_mouse(0, x, y, ..)`),
            // so a drag would degrade to a hover and the window would never
            // follow. Fall back to the button recorded by the matching DOWN.
            let button = map_button(buttons).unwrap_or_else(|| LAST_BUTTON.load(Ordering::Relaxed));
            let (x, y) = clamp_to_display(evt.x, evt.y);
            LAST_X.store(x, Ordering::Relaxed);
            LAST_Y.store(y, Ordering::Relaxed);
            LAST_CURSOR_X.store(x, Ordering::Relaxed);
            LAST_CURSOR_Y.store(y, Ordering::Relaxed);
            update_peer_input(0);
            enqueue_move(x, y, button);
        }
        MOUSE_TYPE_DOWN => {
            if let Some(button) = map_button(buttons) {
                let (x, y) = if evt.x > 0 && evt.y > 0 {
                    (evt.x, evt.y)
                } else {
                    (
                        LAST_X.load(Ordering::Relaxed),
                        LAST_Y.load(Ordering::Relaxed),
                    )
                };
                let (x, y) = clamp_to_display(x, y);
                LAST_X.store(x, Ordering::Relaxed);
                LAST_Y.store(y, Ordering::Relaxed);
                LAST_CURSOR_X.store(x, Ordering::Relaxed);
                LAST_CURSOR_Y.store(y, Ordering::Relaxed);
                LAST_BUTTON.store(button, Ordering::Relaxed);
                update_peer_input(0);
                enqueue_mouse_op(InputOp::MouseButton {
                    button,
                    down: true,
                    x,
                    y,
                    modifiers: collect_modifiers(&evt.modifiers),
                });
            }
        }
        MOUSE_TYPE_UP => {
            // Some peers clear the button bits on UP; release the button the
            // matching DOWN recorded so the injector never stays pressed.
            let button = map_button(buttons).unwrap_or_else(|| LAST_BUTTON.load(Ordering::Relaxed));
            if button != MOUSE_BUTTON_OHOS_NONE {
                let (x, y) = if evt.x > 0 && evt.y > 0 {
                    (evt.x, evt.y)
                } else {
                    (
                        LAST_X.load(Ordering::Relaxed),
                        LAST_Y.load(Ordering::Relaxed),
                    )
                };
                let (x, y) = clamp_to_display(x, y);
                LAST_X.store(x, Ordering::Relaxed);
                LAST_Y.store(y, Ordering::Relaxed);
                LAST_CURSOR_X.store(x, Ordering::Relaxed);
                LAST_CURSOR_Y.store(y, Ordering::Relaxed);
                LAST_BUTTON.store(MOUSE_BUTTON_OHOS_NONE, Ordering::Relaxed);
                update_peer_input(0);
                enqueue_mouse_op(InputOp::MouseButton {
                    button,
                    down: false,
                    x,
                    y,
                    modifiers: Vec::new(),
                });
            }
        }
        MOUSE_TYPE_WHEEL | MOUSE_TYPE_TRACKPAD => {
            // Same sign convention as the desktop backends (non-Windows):
            // scroll up is positive on both axes.
            let dx = -evt.x;
            let dy = -evt.y;
            if dx == 0 && dy == 0 {
                return;
            }
            // A trackpad already reports fine-grained deltas, a wheel notch
            // has to be scaled the way the platform scales real ones.
            let rows = if evt_type == MOUSE_TYPE_TRACKPAD {
                1.0
            } else {
                WHEEL_ROWS_PER_CLICK
            };
            let x = LAST_X.load(Ordering::Relaxed);
            let y = LAST_Y.load(Ordering::Relaxed);
            enqueue_mouse_op(InputOp::MouseScroll {
                x,
                y,
                dx,
                dy,
                rows,
                raw_x: evt.x,
                raw_y: evt.y,
                evt_type,
            });
        }
        MOUSE_TYPE_MOVE_RELATIVE => {
            let x = LAST_X.load(Ordering::Relaxed) + evt.x;
            let y = LAST_Y.load(Ordering::Relaxed) + evt.y;
            let (x, y) = clamp_to_display(x, y);
            LAST_X.store(x, Ordering::Relaxed);
            LAST_Y.store(y, Ordering::Relaxed);
            LAST_CURSOR_X.store(x, Ordering::Relaxed);
            LAST_CURSOR_Y.store(y, Ordering::Relaxed);
            update_peer_input(0);
            enqueue_move(x, y, LAST_BUTTON.load(Ordering::Relaxed));
        }
        _ => {}
    }
}

/// Feed a RustDesk `PointerDeviceEvent` (touch pan events) into the system injector.
pub fn handle_pointer(evt: &PointerDeviceEvent, _conn: i32) {
    let Some(pointer_device_event::Union::TouchEvent(touch)) = &evt.union else {
        return;
    };
    let (action, x, y) = match &touch.union {
        Some(touch_event::Union::PanStart(p)) => (TOUCH_ACTION_DOWN, p.x, p.y),
        Some(touch_event::Union::PanUpdate(p)) => (TOUCH_ACTION_MOVE, p.x, p.y),
        Some(touch_event::Union::PanEnd(p)) => (TOUCH_ACTION_UP, p.x, p.y),
        _ => return,
    };
    let (x, y) = clamp_to_display(x, y);
    update_peer_input(_conn);
    enqueue_op(InputOp::Touch {
        action,
        finger_id: 0,
        x,
        y,
    });
}

fn is_shift_code(code: i32) -> bool {
    code == KEYCODE_SHIFT_LEFT || code == KEYCODE_SHIFT_RIGHT
}

fn apply_key(code: i32, needs_shift: bool, evt: &KeyEvent) {
    let modifiers = collect_modifiers(&evt.modifiers);
    if evt.press {
        enqueue_op(InputOp::KeyPress {
            code,
            needs_shift,
            modifiers,
        });
    } else {
        enqueue_op(InputOp::Key {
            code,
            down: evt.down,
            needs_shift,
            modifiers,
        });
    }
}

fn send_char_key(code: i32, needs_shift: bool, evt: &KeyEvent) {
    let needs_shift = needs_shift && !SHIFT_DOWN.load(Ordering::Relaxed);
    apply_key(code, needs_shift, evt);
}

/// Track a held Shift so `send_char_key` does not press it twice. A full press
/// (`press`) releases the modifier before the event returns.
fn track_shift(code: i32, evt: &KeyEvent) {
    if is_shift_code(code) {
        SHIFT_DOWN.store(!evt.press && evt.down, Ordering::Relaxed);
    }
}

fn enqueue_press(code: i32, needs_shift: bool) {
    let needs_shift = needs_shift && !SHIFT_DOWN.load(Ordering::Relaxed);
    enqueue_op(InputOp::KeyPress {
        code,
        needs_shift,
        modifiers: Vec::new(),
    });
}

/// Type a composed string one key press at a time (translate/legacy modes send
/// the resulting text instead of key positions). Non-ASCII needs an IME and is
/// rejected for now.
fn handle_text(text: &str) {
    for ch in text.chars() {
        match char_keycode(ch) {
            Some((code, needs_shift)) => enqueue_press(code, needs_shift),
            None => hbb_common::throttled_log!(
                Duration::from_secs(60),
                debug,
                "ohos input: unsupported text char {:?}",
                ch
            ),
        }
    }
}

fn control_key_code(ck: ControlKey) -> Option<i32> {
    use ControlKey::*;
    let value = ck as i32;
    if (Numpad0 as i32..=Numpad9 as i32).contains(&value) {
        return Some(KEYCODE_NUMPAD_0 + (value - Numpad0 as i32));
    }
    Some(match ck {
        Alt | ControlKey::Option => KEYCODE_ALT_LEFT,
        Backspace => KEYCODE_DEL,
        CapsLock => KEYCODE_CAPS_LOCK,
        Control => KEYCODE_CTRL_LEFT,
        Delete => KEYCODE_FORWARD_DEL,
        DownArrow => KEYCODE_DPAD_DOWN,
        End => KEYCODE_MOVE_END,
        Escape => KEYCODE_ESCAPE,
        Home => KEYCODE_MOVE_HOME,
        LeftArrow => KEYCODE_DPAD_LEFT,
        Meta => KEYCODE_META_LEFT,
        PageDown => KEYCODE_PAGE_DOWN,
        PageUp => KEYCODE_PAGE_UP,
        Return => KEYCODE_ENTER,
        RightArrow => KEYCODE_DPAD_RIGHT,
        Shift => KEYCODE_SHIFT_LEFT,
        Space => KEYCODE_SPACE,
        Tab => KEYCODE_TAB,
        UpArrow => KEYCODE_DPAD_UP,
        Menu | Apps => KEYCODE_MENU,
        Pause => KEYCODE_BREAK,
        Scroll => KEYCODE_SCROLL_LOCK,
        NumLock => KEYCODE_NUM_LOCK,
        RWin => KEYCODE_META_RIGHT,
        Multiply => KEYCODE_NUMPAD_MULTIPLY,
        Add => KEYCODE_NUMPAD_ADD,
        Subtract => KEYCODE_NUMPAD_SUBTRACT,
        Decimal => KEYCODE_NUMPAD_DOT,
        Divide => KEYCODE_NUMPAD_DIVIDE,
        Equals => KEYCODE_NUMPAD_EQUALS,
        NumpadEnter => KEYCODE_NUMPAD_ENTER,
        RShift => KEYCODE_SHIFT_RIGHT,
        RControl => KEYCODE_CTRL_RIGHT,
        RAlt => KEYCODE_ALT_RIGHT,
        Snapshot => KEYCODE_SYSRQ,
        Insert => KEYCODE_INSERT,
        F1 => KEYCODE_F1,
        F2 => KEYCODE_F1 + 1,
        F3 => KEYCODE_F1 + 2,
        F4 => KEYCODE_F1 + 3,
        F5 => KEYCODE_F1 + 4,
        F6 => KEYCODE_F1 + 5,
        F7 => KEYCODE_F1 + 6,
        F8 => KEYCODE_F1 + 7,
        F9 => KEYCODE_F1 + 8,
        F10 => KEYCODE_F1 + 9,
        F11 => KEYCODE_F1 + 10,
        F12 => KEYCODE_F1 + 11,
        VolumeUp => KEYCODE_VOLUME_UP,
        VolumeDown => KEYCODE_VOLUME_DOWN,
        VolumeMute => KEYCODE_VOLUME_MUTE,
        Power => KEYCODE_POWER,
        _ => return None,
    })
}

fn letter(c: u8) -> i32 {
    KEYCODE_A + (c - b'a') as i32
}

/// Maps an X11 keycode (evdev code + 8) to an OpenHarmony keycode.
///
/// This host reports `pi.platform = "HarmonyOS"`, so desktop and OHOS
/// controllers fall through to their Linux/X11 branch in `_map_keyboard_mode`,
/// while Android and iOS controllers send raw USB HID usages instead.
fn linux_keycode_to_ohos(code: i32) -> Option<i32> {
    Some(match code {
        9 => KEYCODE_ESCAPE,
        10..=18 => KEYCODE_0 + (code - 9),
        19 => KEYCODE_0,
        20 => KEYCODE_MINUS,
        21 => KEYCODE_EQUALS,
        22 => KEYCODE_DEL,
        23 => KEYCODE_TAB,
        24 => letter(b'q'),
        25 => letter(b'w'),
        26 => letter(b'e'),
        27 => letter(b'r'),
        28 => letter(b't'),
        29 => letter(b'y'),
        30 => letter(b'u'),
        31 => letter(b'i'),
        32 => letter(b'o'),
        33 => letter(b'p'),
        34 => KEYCODE_LEFT_BRACKET,
        35 => KEYCODE_RIGHT_BRACKET,
        36 => KEYCODE_ENTER,
        37 => KEYCODE_CTRL_LEFT,
        38 => letter(b'a'),
        39 => letter(b's'),
        40 => letter(b'd'),
        41 => letter(b'f'),
        42 => letter(b'g'),
        43 => letter(b'h'),
        44 => letter(b'j'),
        45 => letter(b'k'),
        46 => letter(b'l'),
        47 => KEYCODE_SEMICOLON,
        48 => KEYCODE_APOSTROPHE,
        49 => KEYCODE_GRAVE,
        50 => KEYCODE_SHIFT_LEFT,
        51 => KEYCODE_BACKSLASH,
        52 => letter(b'z'),
        53 => letter(b'x'),
        54 => letter(b'c'),
        55 => letter(b'v'),
        56 => letter(b'b'),
        57 => letter(b'n'),
        58 => letter(b'm'),
        59 => KEYCODE_COMMA,
        60 => KEYCODE_PERIOD,
        61 => KEYCODE_SLASH,
        62 => KEYCODE_SHIFT_RIGHT,
        63 => KEYCODE_NUMPAD_MULTIPLY,
        64 => KEYCODE_ALT_LEFT,
        65 => KEYCODE_SPACE,
        66 => KEYCODE_CAPS_LOCK,
        67..=76 => KEYCODE_F1 + (code - 67),
        77 => KEYCODE_NUM_LOCK,
        78 => KEYCODE_SCROLL_LOCK,
        79 => KEYCODE_NUMPAD_0 + 7,
        80 => KEYCODE_NUMPAD_0 + 8,
        81 => KEYCODE_NUMPAD_0 + 9,
        82 => KEYCODE_NUMPAD_SUBTRACT,
        83 => KEYCODE_NUMPAD_0 + 4,
        84 => KEYCODE_NUMPAD_0 + 5,
        85 => KEYCODE_NUMPAD_0 + 6,
        86 => KEYCODE_NUMPAD_ADD,
        87 => KEYCODE_NUMPAD_0 + 1,
        88 => KEYCODE_NUMPAD_0 + 2,
        89 => KEYCODE_NUMPAD_0 + 3,
        90 => KEYCODE_NUMPAD_0,
        91 => KEYCODE_NUMPAD_DOT,
        95 => KEYCODE_F1 + 10,
        96 => KEYCODE_F1 + 11,
        104 => KEYCODE_NUMPAD_ENTER,
        105 => KEYCODE_CTRL_RIGHT,
        106 => KEYCODE_NUMPAD_DIVIDE,
        107 => KEYCODE_SYSRQ,
        108 => KEYCODE_ALT_RIGHT,
        110 => KEYCODE_MOVE_HOME,
        111 => KEYCODE_DPAD_UP,
        112 => KEYCODE_PAGE_UP,
        113 => KEYCODE_DPAD_LEFT,
        114 => KEYCODE_DPAD_RIGHT,
        115 => KEYCODE_MOVE_END,
        116 => KEYCODE_DPAD_DOWN,
        117 => KEYCODE_PAGE_DOWN,
        118 => KEYCODE_INSERT,
        119 => KEYCODE_FORWARD_DEL,
        121 => KEYCODE_VOLUME_MUTE,
        122 => KEYCODE_VOLUME_DOWN,
        123 => KEYCODE_VOLUME_UP,
        125 => KEYCODE_NUMPAD_EQUALS,
        129 => KEYCODE_NUMPAD_COMMA,
        133 => KEYCODE_META_LEFT,
        134 => KEYCODE_META_RIGHT,
        135 => KEYCODE_MENU,
        _ => return None,
    })
}

fn rdev_key_to_ohos(key: rdev::Key) -> Option<i32> {
    use rdev::Key::*;
    Some(match key {
        Alt => KEYCODE_ALT_LEFT,
        AltGr => KEYCODE_ALT_RIGHT,
        Backspace => KEYCODE_DEL,
        CapsLock => KEYCODE_CAPS_LOCK,
        ControlLeft => KEYCODE_CTRL_LEFT,
        ControlRight => KEYCODE_CTRL_RIGHT,
        Delete => KEYCODE_FORWARD_DEL,
        DownArrow => KEYCODE_DPAD_DOWN,
        End => KEYCODE_MOVE_END,
        Escape => KEYCODE_ESCAPE,
        F1 => KEYCODE_F1,
        F2 => KEYCODE_F1 + 1,
        F3 => KEYCODE_F1 + 2,
        F4 => KEYCODE_F1 + 3,
        F5 => KEYCODE_F1 + 4,
        F6 => KEYCODE_F1 + 5,
        F7 => KEYCODE_F1 + 6,
        F8 => KEYCODE_F1 + 7,
        F9 => KEYCODE_F1 + 8,
        F10 => KEYCODE_F1 + 9,
        F11 => KEYCODE_F1 + 10,
        F12 => KEYCODE_F1 + 11,
        Home => KEYCODE_MOVE_HOME,
        LeftArrow => KEYCODE_DPAD_LEFT,
        MetaLeft => KEYCODE_META_LEFT,
        MetaRight => KEYCODE_META_RIGHT,
        PageDown => KEYCODE_PAGE_DOWN,
        PageUp => KEYCODE_PAGE_UP,
        Return => KEYCODE_ENTER,
        RightArrow => KEYCODE_DPAD_RIGHT,
        ShiftLeft => KEYCODE_SHIFT_LEFT,
        ShiftRight => KEYCODE_SHIFT_RIGHT,
        Space => KEYCODE_SPACE,
        Tab => KEYCODE_TAB,
        UpArrow => KEYCODE_DPAD_UP,
        PrintScreen => KEYCODE_SYSRQ,
        ScrollLock => KEYCODE_SCROLL_LOCK,
        Pause => KEYCODE_BREAK,
        NumLock => KEYCODE_NUM_LOCK,
        BackQuote => KEYCODE_GRAVE,
        Num0 => KEYCODE_0,
        Num1 => KEYCODE_0 + 1,
        Num2 => KEYCODE_0 + 2,
        Num3 => KEYCODE_0 + 3,
        Num4 => KEYCODE_0 + 4,
        Num5 => KEYCODE_0 + 5,
        Num6 => KEYCODE_0 + 6,
        Num7 => KEYCODE_0 + 7,
        Num8 => KEYCODE_0 + 8,
        Num9 => KEYCODE_0 + 9,
        Minus => KEYCODE_MINUS,
        Equal => KEYCODE_EQUALS,
        KeyA => letter(b'a'),
        KeyB => letter(b'b'),
        KeyC => letter(b'c'),
        KeyD => letter(b'd'),
        KeyE => letter(b'e'),
        KeyF => letter(b'f'),
        KeyG => letter(b'g'),
        KeyH => letter(b'h'),
        KeyI => letter(b'i'),
        KeyJ => letter(b'j'),
        KeyK => letter(b'k'),
        KeyL => letter(b'l'),
        KeyM => letter(b'm'),
        KeyN => letter(b'n'),
        KeyO => letter(b'o'),
        KeyP => letter(b'p'),
        KeyQ => letter(b'q'),
        KeyR => letter(b'r'),
        KeyS => letter(b's'),
        KeyT => letter(b't'),
        KeyU => letter(b'u'),
        KeyV => letter(b'v'),
        KeyW => letter(b'w'),
        KeyX => letter(b'x'),
        KeyY => letter(b'y'),
        KeyZ => letter(b'z'),
        LeftBracket => KEYCODE_LEFT_BRACKET,
        RightBracket => KEYCODE_RIGHT_BRACKET,
        BackSlash | IntlBackslash => KEYCODE_BACKSLASH,
        SemiColon => KEYCODE_SEMICOLON,
        Quote => KEYCODE_APOSTROPHE,
        Comma => KEYCODE_COMMA,
        Dot => KEYCODE_PERIOD,
        Slash => KEYCODE_SLASH,
        Insert => KEYCODE_INSERT,
        KpReturn => KEYCODE_NUMPAD_ENTER,
        KpMinus => KEYCODE_NUMPAD_SUBTRACT,
        KpPlus => KEYCODE_NUMPAD_ADD,
        KpMultiply => KEYCODE_NUMPAD_MULTIPLY,
        KpDivide => KEYCODE_NUMPAD_DIVIDE,
        KpDecimal => KEYCODE_NUMPAD_DOT,
        KpEqual => KEYCODE_NUMPAD_EQUALS,
        KpComma => KEYCODE_NUMPAD_COMMA,
        Kp0 => KEYCODE_NUMPAD_0,
        Kp1 => KEYCODE_NUMPAD_0 + 1,
        Kp2 => KEYCODE_NUMPAD_0 + 2,
        Kp3 => KEYCODE_NUMPAD_0 + 3,
        Kp4 => KEYCODE_NUMPAD_0 + 4,
        Kp5 => KEYCODE_NUMPAD_0 + 5,
        Kp6 => KEYCODE_NUMPAD_0 + 6,
        Kp7 => KEYCODE_NUMPAD_0 + 7,
        Kp8 => KEYCODE_NUMPAD_0 + 8,
        Kp9 => KEYCODE_NUMPAD_0 + 9,
        VolumeUp => KEYCODE_VOLUME_UP,
        VolumeDown => KEYCODE_VOLUME_DOWN,
        VolumeMute => KEYCODE_VOLUME_MUTE,
        Apps => KEYCODE_MENU,
        _ => return None,
    })
}

fn char_keycode(ch: char) -> Option<(i32, bool)> {
    let (code, shift) = match ch {
        'a'..='z' => (KEYCODE_A + (ch as i32 - 'a' as i32), false),
        'A'..='Z' => (KEYCODE_A + (ch as i32 - 'A' as i32), true),
        '0'..='9' => (KEYCODE_0 + (ch as i32 - '0' as i32), false),
        ' ' => (KEYCODE_SPACE, false),
        '\n' | '\r' => (KEYCODE_ENTER, false),
        '\t' => (KEYCODE_TAB, false),
        '\u{8}' => (KEYCODE_DEL, false),
        '\u{1b}' => (KEYCODE_ESCAPE, false),
        '`' => (KEYCODE_GRAVE, false),
        '~' => (KEYCODE_GRAVE, true),
        '-' => (KEYCODE_MINUS, false),
        '_' => (KEYCODE_MINUS, true),
        '=' => (KEYCODE_EQUALS, false),
        '+' => (KEYCODE_EQUALS, true),
        '[' => (KEYCODE_LEFT_BRACKET, false),
        '{' => (KEYCODE_LEFT_BRACKET, true),
        ']' => (KEYCODE_RIGHT_BRACKET, false),
        '}' => (KEYCODE_RIGHT_BRACKET, true),
        '\\' => (KEYCODE_BACKSLASH, false),
        '|' => (KEYCODE_BACKSLASH, true),
        ';' => (KEYCODE_SEMICOLON, false),
        ':' => (KEYCODE_SEMICOLON, true),
        '\'' => (KEYCODE_APOSTROPHE, false),
        '"' => (KEYCODE_APOSTROPHE, true),
        '/' => (KEYCODE_SLASH, false),
        '?' => (KEYCODE_SLASH, true),
        ',' => (KEYCODE_COMMA, false),
        '<' => (KEYCODE_COMMA, true),
        '.' => (KEYCODE_PERIOD, false),
        '>' => (KEYCODE_PERIOD, true),
        '!' => (KEYCODE_0 + 1, true),
        '@' => (KEYCODE_0 + 2, true),
        '#' => (KEYCODE_0 + 3, true),
        '$' => (KEYCODE_0 + 4, true),
        '%' => (KEYCODE_0 + 5, true),
        '^' => (KEYCODE_0 + 6, true),
        '&' => (KEYCODE_0 + 7, true),
        '*' => (KEYCODE_0 + 8, true),
        '(' => (KEYCODE_0 + 9, true),
        ')' => (KEYCODE_0, true),
        _ => return None,
    };
    Some((code, shift))
}

fn describe_key(evt: &KeyEvent) -> String {
    match &evt.union {
        Some(key_event::Union::Chr(code)) => format!("chr {}", code),
        Some(key_event::Union::ControlKey(ck)) => {
            format!("control {:?}", ck.enum_value_or(ControlKey::Unknown))
        }
        Some(key_event::Union::Seq(seq)) => format!("seq len {}", seq.len()),
        Some(key_event::Union::Unicode(code)) => format!("unicode {}", code),
        Some(_) => "other".to_owned(),
        None => "none".to_owned(),
    }
}

fn is_mobile_hid_platform(peer_platform: &str) -> bool {
    peer_platform.eq_ignore_ascii_case("android") || peer_platform.eq_ignore_ascii_case("ios")
}

/// Decodes a map/translate `chr` position code using the controller's platform.
///
/// X11 keycodes (9..=135) and USB HID usages overlap heavily, so falling back
/// across the two tables would mis-map keys. Android/iOS controllers send raw
/// USB HID usages for a `"HarmonyOS"` peer; desktop and OHOS controllers send
/// X11 Linux keycodes.
fn position_code_to_ohos(masked: u32, peer_platform: &str) -> Option<i32> {
    if is_mobile_hid_platform(peer_platform) {
        rdev_key_to_ohos(rdev::usb_hid_key_from_code(masked))
    } else {
        linux_keycode_to_ohos(masked as i32)
    }
}

/// Feed a RustDesk `KeyEvent` into the async system injector.
pub fn handle_key(evt: &KeyEvent, peer_platform: &str) {
    let mode = evt.mode.enum_value().unwrap_or(KeyboardMode::Map);
    if !KEY_EVENT_LOGGED.swap(true, Ordering::Relaxed) {
        log::info!(
            "ohos input: key event mode={} press={} down={} {} platform={}",
            evt.mode.value(),
            evt.press,
            evt.down,
            describe_key(evt),
            peer_platform
        );
    }
    match &evt.union {
        Some(key_event::Union::ControlKey(ck)) => {
            let ck = ck.enum_value_or(ControlKey::Unknown);
            let Some(code) = control_key_code(ck) else {
                hbb_common::throttled_log!(
                    Duration::from_secs(60),
                    debug,
                    "ohos input: unsupported control key {:?}",
                    ck
                );
                return;
            };
            track_shift(code, evt);
            apply_key(code, false, evt);
        }
        Some(key_event::Union::Chr(code)) => {
            let code = *code;
            let masked = code & 0xFFFF;
            if mode != KeyboardMode::Legacy {
                match position_code_to_ohos(masked, peer_platform) {
                    Some(keycode) => {
                        track_shift(keycode, evt);
                        apply_key(keycode, false, evt);
                    }
                    None => hbb_common::throttled_log!(
                        Duration::from_secs(60),
                        debug,
                        "ohos input: unsupported position code {} (platform={})",
                        code,
                        peer_platform
                    ),
                }
                return;
            }
            match char::from_u32(masked).and_then(char_keycode) {
                Some((keycode, needs_shift)) => send_char_key(keycode, needs_shift, evt),
                None => hbb_common::throttled_log!(
                    Duration::from_secs(60),
                    debug,
                    "ohos input: unsupported char code {}",
                    code
                ),
            }
        }
        Some(key_event::Union::Seq(seq)) => {
            if evt.press || evt.down {
                handle_text(seq);
            }
        }
        Some(key_event::Union::Unicode(code)) => {
            if (evt.press || evt.down) && *code <= 0xFFFF {
                if let Some(ch) = char::from_u32(*code) {
                    handle_text(&ch.to_string());
                }
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mobile_hid_codes_do_not_collide_with_x11_keycodes() {
        assert_eq!(position_code_to_ohos(0x04, "Android"), Some(letter(b'a')));
        assert_eq!(position_code_to_ohos(0x0A, "Android"), Some(letter(b'g')));
        assert_eq!(position_code_to_ohos(0x28, "Android"), Some(KEYCODE_ENTER));
        assert_eq!(position_code_to_ohos(0x2C, "iOS"), Some(KEYCODE_SPACE));
        assert_eq!(position_code_to_ohos(0x0A, "android"), Some(letter(b'g')));
        assert_eq!(position_code_to_ohos(0x2C, "ios"), Some(KEYCODE_SPACE));
    }

    #[test]
    fn desktop_and_ohos_x11_codes_do_not_fall_back_to_hid() {
        assert_eq!(position_code_to_ohos(10, "Linux"), Some(KEYCODE_0 + 1));
        assert_eq!(position_code_to_ohos(40, "Windows"), Some(letter(b'd')));
        assert_eq!(position_code_to_ohos(44, "Mac OS"), Some(letter(b'j')));
        assert_eq!(position_code_to_ohos(36, "HarmonyOS"), Some(KEYCODE_ENTER));
        // HID 0x04 ('a') is outside the X11 keycode table and must not fall back.
        assert_eq!(position_code_to_ohos(0x04, "Linux"), None);
    }
}
