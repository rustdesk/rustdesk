use super::{Disabled, OriginalScale};
use crate::platform::display_scale::{self, Display, RestoreOutcome, State, Target};
use base::config::keys;
use hbb_common::{bail, config::Config, log, throttled_log, ResultType};
use std::{collections::HashMap, time::Duration};

pub(super) fn original_resolution(
    originals: &HashMap<String, OriginalScale>,
    state: &State,
    name: &str,
    recorded: (u32, u32),
) -> (u32, u32) {
    // PipeWire names are empty, so the legacy record is not per monitor.
    if name.is_empty() {
        return state.resolution;
    }
    if !originals
        .iter()
        .any(|(id, o)| id != &state.identity && o.display_name == name)
    {
        return recorded;
    }
    // The X11 connector is shared by different monitor identities over this session.
    let saved = originals
        .get(&state.identity)
        .map_or(state.resolution, |o| o.resolution);
    if let Some(record) = super::super::CHANGED_RESOLUTIONS
        .write()
        .unwrap()
        .get_mut(name)
    {
        record.original = (saved.0 as _, saved.1 as _);
        record.changed = (state.resolution.0 as _, state.resolution.1 as _);
    }
    saved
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
        .restored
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
        Ok(outcome) if outcome.restored.len() < originals.len() => throttled_log!(
            Duration::from_secs(60),
            warn,
            "Skipped {} unavailable display(s) during restoration",
            originals.len() - outcome.restored.len()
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
    for (id, original) in originals {
        if xrandr_fallback_name(originals, id, &result)
            .is_some_and(|connector| xrandr_target_matches(connector, id))
        {
            continue;
        }
        super::super::CHANGED_RESOLUTIONS
            .write()
            .unwrap()
            .remove(&original.display_name);
    }
}

fn xrandr_fallback_name<'a>(
    originals: &'a HashMap<String, OriginalScale>,
    identity: &str,
    result: &ResultType<RestoreOutcome>,
) -> Option<&'a str> {
    let name = &originals.get(identity)?.display_name;
    if name.is_empty()
        || result
            .as_ref()
            .is_ok_and(|r| !r.unsupported.iter().any(|id| id == identity))
        || originals
            .values()
            .filter(|o| &o.display_name == name)
            .count()
            != 1
    {
        return None;
    }
    Some(name)
}

fn xrandr_target_matches(name: &str, identity: &str) -> bool {
    let changed = super::super::CHANGED_RESOLUTIONS
        .read()
        .unwrap()
        .get(name)
        .map(|r| r.changed);
    let Some(changed) = changed else {
        return false;
    };
    if crate::platform::current_is_wayland() {
        return false;
    }
    match display_scale::x11_connector_matches(name, identity) {
        Ok(matches) => matches,
        Err(error) => {
            // Without Mutter, xrandr can still confirm the last mode set on this connector.
            log::trace!("Could not confirm the monitor on {name}: {error}");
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn failed_batch_offers_the_named_output_for_resolution_fallback() {
        let originals = HashMap::from([(
            "monitor".into(),
            OriginalScale {
                display_name: "DP-1".into(),
                resolution: (1920, 1080),
                percent: 100.0,
            },
        )]);
        assert_eq!(
            xrandr_fallback_name(
                &originals,
                "monitor",
                &Err(display_scale::UNSUPPORTED.into())
            ),
            Some("DP-1")
        );
        assert_eq!(
            xrandr_fallback_name(&originals, "monitor", &Ok(RestoreOutcome::default())),
            None
        );
    }
}
