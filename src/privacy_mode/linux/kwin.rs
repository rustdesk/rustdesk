//! KDE Plasma (KWin 6.6 and later): KWin offers clients no gamma, so every output gets a black
//! overlay surface (`wayland.rs`). A KWin script hides those surfaces from screen casts
//! (`excludeFromCapture`) and keeps every other window under them. The effects that draw their
//! own scene over all windows are unloaded meanwhile.

use super::{wayland, Blackout};
use dbus::{
    blocking::Connection,
    channel::{MatchingReceiver, Sender},
    message::MatchRule,
};
use hbb_common::{bail, log, ResultType};
use std::{
    path::PathBuf,
    sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    },
    time::{Duration, Instant},
};

pub(super) const BUS_NAME: &str = "org.kde.KWin";
const SCRIPT_NAME: &str = "rustdesk-privacy";
const SCRIPTING: &str = "org.kde.kwin.Scripting";
const EFFECTS: &str = "org.kde.kwin.Effects";
const ACK_PATH: &str = "/org/rustdesk/privacy";
const TIMEOUT: Duration = Duration::from_secs(2);
const ACK_TIMEOUT: Duration = Duration::from_secs(3);
/// `Window::excludeFromCapture`.
const MIN_VERSION: (u32, u32) = (6, 6);
/// Overview, Present Windows and the tiles editor draw their own scene over every window, and
/// the task switcher's window highlight fades the other windows out.
const SCENE_EFFECTS: &[&str] = &["overview", "windowview", "tileseditor", "highlightwindow"];

/// DRM capture reads the composed frame, which has the overlay in it.
pub(super) fn is_supported() -> bool {
    if crate::platform::linux::drm_capture_enabled() {
        log::info!("Privacy mode: unavailable on KWin with DRM screen capture");
        return false;
    }
    match version() {
        Ok(version) if version >= MIN_VERSION => true,
        Ok(version) => {
            log::info!(
                "Privacy mode: needs KWin {:?}, found {:?}",
                MIN_VERSION,
                version
            );
            false
        }
        Err(err) => {
            log::warn!("Privacy mode: cannot read the KWin version: {}", err);
            false
        }
    }
}

fn version() -> ResultType<(u32, u32)> {
    let bus = Connection::new_session()?;
    let (info,): (String,) = bus.with_proxy(BUS_NAME, "/KWin", TIMEOUT).method_call(
        BUS_NAME,
        "supportInformation",
        (),
    )?;
    let Some(line) = info
        .lines()
        .find_map(|line| line.trim().strip_prefix("KWin version:"))
    else {
        bail!("no version in the KWin support information");
    };
    let mut parts = line.trim().split('.').map(|part| part.parse::<u32>());
    match (parts.next(), parts.next()) {
        (Some(Ok(major)), Some(Ok(minor))) => Ok((major, minor)),
        _ => bail!("unexpected KWin version {:?}", line),
    }
}

/// After a crash the script has already loaded the effects again (its windows went away); it
/// only needs unloading.
pub(super) fn repair() -> ResultType<()> {
    let bus = Connection::new_session()?;
    if is_script_loaded(&bus)? {
        unload_script(&bus)?;
        log::info!("Privacy mode: unloaded a stale KWin script");
    }
    Ok(())
}

fn is_script_loaded(bus: &Connection) -> ResultType<bool> {
    let (loaded,): (bool,) = bus
        .with_proxy(BUS_NAME, "/Scripting", TIMEOUT)
        .method_call(SCRIPTING, "isScriptLoaded", (SCRIPT_NAME,))?;
    Ok(loaded)
}

/// Unloading is deferred inside KWin, and a script loaded meanwhile under the same name would
/// not run: wait until it is gone.
fn unload_script(bus: &Connection) -> ResultType<()> {
    bus.with_proxy(BUS_NAME, "/Scripting", TIMEOUT)
        .method_call::<(bool,), _, _, _>(SCRIPTING, "unloadScript", (SCRIPT_NAME,))?;
    let deadline = Instant::now() + TIMEOUT;
    while is_script_loaded(bus)? {
        if Instant::now() >= deadline {
            bail!("KWin did not unload the previous privacy script");
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    Ok(())
}

fn effect_call(bus: &Connection, method: &str, effect: &str) -> ResultType<bool> {
    let (result,): (bool,) =
        bus.with_proxy(BUS_NAME, "/Effects", TIMEOUT)
            .method_call(EFFECTS, method, (effect,))?;
    Ok(result)
}

/// `unloadEffect` returns nothing.
fn unload_effect(bus: &Connection, effect: &str) -> ResultType<()> {
    bus.with_proxy(BUS_NAME, "/Effects", TIMEOUT)
        .method_call::<(), _, _, _>(EFFECTS, "unloadEffect", (effect,))?;
    Ok(())
}

pub(super) struct KWin {
    bus: Connection,
    outputs: Option<wayland::Outputs>,
    script: PathBuf,
    unloaded: Vec<&'static str>,
}

impl KWin {
    pub(super) fn start() -> ResultType<Self> {
        if crate::platform::linux::drm_capture_enabled() {
            bail!("Privacy mode does not work with DRM screen capture on KDE Plasma");
        }
        // KWin runs the script as the user: keep it out of shared directories.
        let Some(runtime_dir) = std::env::var_os("XDG_RUNTIME_DIR") else {
            bail!("XDG_RUNTIME_DIR is not set");
        };
        let bus = Connection::new_session()?;
        let script =
            PathBuf::from(runtime_dir).join(format!("{}-{}.js", SCRIPT_NAME, std::process::id()));
        let mut kwin = Self {
            bus,
            outputs: None,
            script,
            unloaded: Vec::new(),
        };
        // The script reloads these when its last overlay goes away, so they are unloaded only
        // once the overlays exist: a crash at any point leaves them loaded again.
        for effect in SCENE_EFFECTS {
            if effect_call(&kwin.bus, "isEffectLoaded", effect)? {
                kwin.unloaded.push(effect);
            }
        }
        let acks = kwin.load_script()?;
        let outputs = wayland::start_overlay()?;
        let expected = outputs.count();
        kwin.outputs = Some(outputs);
        let deadline = Instant::now() + ACK_TIMEOUT;
        while acks.load(Ordering::SeqCst) < expected {
            if Instant::now() >= deadline {
                bail!("KWin did not hide the privacy overlay from screen capture");
            }
            kwin.bus.process(Duration::from_millis(50))?;
        }
        // KWin has read it: the script runs.
        std::fs::remove_file(&kwin.script).ok();
        kwin.unload_effects()?;
        Ok(kwin)
    }

    fn unload_effects(&mut self) -> ResultType<()> {
        for effect in SCENE_EFFECTS {
            if effect_call(&self.bus, "isEffectLoaded", effect)? {
                unload_effect(&self.bus, effect)?;
                if !self.unloaded.contains(effect) {
                    self.unloaded.push(effect);
                }
            }
        }
        Ok(())
    }

    /// Returns the number of overlay windows the script has excluded from capture so far.
    fn load_script(&mut self) -> ResultType<Arc<AtomicUsize>> {
        if is_script_loaded(&self.bus)? {
            unload_script(&self.bus)?;
        }
        let acks = Arc::new(AtomicUsize::new(0));
        let counter = acks.clone();
        self.bus.start_receive(
            MatchRule::new_method_call().with_path(ACK_PATH),
            Box::new(move |msg, bus| {
                if msg.member().as_deref() == Some("Marked")
                    && matches!(msg.read1::<bool>(), Ok(true))
                {
                    counter.fetch_add(1, Ordering::SeqCst);
                }
                bus.send(msg.method_return()).ok();
                true
            }),
        );
        let restore = self
            .unloaded
            .iter()
            .map(|effect| format!("'{}'", effect))
            .collect::<Vec<_>>()
            .join(", ");
        let bus_name = self.bus.unique_name().to_string();
        std::fs::write(
            &self.script,
            script_source(std::process::id(), &bus_name, &restore),
        )?;
        let scripting = self.bus.with_proxy(BUS_NAME, "/Scripting", TIMEOUT);
        let (id,): (i32,) = scripting.method_call(
            SCRIPTING,
            "loadScript",
            (self.script.to_string_lossy().as_ref(), SCRIPT_NAME),
        )?;
        if id < 0 {
            bail!("KWin refused the privacy script");
        }
        // `Script<id>.run` can reach another script: ids are reused, so start them all.
        scripting.method_call::<(), _, _, _>(SCRIPTING, "start", ())?;
        Ok(acks)
    }
}

/// Marks this process's windows (the overlays) and keeps every other window under them, so that
/// task switchers, X11 popups and the like cannot draw over them. When the last overlay is
/// gone, also after a crash, it loads the effects unloaded for privacy mode again.
fn script_source(pid: u32, bus_name: &str, restore: &str) -> String {
    format!(
        r#"const PID = {pid};
const RESTORE = [{restore}];
const ours = [];
function add(window) {{
    if (window.pid === PID) {{
        window.excludeFromCapture = true;
        ours.push(window);
        workspace.windowList().forEach(function (other) {{
            if (other.pid !== PID) workspace.constrain(other, window);
        }});
        callDBus("{bus_name}", "{ACK_PATH}", "org.rustdesk.PrivacyMode", "Marked", window.excludeFromCapture === true);
    }} else {{
        ours.forEach(function (overlay) {{ workspace.constrain(window, overlay); }});
    }}
}}
workspace.windowList().forEach(add);
workspace.windowAdded.connect(add);
workspace.windowRemoved.connect(function (window) {{
    const index = ours.indexOf(window);
    if (index < 0) return;
    ours.splice(index, 1);
    if (ours.length === 0) {{
        RESTORE.forEach(function (effect) {{
            callDBus("{BUS_NAME}", "/Effects", "{EFFECTS}", "loadEffect", effect);
        }});
    }}
}});
"#
    )
}

impl Blackout for KWin {
    fn tick(&mut self) -> ResultType<()> {
        self.bus.process(Duration::ZERO)?;
        if let Some(outputs) = self.outputs.as_mut() {
            outputs.tick()?;
        }
        // System Settings or the script (no overlay left after an output change) may load
        // them again.
        self.unload_effects()
    }
}

impl Drop for KWin {
    fn drop(&mut self) {
        drop(self.outputs.take());
        for effect in &self.unloaded {
            if let Err(err) = effect_call(&self.bus, "loadEffect", effect) {
                hbb_common::throttled_log!(
                    super::LOG_INTERVAL,
                    warn,
                    "Privacy mode: failed to load the {} effect again: {}",
                    effect,
                    err
                );
            }
        }
        if let Err(err) = unload_script(&self.bus) {
            hbb_common::throttled_log!(
                super::LOG_INTERVAL,
                warn,
                "Privacy mode: failed to unload the KWin script: {}",
                err
            );
        }
        std::fs::remove_file(&self.script).ok();
    }
}
