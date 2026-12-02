use super::{Disabled, OriginalScale};
use crate::platform::display_scale::{self, Display, State, Target};
use base::config::keys;
use hbb_common::{bail, config::Config, log, throttled_log, ResultType};
use std::{collections::HashMap, time::Duration};

pub(super) fn original_resolution(
    originals: &HashMap<String, OriginalScale>,
    state: &State,
    name: &str,
) -> (u32, u32) {
    // PipeWire names are empty, so the legacy record is not per monitor.
    if name.is_empty() {
        return state.resolution;
    }
    let mut resolutions = super::super::CHANGED_RESOLUTIONS.write().unwrap();
    let Some(record) = resolutions.get_mut(name) else {
        return state.resolution;
    };
    if originals
        .iter()
        .any(|(id, o)| id != &state.identity && o.display_name == name)
    {
        // The original-resolution field advertised by name must follow the monitor on that port.
        let (w, h) = originals
            .get(&state.identity)
            .map_or(state.resolution, |o| o.resolution);
        record.original = (w as _, h as _);
    }
    (record.original.0 as _, record.original.1 as _)
}

pub(super) fn change_resolution(
    display: &Display,
    name: &str,
    original: (i32, i32),
    requested: (i32, i32),
) {
    // Record before applying so a failed native readback still participates in cleanup.
    super::super::set_last_changed_resolution(name, original, requested);
    if let Err(error) = display_scale::set_resolution(display, (requested.0 as _, requested.1 as _))
    {
        throttled_log!(
            Duration::from_secs(60),
            error,
            "Failed to change resolution '{}' to ({},{}): {}",
            name,
            requested.0,
            requested.1,
            error
        );
    }
}

pub(super) fn restore_one(
    current: State,
    original: &OriginalScale,
    enabled: bool,
) -> ResultType<State> {
    if current.resolution == original.resolution
        && (current.percent - original.percent).abs() < 0.000001
    {
        return Ok(current);
    }
    if !enabled || !Config::get_bool_option(keys::OPTION_ALLOW_DISPLAY_SCALING) {
        bail!(Disabled);
    }
    display_scale::restore(vec![target(&current.identity, original)])?
        .into_iter()
        .find(|state| state.identity == current.identity)
        .ok_or_else(|| hbb_common::anyhow::anyhow!(display_scale::STALE))
}

fn target(identity: &str, original: &OriginalScale) -> Target {
    Target {
        identity: identity.to_owned(),
        resolution: original.resolution,
        percent: original.percent,
    }
}

pub(super) fn restore(originals: &HashMap<String, OriginalScale>) {
    if originals.is_empty() {
        return;
    }
    let restore_batch = || {
        display_scale::restore(
            originals
                .iter()
                .map(|(identity, original)| target(identity, original))
                .collect(),
        )
    };
    let result = restore_batch().or_else(|error| {
        log::trace!("Retrying display restoration after compositor error: {error}");
        std::thread::sleep(Duration::from_millis(100));
        restore_batch()
    });
    match &result {
        Ok(restored) if restored.len() < originals.len() => throttled_log!(
            Duration::from_secs(60),
            warn,
            "Skipped {} unavailable display(s) during restoration",
            originals.len() - restored.len()
        ),
        Ok(_) => {}
        Err(error) => throttled_log!(
            Duration::from_secs(60),
            warn,
            "Could not restore original display settings: {error}. Saved settings: {:?}",
            originals
                .iter()
                .map(|(id, o)| (id, &o.display_name, o.resolution, o.percent))
                .collect::<Vec<_>>()
        ),
    }
    let restored = result.as_deref().unwrap_or_default();
    for (id, original) in originals {
        if restored.iter().any(|s| &s.identity == id)
            || !keep_xrandr_fallback(originals, id, &original.display_name, result.is_err())
        {
            super::super::CHANGED_RESOLUTIONS
                .write()
                .unwrap()
                .remove(&original.display_name);
        }
    }
}

fn keep_xrandr_fallback(
    originals: &HashMap<String, OriginalScale>,
    identity: &str,
    name: &str,
    batch_failed: bool,
) -> bool {
    if name.is_empty()
        || crate::platform::current_is_wayland()
        || originals
            .values()
            .filter(|o| o.display_name == name)
            .count()
            != 1
    {
        return false;
    }
    let changed = super::super::CHANGED_RESOLUTIONS
        .read()
        .unwrap()
        .get(name)
        .map(|r| r.changed);
    let Some(changed) = changed else {
        return false;
    };
    match display_scale::x11_connector_matches(name, identity) {
        Ok(matches) => matches,
        Err(error) => {
            log::trace!("Could not confirm the monitor on {name}: {error}");
            // A successful batch can omit an unplugged monitor. Use its connector alone
            // only when the whole native restore failed and RandR still sees our mode.
            if !batch_failed {
                return false;
            }
            match crate::platform::current_resolution(name) {
                Ok(mode) => (mode.width, mode.height) == changed,
                Err(error) => {
                    log::trace!("Could not read the X11 mode on {name}: {error}");
                    false
                }
            }
        }
    }
}
