use super::{layout, percent, Display, SnapshotChanged, State, Target, STALE, UNSUPPORTED};
use hbb_common::{allow_err, bail, log, ResultType};
use serde_json::Value;
use std::{
    io::Read,
    process::{Child, Command, Stdio},
    sync::mpsc,
    time::{Duration, Instant},
};

fn stop(child: &mut Child) {
    allow_err!(child.kill());
    allow_err!(child.wait());
}

fn doctor(args: &[&str]) -> ResultType<Vec<u8>> {
    let mut child = Command::new("kscreen-doctor")
        .args(args)
        .env("QT_QPA_PLATFORM", "wayland")
        // Isolate KScreen's backend to avoid Qt Wayland connection teardown crashes.
        .env("KSCREEN_BACKEND_INPROCESS", "0")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()?;
    let Some(stdout) = child.stdout.take() else {
        stop(&mut child);
        bail!(UNSUPPORTED);
    };
    let (send, receive) = mpsc::sync_channel(1);
    let reader = std::thread::Builder::new()
        .name("display-scale-output".into())
        .spawn(move || {
            let mut data = Vec::new();
            let result = stdout
                .take(1024 * 1024)
                .read_to_end(&mut data)
                .map(|_| data);
            let _ = send.send(result); // The receiver is dropped after a timeout.
        });
    if let Err(error) = reader {
        stop(&mut child);
        return Err(error.into());
    }
    let deadline = Instant::now() + Duration::from_secs(4);
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                if !status.success() {
                    bail!("Failed to change display settings: kscreen-doctor ({status})");
                }
                let output =
                    receive.recv_timeout(deadline.saturating_duration_since(Instant::now()))??;
                if output.len() >= 1024 * 1024 {
                    bail!("Display configuration response is too large.");
                }
                return Ok(output);
            }
            Err(error) => {
                stop(&mut child);
                return Err(error.into());
            }
            Ok(None) if Instant::now() >= deadline => {
                stop(&mut child);
                bail!("Display settings timed out. Refresh and try again.");
            }
            Ok(None) => std::thread::sleep(Duration::from_millis(20)),
        }
    }
}

fn output_size(output: &Value) -> Option<(Option<u64>, Option<u64>)> {
    if output["connected"] != true || output["enabled"] == false {
        return None;
    }
    let mode = output["modes"]
        .as_array()?
        .iter()
        .find(|mode| mode["id"] == output["currentModeId"])?;
    let size = (
        mode["size"]["width"].as_u64(),
        mode["size"]["height"].as_u64(),
    );
    Some(
        if matches!(output["rotation"].as_u64(), Some(2 | 8 | 32 | 128)) {
            (size.1, size.0)
        } else {
            size
        },
    )
}

fn matches_capture(output: &Value, display: &Display) -> bool {
    let Some(size) = output_size(output) else {
        return false;
    };
    output["name"]
        .as_str()
        .is_some_and(|name| super::same_connector(&display.name, name))
        || (display.name.is_empty()
            && output["pos"]["x"].as_i64() == Some(display.origin.0 as i64)
            && output["pos"]["y"].as_i64() == Some(display.origin.1 as i64)
            && size == (Some(display.size.0 as u64), Some(display.size.1 as u64)))
}

fn snapshot(data: &Value, display: &Display) -> ResultType<(State, i64)> {
    let Some(outputs) = data["outputs"].as_array() else {
        bail!(UNSUPPORTED);
    };
    let matches: Vec<_> = outputs
        .iter()
        .filter(|output| matches_capture(output, display))
        .collect();
    if matches.len() != 1 {
        bail!(UNSUPPORTED);
    }
    state_for(outputs, matches[0])
}

// Numeric IDs belong to a backend instance. A new doctor process must use an
// unambiguous literal name, without its numeric, UUID or active-output aliases.
fn command_name(outputs: &[Value], id: i64) -> ResultType<&str> {
    let mut matches = outputs
        .iter()
        .filter(|output| output["id"].as_i64() == Some(id));
    let Some(output) = matches.next() else {
        bail!(UNSUPPORTED);
    };
    if matches.next().is_some() {
        bail!(UNSUPPORTED);
    }
    let Some(name) = output["name"].as_str().filter(|name| !name.is_empty()) else {
        bail!(UNSUPPORTED);
    };
    if name.contains('.')
        || name.chars().any(char::is_control)
        || name == "activeOutput"
        || name.trim().parse::<i32>().is_ok()
        || outputs
            .iter()
            .filter(|output| {
                output["name"].as_str() == Some(name) || output["uuid"].as_str() == Some(name)
            })
            .count()
            != 1
    {
        bail!(UNSUPPORTED);
    }
    Ok(name)
}

fn state_for(outputs: &[Value], output: &Value) -> ResultType<(State, i64)> {
    let Some(id) = output["id"].as_i64().filter(|id| *id > 0) else {
        bail!(UNSUPPORTED);
    };
    let name = command_name(outputs, id)?;
    let Some((Some(width), Some(height))) = output_size(output) else {
        bail!(UNSUPPORTED);
    };
    if width == 0 || height == 0 || width > u32::MAX as u64 || height > u32::MAX as u64 {
        bail!(UNSUPPORTED);
    }
    if output["replicationSource"].as_i64().unwrap_or(0) != 0
        || outputs.iter().any(|o| {
            o["replicationSource"].as_i64() == Some(id)
                || (o["id"] != output["id"]
                    && o["connected"] == true
                    && o["enabled"] != false
                    && o["pos"] == output["pos"])
        })
    {
        bail!(UNSUPPORTED);
    }
    let Some(value) = output["scale"].as_f64().and_then(percent) else {
        bail!(UNSUPPORTED);
    };
    // Capture and input coordinates do not support scales below 100%. Keep an
    // existing lower value readable so it can be raised to a supported scale.
    let mut options: Vec<_> = (100..=300).step_by(25).map(f64::from).collect();
    options.push(value);
    options.sort_by(f64::total_cmp);
    options.dedup();
    let mut topology = Vec::new();
    for output in outputs {
        topology.push(
            serde_json::json!([
                output["id"],
                output["name"],
                output["connected"],
                output["enabled"],
                output["pos"],
                output["currentModeId"],
                output["scale"],
                output["rotation"],
                output["replicationSource"],
                output["size"],
                output["sizeMM"],
                output["modes"].as_array().and_then(|modes| modes
                    .iter()
                    .find(|mode| mode["id"] == output["currentModeId"]))
            ])
            .to_string(),
        );
    }
    topology.sort_unstable();
    Ok((
        State {
            identity: super::token(("kde", id, name)),
            resolution: (width as u32, height as u32),
            percent: value,
            custom: Some([100.0, 300.0, 100.0 / 120.0]),
            recommended: None,
            options,
            token: super::token((id, topology)),
        },
        id,
    ))
}

fn logical_size(output: &Value, scale: f64) -> ResultType<(i32, i32)> {
    let Some(mode) = output["modes"]
        .as_array()
        .and_then(|modes| modes.iter().find(|m| m["id"] == output["currentModeId"]))
    else {
        bail!(UNSUPPORTED);
    };
    let (Some(w), Some(h), Some(rotation)) = (
        mode["size"]["width"].as_f64(),
        mode["size"]["height"].as_f64(),
        output["rotation"].as_u64(),
    ) else {
        bail!(UNSUPPORTED);
    };
    if !matches!(rotation, 1 | 2 | 4 | 8 | 16 | 32 | 64 | 128)
        || !scale.is_finite()
        || scale <= 0.0
    {
        bail!(UNSUPPORTED);
    }
    let (w, h) = if matches!(rotation, 2 | 8 | 32 | 128) {
        (h, w)
    } else {
        (w, h)
    };
    let (w, h) = ((w / scale).round(), (h / scale).round());
    if !(1.0..=i32::MAX as f64).contains(&w) || !(1.0..=i32::MAX as f64).contains(&h) {
        bail!(UNSUPPORTED);
    }
    Ok((w as i32, h as i32))
}

fn configuration(data: &Value, targets: &[Target]) -> ResultType<(Vec<String>, Value)> {
    let outputs = data["outputs"].as_array().ok_or(UNSUPPORTED)?;
    let active: Vec<_> = outputs
        .iter()
        .enumerate()
        .filter(|(_, o)| o["connected"] == true && o["enabled"] != false)
        .collect();
    let mut expected = data.clone();
    let mut args = Vec::new();
    let mut changed = Vec::new();
    for target in targets {
        if !target.percent.is_finite() || !(50.0..=500.0).contains(&target.percent) {
            bail!(UNSUPPORTED);
        }
        let matches: Vec<_> = active
            .iter()
            .filter(|(_, o)| {
                o["id"]
                    .as_i64()
                    .zip(o["name"].as_str())
                    .is_some_and(|(id, name)| super::token(("kde", id, name)) == target.identity)
            })
            .collect();
        let [(index, output)] = matches.as_slice() else {
            bail!(STALE);
        };
        if changed.contains(index) {
            bail!(UNSUPPORTED);
        }
        changed.push(*index);
        let (state, id) = state_for(outputs, output)?;
        let name = command_name(outputs, id)?;
        let modes = output["modes"].as_array().ok_or(UNSUPPORTED)?;
        let rotated = matches!(output["rotation"].as_u64(), Some(2 | 8 | 32 | 128));
        let dimensions = if rotated {
            (target.resolution.1, target.resolution.0)
        } else {
            target.resolution
        };
        let matches = |mode: &&Value| {
            mode["size"]["width"].as_u64() == Some(u64::from(dimensions.0))
                && mode["size"]["height"].as_u64() == Some(u64::from(dimensions.1))
        };
        let selected = modes
            .iter()
            .filter(matches)
            .max_by(|a, b| {
                (a["id"] == output["currentModeId"])
                    .cmp(&(b["id"] == output["currentModeId"]))
                    .then_with(|| {
                        a["refreshRate"]
                            .as_f64()
                            .unwrap_or(0.0)
                            .total_cmp(&b["refreshRate"].as_f64().unwrap_or(0.0))
                    })
            })
            .ok_or_else(|| super::unavailable_mode(target.identity.clone()))?;
        if selected["id"] != output["currentModeId"] {
            let mode_id = selected["id"]
                .as_str()
                .filter(|s| !s.is_empty() && !s.contains('.') && !s.chars().any(char::is_control))
                .ok_or(UNSUPPORTED)?;
            args.push(format!("output.{name}.mode.{mode_id}"));
            expected["outputs"][*index]["currentModeId"] = selected["id"].clone();
        }
        // Match KWin's scale quantization before rounding logical dimensions.
        let scale = (target.percent / 100.0 * 120.0).round() / 120.0;
        if (scale * 100.0 - target.percent).abs() >= 0.000001 {
            bail!(UNSUPPORTED);
        }
        if state.percent != target.percent {
            args.push(format!("output.{name}.scale.{scale}"));
        }
        expected["outputs"][*index]["scale"] = Value::from(scale);
    }
    let limit = (
        data["screen"]["maxSize"]["width"].as_i64(),
        data["screen"]["maxSize"]["height"].as_i64(),
    );
    let limit = match limit {
        (Some(w), Some(h)) if w > 0 && h > 0 => (i32::try_from(w)?, i32::try_from(h)?),
        _ => bail!(UNSUPPORTED),
    };
    let mut groups: Vec<Vec<usize>> = Vec::new();
    let mut rects: Vec<layout::Rect> = Vec::new();
    let mut sizes = Vec::new();
    let mut maximum: Vec<(i32, i32)> = Vec::new();
    let mut identities: Vec<String> = Vec::new();
    for &(index, output) in &active {
        let source = output["replicationSource"].as_i64().unwrap_or(0);
        if source != 0 {
            if !active.iter().any(|(_, o)| {
                o["id"].as_i64() == Some(source)
                    && o["replicationSource"].as_i64().unwrap_or(0) == 0
            }) {
                bail!(UNSUPPORTED);
            }
            continue;
        }
        let id = output["id"].as_i64().ok_or(UNSUPPORTED)?;
        let name = command_name(outputs, id)?;
        let x = i32::try_from(output["pos"]["x"].as_i64().ok_or(UNSUPPORTED)?)?;
        let y = i32::try_from(output["pos"]["y"].as_i64().ok_or(UNSUPPORTED)?)?;
        let (width, height) = logical_size(output, output["scale"].as_f64().ok_or(UNSUPPORTED)?)?;
        let after = &expected["outputs"][index];
        let size = logical_size(after, after["scale"].as_f64().ok_or(UNSUPPORTED)?)?;
        let (mut max_width, mut max_height) = (0, 0);
        let mut candidate = output.clone();
        for mode in output["modes"].as_array().ok_or(UNSUPPORTED)? {
            candidate["currentModeId"] = mode["id"].clone();
            // A previously existing scale down to 50% remains restorable after
            // it disappears from the current scale choices.
            let (w, h) = logical_size(&candidate, 0.5)?;
            max_width = max_width.max(w);
            max_height = max_height.max(h);
        }
        if let Some(group) = rects
            .iter()
            .position(|r| (r.x, r.y, r.width, r.height) == (x, y, width, height))
        {
            if sizes[group] != size {
                bail!(UNSUPPORTED);
            }
            groups[group].push(index);
            if name < identities[group].as_str() {
                identities[group] = name.to_owned();
            }
            maximum[group].0 = maximum[group].0.max(max_width);
            maximum[group].1 = maximum[group].1.max(max_height);
        } else {
            groups.push(vec![index]);
            rects.push(layout::Rect {
                x,
                y,
                width,
                height,
            });
            sizes.push(size);
            maximum.push((max_width, max_height));
            identities.push(name.to_owned());
        }
    }
    let next = layout::plan(&rects, &sizes, &maximum, limit, &identities)?;
    for ((group, before), after) in groups.iter().zip(&rects).zip(next) {
        for &index in group {
            if (before.x, before.y) != (after.x, after.y) {
                let id = outputs[index]["id"].as_i64().ok_or(UNSUPPORTED)?;
                let name = command_name(outputs, id)?;
                args.push(format!("output.{name}.position.{},{}", after.x, after.y));
            }
            expected["outputs"][index]["pos"]["x"] = Value::from(after.x);
            expected["outputs"][index]["pos"]["y"] = Value::from(after.y);
        }
    }
    for &(index, output) in &active {
        if let Some(source) = output["replicationSource"].as_i64().filter(|s| *s != 0) {
            let (source_index, _) = active
                .iter()
                .find(|(_, o)| o["id"].as_i64() == Some(source))
                .ok_or(UNSUPPORTED)?;
            expected["outputs"][index]["pos"] = expected["outputs"][*source_index]["pos"].clone();
        }
    }
    Ok((args, expected))
}

fn applied(data: &Value, expected: &Value) -> bool {
    let (Some(actual), Some(expected)) =
        (data["outputs"].as_array(), expected["outputs"].as_array())
    else {
        return false;
    };
    let enabled = |o: &&Value| o["connected"] == true && o["enabled"] != false;
    actual.iter().filter(enabled).count() == expected.iter().filter(enabled).count()
        && expected.iter().filter(enabled).all(|before| {
            actual.iter().filter(enabled).any(|after| {
                [
                    "id",
                    "name",
                    "currentModeId",
                    "pos",
                    "rotation",
                    "replicationSource",
                ]
                .iter()
                .all(|key| before[*key] == after[*key])
                    && ["primary", "priority"].iter().all(|key| {
                        before
                            .get(*key)
                            .map_or(true, |v| after.get(*key) == Some(v))
                    })
                    && output_size(before) == output_size(after)
                    && before["scale"]
                        .as_f64()
                        .zip(after["scale"].as_f64())
                        .is_some_and(|(a, b)| (a - b).abs() < 0.000001)
            })
        })
}

fn commit(before: &Value, targets: &[Target]) -> ResultType<Vec<State>> {
    let (args, expected) = configuration(before, targets)?;
    if !args.is_empty() {
        doctor(&args.iter().map(String::as_str).collect::<Vec<_>>())?;
    }
    let deadline = Instant::now() + Duration::from_secs(2);
    loop {
        let after: Value = serde_json::from_slice(&doctor(&["--json"])?)?;
        if applied(&after, &expected) {
            let outputs = after["outputs"].as_array().ok_or(UNSUPPORTED)?;
            return targets
                .iter()
                .map(|target| {
                    let output =
                        outputs
                            .iter()
                            .find(|o| {
                                o["id"].as_i64().zip(o["name"].as_str()).is_some_and(
                                    |(id, name)| super::token(("kde", id, name)) == target.identity,
                                )
                            })
                            .ok_or_else(|| hbb_common::anyhow::anyhow!(STALE))?;
                    Ok(state_for(outputs, output)?.0)
                })
                .collect();
        }
        if Instant::now() >= deadline {
            bail!("Display settings timed out. Refresh and try again.");
        }
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn connected_targets(data: &Value, mut targets: Vec<Target>) -> ResultType<Vec<Target>> {
    let outputs = data["outputs"].as_array().ok_or(UNSUPPORTED)?;
    targets.retain(|target| {
        outputs.iter().any(|o| {
            o["connected"] == true
                && o["enabled"] != false
                && o["id"]
                    .as_i64()
                    .zip(o["name"].as_str())
                    .is_some_and(|(id, name)| super::token(("kde", id, name)) == target.identity)
        })
    });
    Ok(targets)
}

pub fn restore(targets: Vec<Target>) -> ResultType<super::RestoreOutcome> {
    super::restore_connected(
        targets,
        || Ok(serde_json::from_slice(&doctor(&["--json"])?)?),
        connected_targets,
        commit,
    )
}

pub fn set_resolution(display: &Display, resolution: (u32, u32)) -> ResultType<State> {
    let before = serde_json::from_slice(&doctor(&["--json"])?)?;
    let state = snapshot(&before, display)?.0;
    if state.resolution == resolution {
        return Ok(state);
    }
    commit(
        &before,
        &[Target {
            identity: state.identity,
            resolution,
            percent: state.percent,
        }],
    )?
    .into_iter()
    .next()
    .ok_or_else(|| UNSUPPORTED.into())
}

pub fn read(display: &Display) -> ResultType<State> {
    Ok(snapshot(&serde_json::from_slice(&doctor(&["--json"])?)?, display)?.0)
}

fn confirmed(data: &Value, display: Option<&Display>, identity: &str) -> ResultType<State> {
    let Some(outputs) = data["outputs"].as_array() else {
        bail!(UNSUPPORTED);
    };
    let mut targets = outputs.iter().filter(|output| {
        output["connected"] == true
            && output["enabled"] != false
            && output["id"]
                .as_i64()
                .zip(output["name"].as_str())
                .is_some_and(|(id, name)| super::token(("kde", id, name)) == identity)
    });
    let Some(target) = targets.next() else {
        bail!(STALE);
    };
    if targets.next().is_some() {
        bail!(UNSUPPORTED);
    }
    // Confirm capability on this snapshot before classifying capture mapping lag.
    let (state, _) = state_for(outputs, target)?;
    let Some(display) = display else {
        bail!(SnapshotChanged);
    };
    let mut captured = outputs
        .iter()
        .filter(|output| matches_capture(output, display));
    let selected = captured.next();
    if captured.next().is_some() {
        bail!(UNSUPPORTED);
    }
    match selected {
        Some(output) if output["id"] == target["id"] && output["name"] == target["name"] => {
            Ok(state)
        }
        None if display.name.is_empty() => bail!(SnapshotChanged),
        _ => bail!(STALE),
    }
}

pub fn read_confirmed(display: Option<&Display>, identity: &str) -> ResultType<State> {
    confirmed(
        &serde_json::from_slice(&doctor(&["--json"])?)?,
        display,
        identity,
    )
}

pub fn apply(display: &Display, percent: f64, expected: &str) -> ResultType<State> {
    let data = serde_json::from_slice(&doctor(&["--json"])?)?;
    let (state, _) = snapshot(&data, display)?;
    super::validate(&state, percent, expected)?;
    if state.percent == percent {
        return Ok(state);
    }
    commit(
        &data,
        &[Target {
            identity: state.identity.clone(),
            resolution: state.resolution,
            percent,
        }],
    )?;
    Ok(state)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn arguments(data: &Value, id: i64, percent: f64) -> ResultType<Vec<String>> {
        let outputs = data["outputs"].as_array().ok_or(UNSUPPORTED)?;
        let output = outputs
            .iter()
            .find(|o| o["id"].as_i64() == Some(id))
            .ok_or_else(|| hbb_common::anyhow::anyhow!(STALE))?;
        let state = state_for(outputs, output)?.0;
        Ok(configuration(
            data,
            &[Target {
                identity: state.identity,
                resolution: state.resolution,
                percent,
            }],
        )?
        .0)
    }

    fn output(id: u32, x: i32) -> Value {
        json!({"id": id, "name": format!("DP-{id}"), "connected": true, "enabled": true,
            "pos": {"x": x, "y": 0}, "scale": 1.5, "rotation": 1, "replicationSource": 0,
            "currentModeId": "mode", "modes": [{"id": "mode", "size": {"width": 3840, "height": 2160}}]})
    }

    #[test]
    fn restores_the_remaining_output_after_unplug() {
        let mut data = json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output(1, 0), output(2, 2560)]});
        let outputs = data["outputs"].as_array().unwrap();
        let targets = outputs
            .iter()
            .map(|output| {
                let state = state_for(outputs, output).unwrap().0;
                Target {
                    identity: state.identity,
                    resolution: state.resolution,
                    percent: 100.0,
                }
            })
            .collect();
        data["outputs"][1]["connected"] = json!(false);
        let targets = connected_targets(&data, targets).unwrap();
        let (args, _) = configuration(&data, &targets).unwrap();
        assert_eq!(args, ["output.DP-1.scale.1"]);
    }

    #[test]
    fn restores_the_other_output_when_a_saved_mode_is_unavailable() {
        let data = json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output(1, 0), output(2, 2560)]});
        let outputs = data["outputs"].as_array().unwrap();
        let mut targets: Vec<_> = outputs
            .iter()
            .map(|output| {
                let state = state_for(outputs, output).unwrap().0;
                Target {
                    identity: state.identity,
                    resolution: state.resolution,
                    percent: 100.0,
                }
            })
            .collect();
        targets[0].resolution = (1920, 1080);
        let unsupported = targets[0].identity.clone();
        let outcome = super::super::restore_connected(
            targets,
            || Ok(data.clone()),
            connected_targets,
            |before, targets| {
                let (args, after) = configuration(before, targets)?;
                assert_eq!(args, ["output.DP-2.scale.1"]);
                let outputs = after["outputs"].as_array().unwrap();
                Ok(vec![state_for(outputs, &outputs[1])?.0])
            },
        )
        .unwrap();
        assert_eq!(outcome.restored[0].percent, 100.0);
        assert_eq!(outcome.unsupported, [unsupported]);
    }

    #[test]
    fn lower_current_scales_can_recover_without_allowing_new_sub_one_scales() {
        let display = Display {
            name: "DP-1".into(),
            origin: (0, 0),
            size: (3840, 2160),
        };
        let mut data = json!({"outputs": [output(1, 0)]});
        data["outputs"][0]["scale"] = json!(0.75);
        let (before, _) = snapshot(&data, &display).unwrap();
        assert_eq!(before.percent, 75.0);
        assert!(before.options.contains(&75.0));
        assert!(before.options.iter().all(|p| *p >= 100.0 || *p == 75.0));
        assert!(super::super::validate(&before, 99.16666666666667, &before.token).is_err());
        assert!(super::super::validate(&before, 100.0, &before.token).is_ok());
        assert!(super::super::validate(&before, 151.0 / 120.0 * 100.0, &before.token).is_ok());

        data["outputs"][0]["scale"] = json!(1.0);
        let (after, _) = snapshot(&data, &display).unwrap();
        assert!(after.options.iter().all(|p| *p >= 100.0));
        assert!(super::super::validate(&after, 75.0, &after.token).is_err());
    }

    #[test]
    fn maps_physical_mode_and_detects_reordered_topology_without_false_staleness() {
        let display = Display {
            name: String::new(),
            origin: (2560, 0),
            size: (3840, 2160),
        };
        let a = output(1, 0);
        let b = output(2, 2560);
        let (before, id) = snapshot(&json!({"outputs": [a, b]}), &display).unwrap();
        assert_eq!(id, 2);
        assert_eq!(before.percent, 150.0);
        assert!(before.options.contains(&125.0));
        assert_eq!(before.recommended, None);
        let mut other = output(1, 0);
        let b = output(2, 2560);
        assert_eq!(
            before.token,
            snapshot(&json!({"outputs": [b, other]}), &display)
                .unwrap()
                .0
                .token
        );
        other["scale"] = json!(2.0);
        assert_ne!(
            before.token,
            snapshot(&json!({"outputs": [b, other]}), &display)
                .unwrap()
                .0
                .token
        );
    }

    #[test]
    fn rejects_ambiguous_capture_and_replication() {
        let mut display = Display {
            name: String::new(),
            origin: (0, 0),
            size: (3840, 2160),
        };
        let identity = snapshot(&json!({"outputs": [output(1, 0)]}), &display)
            .unwrap()
            .0
            .identity;
        assert!(snapshot(&json!({"outputs": [output(1, 0), output(2, 0)]}), &display).is_err());
        let mut mirror = output(2, 2560);
        mirror["replicationSource"] = json!(1);
        assert!(snapshot(&json!({"outputs": [output(1, 0), mirror]}), &display).is_err());
        display.origin = (-1, 0);
        for data in [
            json!({"outputs": [output(1, 0), output(2, 0)]}),
            json!({"outputs": [output(1, 0), mirror]}),
        ] {
            for capture in [Some(&display), None] {
                assert!(confirmed(&data, capture, &identity)
                    .unwrap_err()
                    .is::<crate::platform::display_scale::Unsupported>());
            }
        }
        display.origin = (0, 0);

        let mut data = json!({"outputs": [output(1, 0), output(2, 0), output(3, 2560)]});
        display.name = "DP-1".into();
        assert!(snapshot(&data, &display)
            .unwrap_err()
            .is::<crate::platform::display_scale::Unsupported>());
        for key in ["enabled", "connected"] {
            data["outputs"][1][key] = json!(false);
            assert!(snapshot(&data, &display).is_ok());
            data["outputs"][1][key] = json!(true);
        }
        display.name = "DP-3".into();
        assert!(snapshot(&data, &display).is_ok());
    }

    #[test]
    fn capture_identity_survives_an_adjacent_monitor_scale_change() {
        let display = Display {
            name: String::new(),
            origin: (2560, 0),
            size: (3840, 2160),
        };
        let captured = base::platform::linux::WaylandDisplayInfo {
            name: "DP-2".into(),
            x: 2560,
            y: 0,
            width: 3840,
            height: 2160,
            logical_size: Some((2560, 1440)),
            refresh_rate: 60,
            transform: 0,
        };
        let mut first = output(1, 0);
        first["scale"] = json!(2.0);
        let current = json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [first, output(2, 1920)]});
        assert!(snapshot(&current, &display).is_err());
        let resolved = super::super::captured_display(&display, &[captured])
            .unwrap()
            .unwrap();
        let (state, id) = snapshot(&current, &resolved).unwrap();
        assert_eq!(id, 2);
        assert_eq!(state.percent, 150.0);
        assert_eq!(
            arguments(&current, id, 200.0).unwrap(),
            ["output.DP-2.scale.2"]
        );
    }

    #[test]
    fn scale_and_adjacent_positions_are_applied_as_one_configuration() {
        let args = arguments(
            &json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output(1, 0), output(2, 2560)]}),
            1,
            200.0,
        )
        .unwrap();
        assert_eq!(args, ["output.DP-1.scale.2", "output.DP-2.position.1920,0"]);
        let mut renumbered = json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output(1, 0), output(2, 2560)]});
        renumbered["outputs"][0]["id"] = json!(41);
        renumbered["outputs"][1]["id"] = json!(7);
        assert_eq!(arguments(&renumbered, 41, 200.0).unwrap(), args);

        for name in [
            "", "DP.1", "1", "+1", "001", " 1 ", "activeOutput", "DP-\0", "DP-\n",
        ] {
            for index in [0, 1] {
                let mut data = json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output(1, 0), output(2, 2560)]});
                data["outputs"][index]["name"] = json!(name);
                assert!(arguments(&data, 1, 200.0).is_err());
            }
        }
        for field in ["id", "name", "uuid"] {
            let mut data = json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output(1, 0), output(2, 2560), output(3, 5120)]});
            data["outputs"][2]["enabled"] = json!(false);
            data["outputs"][2][field] = if field == "id" {
                json!(1)
            } else {
                json!("DP-1")
            };
            assert!(arguments(&data, 1, 200.0).is_err());
            assert!(state_for(data["outputs"].as_array().unwrap(), &data["outputs"][0]).is_err());
        }
        let args = arguments(
            &json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output(1, 0), output(2, 2560)]}),
            2,
            200.0,
        )
        .unwrap();
        assert_eq!(args, ["output.DP-2.scale.2"]);

        let mut below = output(3, 0);
        below["pos"]["y"] = json!(1440);
        below["modes"][0]["size"]["width"] = json!(7680);
        let mut replica = below.clone();
        replica["id"] = json!(4);
        replica["name"] = json!("DP-4");
        replica["replicationSource"] = json!(3);
        let mut data = json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output(1, 0), output(2, 2560), below, replica]});
        assert_eq!(
            arguments(&data, 1, 200.0).unwrap(),
            ["output.DP-1.scale.2", "output.DP-2.position.1920,0"]
        );
        data["outputs"][1]["currentModeId"] = json!("missing");
        assert!(arguments(&data, 1, 200.0).is_err());

        let mut data = json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output(1, 0), output(2, 2560), output(3, 2560)]});
        assert_eq!(
            arguments(&data, 1, 200.0).unwrap(),
            [
                "output.DP-1.scale.2",
                "output.DP-2.position.1920,0",
                "output.DP-3.position.1920,0"
            ]
        );
        assert!(arguments(&data, 2, 200.0).is_err());
        data["outputs"][0]["pos"]["x"] = json!(2560);
        data["outputs"][1]["pos"]["x"] = json!(0);
        data["outputs"][2]["pos"]["x"] = json!(0);
        assert_eq!(arguments(&data, 1, 200.0).unwrap(), ["output.DP-1.scale.2"]);
        data["outputs"][2]["pos"]["x"] = json!(1);
        assert!(arguments(&data, 1, 200.0).is_err());

        let mut target = output(1, 0);
        target["modes"][0]["size"] = json!({"width": 1922, "height": 1080});
        target["scale"] = json!(1.0);
        assert_eq!(
            arguments(
                &json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [target, output(2, 1922)]}),
                1,
                160.0 * (100.0 / 120.0)
            )
            .unwrap(),
            [
                "output.DP-1.scale.1.3333333333333333",
                "output.DP-2.position.1442,0"
            ]
        );
        let mut data = json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output(1,0), output(2,2560)]});
        data["outputs"][0]["modes"]
            .as_array_mut()
            .unwrap()
            .push(json!({"id":"small", "size":{"width":1280,"height":720}}));
        let target = Target {
            identity: super::super::token(("kde", 1i64, "DP-1")),
            resolution: (1280, 720),
            percent: 75.0,
        };
        let (args, expected) = configuration(&data, &[target]).unwrap();
        assert_eq!(
            &args[..2],
            ["output.DP-1.mode.small", "output.DP-1.scale.0.75"]
        );
        assert_eq!(expected["outputs"][1]["scale"], data["outputs"][1]["scale"]);
        assert!(applied(&expected, &expected));
        let mut partial = expected.clone();
        partial["outputs"][1]["scale"] = json!(2.0);
        assert!(!applied(&partial, &expected));
        data["screen"]["maxSize"] = json!({"width": 4000, "height": 4000});
        assert!(arguments(&data, 1, 200.0).is_err());
        data.as_object_mut().unwrap().remove("screen");
        assert!(arguments(&data, 1, 200.0).is_err());
    }

    #[test]
    fn native_identity_survives_mode_changes_but_not_output_replacement() {
        let display = Display {
            name: "DP-1".into(),
            origin: (0, 0),
            size: (3840, 2160),
        };
        let mut output = output(1, 0);
        let before = snapshot(&json!({"outputs": [output.clone()]}), &display)
            .unwrap()
            .0;
        assert_eq!(before.resolution, (3840, 2160));
        output["modes"][0]["size"] = json!({"width": 2560, "height": 1440});
        let resized = snapshot(&json!({"outputs": [output.clone()]}), &display)
            .unwrap()
            .0;
        assert_ne!(before.token, resized.token);
        output["modes"][0]["refreshRate"] = json!(120);
        let refreshed = snapshot(&json!({"outputs": [output.clone()]}), &display)
            .unwrap()
            .0;
        assert_ne!(resized.token, refreshed.token);
        output["scale"] = json!(2.0);
        for rotation in [2, 32, 128] {
            output["rotation"] = json!(rotation);
            let after = snapshot(&json!({"outputs": [output.clone()]}), &display)
                .unwrap()
                .0;
            assert_eq!(after.identity, before.identity);
            assert_eq!(after.resolution, (1440, 2560));
            for (x, y) in [(1440, 0), (0, 2560)] {
                let mut adjacent = output.clone();
                adjacent["id"] = json!(2);
                adjacent["name"] = json!("DP-2");
                adjacent["pos"] = json!({"x": x / 2, "y": y / 2});
                let args =
                    arguments(&json!({"screen": {"maxSize": {"width": 64000, "height": 64000}}, "outputs": [output.clone(), adjacent]}), 1, 100.0).unwrap();
                assert_eq!(
                    args,
                    ["output.DP-1.scale.1", &format!("output.DP-2.position.{x},{y}")]
                );
            }
        }
        let mut capture = Display {
            name: String::new(),
            origin: display.origin,
            size: display.size,
        };
        let mut other = output.clone();
        other["id"] = json!(2);
        other["name"] = json!("DP-2");
        other["pos"]["x"] = json!(1920);
        let mut data = json!({"outputs": [output.clone(), other]});
        for capture in [Some(&capture), None] {
            assert!(confirmed(&data, capture, &before.identity)
                .unwrap_err()
                .is::<SnapshotChanged>());
        }
        capture.size = (1440, 2560);
        assert!(confirmed(&data, Some(&capture), &before.identity).is_ok());
        for name in ["", "missing"] {
            capture.name = name.into();
            capture.origin = (1920, 0);
            assert_eq!(
                confirmed(&data, Some(&capture), &before.identity)
                    .unwrap_err()
                    .to_string(),
                STALE
            );
        }
        for key in ["connected", "enabled"] {
            data["outputs"][0][key] = json!(false);
            for capture in [Some(&display), None] {
                assert_eq!(
                    confirmed(&data, capture, &before.identity)
                        .unwrap_err()
                        .to_string(),
                    STALE
                );
            }
            data["outputs"][0][key] = json!(true);
        }
        output["id"] = json!(42);
        assert_ne!(
            snapshot(&json!({"outputs": [output.clone()]}), &display)
                .unwrap()
                .0
                .identity,
            before.identity
        );
        for capture in [Some(&display), None] {
            assert_eq!(
                confirmed(&json!({"outputs": [output]}), capture, &before.identity)
                    .unwrap_err()
                    .to_string(),
                STALE
            );
        }
    }
}
