use crate::{log, Res};
use evdev::{Device, EventType, InputEvent, Key, RelativeAxisType, AbsoluteAxisType};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

const OWN_NAMES: &[&str] = &["RustDesk UInput Keyboard", "mouce-library-fake-mouse", "RustDesk DRM display wake"];

fn is_virtual(path: &Path) -> bool {
    let Some(node) = path.file_name() else { return false };
    std::fs::canonicalize(Path::new("/sys/class/input").join(node).join("device"))
        .map(|p| p.starts_with("/sys/devices/virtual"))
        .unwrap_or(false)
}

fn wanted(dev: &Device) -> bool {
    let keys = dev.supported_keys();
    let has = |k: Key| keys.map_or(false, |s| s.contains(k));
    has(Key::KEY_A)
        || has(Key::BTN_LEFT)
        || has(Key::BTN_TOUCH)
        || dev.supported_relative_axes().map_or(false, |s| s.contains(RelativeAxisType::REL_X))
        || dev.supported_absolute_axes().map_or(false, |s| s.contains(AbsoluteAxisType::ABS_X))
}

fn release_held(dev: &mut Device) -> Res<usize> {
    let held = dev.get_key_state()?;
    let mut events: Vec<InputEvent> = held.iter().map(|k| InputEvent::new(EventType::KEY, k.code(), 0)).collect();
    let n = events.len();
    if n > 0 {
        events.push(InputEvent::new(EventType::SYNCHRONIZATION, 0, 0));
        dev.send_events(&events)?;
    }
    Ok(n)
}

fn scan(grabbed: &mut HashMap<PathBuf, Device>) {
    for (path, mut dev) in evdev::enumerate() {
        if grabbed.contains_key(&path) {
            continue;
        }
        let name = dev.name().unwrap_or("").to_string();
        let virt = is_virtual(&path);
        if virt && OWN_NAMES.contains(&name.as_str()) {
            continue;
        }
        if !wanted(&dev) {
            continue;
        }
        let released = match release_held(&mut dev) {
            Ok(n) => n,
            Err(e) => {
                log(&format!("release {} failed: {}", path.display(), e));
                0
            }
        };
        match dev.grab() {
            Ok(()) => {
                log(&format!("GRABBED {} '{}' virtual={} released_keys={}", path.display(), name, virt, released));
                grabbed.insert(path, dev);
            }
            Err(e) => {
                log(&format!("GRAB_FAILED {} '{}': {} (raw {:?})", path.display(), name, e, e.raw_os_error()));
                if e.raw_os_error() == Some(libc::EBUSY) {
                    grabbed.insert(path, dev);
                }
            }
        }
    }
    grabbed.retain(|p, _| p.exists());
}

pub fn run(secs: u64) -> Res<()> {
    let mut grabbed = HashMap::new();
    scan(&mut grabbed);
    log(&format!("GRAB_READY {} devices", grabbed.len()));
    let end = Instant::now() + Duration::from_secs(secs);
    while Instant::now() < end {
        std::thread::sleep(Duration::from_secs(1));
        scan(&mut grabbed);
    }
    drop(grabbed);
    log("GRAB_RELEASED");
    Ok(())
}
