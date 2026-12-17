use crate::{log, Backend, Res};
use dbus::{
    blocking::Connection as DBus,
    channel::{MatchingReceiver, Sender},
    message::MatchRule,
};
use std::{
    fs::File,
    os::fd::{AsFd, FromRawFd},
    sync::{
        atomic::{AtomicU32, Ordering},
        Arc,
    },
    time::{Duration, Instant},
};
use wayland_client::{
    delegate_noop,
    globals::{registry_queue_init, GlobalListContents},
    protocol::{wl_buffer, wl_compositor, wl_output, wl_region, wl_registry, wl_shm, wl_shm_pool, wl_surface},
    Connection, Dispatch, EventQueue, QueueHandle,
};
use wayland_protocols::wp::viewporter::client::{wp_viewport, wp_viewporter};
use wayland_protocols_wlr::{
    gamma_control::v1::client::{zwlr_gamma_control_manager_v1 as gmgr, zwlr_gamma_control_v1 as gctl},
    layer_shell::v1::client::{zwlr_layer_shell_v1 as lshell, zwlr_layer_surface_v1 as lsurf},
};

const SCRIPT_NAME: &str = "rustdesk-privacy";

pub enum Kind {
    Gamma,
    Overlay { script: bool },
}

struct Out {
    global: u32,
    output: wl_output::WlOutput,
    name: String,
    gamma: Option<gctl::ZwlrGammaControlV1>,
    gamma_set: bool,
    layer: Option<(wl_surface::WlSurface, lsurf::ZwlrLayerSurfaceV1, wp_viewport::WpViewport)>,
    configured: bool,
}

struct State {
    gamma_kind: bool,
    outputs: Vec<Out>,
    errors: Vec<String>,
    compositor: Option<wl_compositor::WlCompositor>,
    shm: Option<wl_shm::WlShm>,
    buffer: Option<wl_buffer::WlBuffer>,
    gamma_mgr: Option<gmgr::ZwlrGammaControlManagerV1>,
    layer_shell: Option<lshell::ZwlrLayerShellV1>,
    viewporter: Option<wp_viewporter::WpViewporter>,
}

fn memfd(len: usize) -> std::io::Result<File> {
    let fd = unsafe { libc::memfd_create(b"rustdesk-privacy\0".as_ptr() as _, libc::MFD_CLOEXEC) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error());
    }
    let f = unsafe { File::from_raw_fd(fd) };
    f.set_len(len as u64)?;
    Ok(f)
}

impl State {
    fn add_output(&mut self, registry: &wl_registry::WlRegistry, qh: &QueueHandle<State>, global: u32, version: u32) {
        let output = registry.bind::<wl_output::WlOutput, _, _>(global, version.min(4), qh, global);
        self.outputs.push(Out {
            global,
            output,
            name: String::new(),
            gamma: None,
            gamma_set: false,
            layer: None,
            configured: false,
        });
        let idx = self.outputs.len() - 1;
        self.setup(idx, qh);
    }

    fn setup(&mut self, idx: usize, qh: &QueueHandle<State>) {
        let global = self.outputs[idx].global;
        if self.gamma_kind {
            if let Some(m) = &self.gamma_mgr {
                let g = m.get_gamma_control(&self.outputs[idx].output, qh, global);
                self.outputs[idx].gamma = Some(g);
            }
            return;
        }
        let (Some(comp), Some(ls), Some(vp)) = (&self.compositor, &self.layer_shell, &self.viewporter) else {
            self.errors.push("missing compositor/layer-shell/viewporter".into());
            return;
        };
        let surface = comp.create_surface(qh, ());
        let region = comp.create_region(qh, ());
        surface.set_input_region(Some(&region));
        region.destroy();
        let viewport = vp.get_viewport(&surface, qh, ());
        let layer = ls.get_layer_surface(
            &surface,
            Some(&self.outputs[idx].output),
            lshell::Layer::Overlay,
            "rustdesk-privacy".into(),
            qh,
            global,
        );
        layer.set_anchor(lsurf::Anchor::Top | lsurf::Anchor::Bottom | lsurf::Anchor::Left | lsurf::Anchor::Right);
        layer.set_exclusive_zone(-1);
        layer.set_keyboard_interactivity(lsurf::KeyboardInteractivity::None);
        layer.set_size(0, 0);
        surface.commit();
        self.outputs[idx].layer = Some((surface, layer, viewport));
    }
}

pub struct Wl {
    _conn: Connection,
    queue: EventQueue<State>,
    state: State,
    script: Option<(DBus, Arc<AtomicU32>)>,
}

impl Wl {
    pub fn new(kind: Kind) -> Res<Self> {
        let conn = Connection::connect_to_env()?;
        let (globals, queue) = registry_queue_init::<State>(&conn)?;
        let qh = queue.handle();
        let (gamma_kind, script) = match kind {
            Kind::Gamma => (true, false),
            Kind::Overlay { script } => (false, script),
        };
        let names: Vec<String> = globals.contents().clone_list().iter().map(|g| format!("{}v{}", g.interface, g.version)).collect();
        log(&format!("globals: {}", names.join(" ")));
        let mut state = State {
            gamma_kind,
            outputs: Vec::new(),
            errors: Vec::new(),
            compositor: globals.bind(&qh, 4..=6, ()).ok(),
            shm: globals.bind(&qh, 1..=1, ()).ok(),
            buffer: None,
            gamma_mgr: globals.bind(&qh, 1..=1, ()).ok(),
            layer_shell: globals.bind(&qh, 1..=4, ()).ok(),
            viewporter: globals.bind(&qh, 1..=1, ()).ok(),
        };
        if gamma_kind && state.gamma_mgr.is_none() {
            return Err("no zwlr_gamma_control_manager_v1".into());
        }
        if !gamma_kind {
            let shm = state.shm.as_ref().ok_or("no wl_shm")?;
            let f = memfd(4)?;
            let pool = shm.create_pool(f.as_fd(), 4, &qh, ());
            state.buffer = Some(pool.create_buffer(0, 1, 1, 4, wl_shm::Format::Xrgb8888, &qh, ()));
            pool.destroy();
        }
        let mut wl = Self {
            _conn: conn,
            queue,
            state,
            script: None,
        };
        if script {
            kwin_info();
            wl.script = Some(load_script(std::process::id())?);
        }
        for g in globals.contents().clone_list() {
            if g.interface == "wl_output" {
                wl.state.add_output(globals.registry(), &qh, g.name, g.version);
            }
        }
        Ok(wl)
    }
}

impl Backend for Wl {
    fn blackout(&mut self) -> Res<()> {
        for _ in 0..20 {
            self.queue.roundtrip(&mut self.state)?;
            if !self.state.errors.is_empty() {
                return Err(self.state.errors.join("; ").into());
            }
            let done = self.state.outputs.iter().all(|o| if self.state.gamma_kind { o.gamma_set } else { o.configured });
            if done {
                for o in &self.state.outputs {
                    log(&format!("output {} ({}) covered", o.name, o.global));
                }
                if let Some((c, acks)) = &self.script {
                    let want = self.state.outputs.len() as u32;
                    let t = Instant::now();
                    while acks.load(Ordering::SeqCst) < want && t.elapsed() < Duration::from_secs(3) {
                        c.process(Duration::from_millis(50))?;
                    }
                    log(&format!("KWIN_ACK {}/{} in {:?}", acks.load(Ordering::SeqCst), want, t.elapsed()));
                }
                return Ok(());
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        Err("timeout waiting for outputs".into())
    }

    fn tick(&mut self) -> Res<()> {
        if let Some((c, _)) = &self.script {
            c.process(Duration::ZERO)?;
        }
        self.queue.roundtrip(&mut self.state)?;
        if !self.state.errors.is_empty() {
            let e = self.state.errors.join("; ");
            self.state.errors.clear();
            return Err(e.into());
        }
        Ok(())
    }

    fn restore(&mut self) -> Res<()> {
        for o in self.state.outputs.drain(..) {
            if let Some(g) = o.gamma {
                g.destroy();
            }
            if let Some((s, l, v)) = o.layer {
                l.destroy();
                v.destroy();
                s.destroy();
            }
        }
        self.queue.roundtrip(&mut self.state)?;
        if self.script.take().is_some() {
            unload_script()?;
        }
        Ok(())
    }
}

fn kwin_info() {
    let r: Res<String> = (|| {
        let c = DBus::new_session()?;
        let (s,): (String,) = c
            .with_proxy("org.kde.KWin", "/KWin", Duration::from_secs(3))
            .method_call("org.kde.KWin", "supportInformation", ())?;
        Ok(s)
    })();
    match r {
        Ok(s) => {
            for l in s.lines().filter(|l| l.contains("ersion")).take(4) {
                log(&format!("kwin: {}", l));
            }
        }
        Err(e) => log(&format!("kwin supportInformation failed: {}", e)),
    }
}

fn load_script(pid: u32) -> Res<(DBus, Arc<AtomicU32>)> {
    let c = DBus::new_session()?;
    let me = c.unique_name().to_string();
    let acks = Arc::new(AtomicU32::new(0));
    let a = acks.clone();
    c.start_receive(
        MatchRule::new_method_call().with_path("/org/rustdesk/privacy"),
        Box::new(move |msg, conn| {
            if msg.member().as_deref() == Some("Marked") {
                let n = a.fetch_add(1, Ordering::SeqCst) + 1;
                log(&format!("KWIN_ACK_RECV #{}", n));
            }
            let _ = conn.send(msg.method_return());
            true
        }),
    );
    let js = format!(
        "const PID = {};\n\
         function mark(w) {{ if (w.pid === PID) {{ w.excludeFromCapture = true; print('rustdesk-privacy marked ' + w.resourceClass + ' layer=' + w.layer); callDBus('{}', '/org/rustdesk/privacy', 'org.rustdesk.PrivacyMode', 'Marked', w.excludeFromCapture); }} }}\n\
         workspace.windowList().forEach(mark);\n\
         workspace.windowAdded.connect(mark);\n",
        pid, me
    );
    let path = std::env::temp_dir().join(format!("rustdesk-privacy-{}.js", pid));
    std::fs::write(&path, js)?;
    let p = c.with_proxy("org.kde.KWin", "/Scripting", Duration::from_secs(3));
    let loaded = |p: &dbus::blocking::Proxy<&DBus>| -> Res<bool> {
        let (b,): (bool,) = p.method_call("org.kde.kwin.Scripting", "isScriptLoaded", (SCRIPT_NAME,))?;
        Ok(b)
    };
    if loaded(&p)? {
        let _: (bool,) = p.method_call("org.kde.kwin.Scripting", "unloadScript", (SCRIPT_NAME,))?;
        let t = Instant::now();
        while loaded(&p)? && t.elapsed() < Duration::from_secs(2) {
            std::thread::sleep(Duration::from_millis(20));
        }
        log(&format!("stale kwin script unloaded in {:?}", t.elapsed()));
    }
    let (id,): (i32,) = p.method_call(
        "org.kde.kwin.Scripting",
        "loadScript",
        (path.to_string_lossy().to_string(), SCRIPT_NAME),
    )?;
    log(&format!("kwin script id {} (ack to {})", id, me));
    if id < 0 {
        return Err("loadScript refused".into());
    }
    let t = Instant::now();
    if std::env::var("KWIN_RUN_BY_ID").is_ok() {
        c.with_proxy("org.kde.KWin", format!("/Scripting/Script{}", id), Duration::from_secs(3))
            .method_call::<(), _, _, _>("org.kde.kwin.Script", "run", ())?;
        log(&format!("Script{}.run returned in {:?}", id, t.elapsed()));
    } else {
        p.method_call::<(), _, _, _>("org.kde.kwin.Scripting", "start", ())?;
        log(&format!("Scripting.start returned in {:?}", t.elapsed()));
    }
    Ok((c, acks))
}

pub fn unload_script() -> Res<()> {
    let c = DBus::new_session()?;
    let (ok,): (bool,) = c
        .with_proxy("org.kde.KWin", "/Scripting", Duration::from_secs(3))
        .method_call("org.kde.kwin.Scripting", "unloadScript", (SCRIPT_NAME,))?;
    log(&format!("kwin script unloaded: {}", ok));
    Ok(())
}

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for State {
    fn event(state: &mut Self, registry: &wl_registry::WlRegistry, event: wl_registry::Event, _: &GlobalListContents, _: &Connection, qh: &QueueHandle<Self>) {
        match event {
            wl_registry::Event::Global { name, interface, version } if interface == "wl_output" => {
                log(&format!("new output global {}", name));
                state.add_output(registry, qh, name, version);
            }
            wl_registry::Event::GlobalRemove { name } => {
                if let Some(i) = state.outputs.iter().position(|o| o.global == name) {
                    log(&format!("output {} removed", name));
                    let o = state.outputs.remove(i);
                    if let Some(g) = o.gamma {
                        g.destroy();
                    }
                    if let Some((s, l, v)) = o.layer {
                        l.destroy();
                        v.destroy();
                        s.destroy();
                    }
                }
            }
            _ => {}
        }
    }
}

impl Dispatch<wl_output::WlOutput, u32> for State {
    fn event(state: &mut Self, _: &wl_output::WlOutput, event: wl_output::Event, global: &u32, _: &Connection, _: &QueueHandle<Self>) {
        if let wl_output::Event::Name { name } = event {
            if let Some(o) = state.outputs.iter_mut().find(|o| o.global == *global) {
                o.name = name;
            }
        }
    }
}

impl Dispatch<gctl::ZwlrGammaControlV1, u32> for State {
    fn event(state: &mut Self, proxy: &gctl::ZwlrGammaControlV1, event: gctl::Event, global: &u32, _: &Connection, _: &QueueHandle<Self>) {
        match event {
            gctl::Event::GammaSize { size } => match memfd(size as usize * 3 * 2) {
                Ok(f) => {
                    proxy.set_gamma(f.as_fd());
                    log(&format!("output {} gamma size {} set to zero", global, size));
                    if let Some(o) = state.outputs.iter_mut().find(|o| o.global == *global) {
                        o.gamma_set = true;
                    }
                }
                Err(e) => state.errors.push(format!("memfd: {}", e)),
            },
            gctl::Event::Failed => state.errors.push(format!("gamma control failed for output {}", global)),
            _ => {}
        }
    }
}

impl Dispatch<lsurf::ZwlrLayerSurfaceV1, u32> for State {
    fn event(state: &mut Self, proxy: &lsurf::ZwlrLayerSurfaceV1, event: lsurf::Event, global: &u32, _: &Connection, _: &QueueHandle<Self>) {
        match event {
            lsurf::Event::Configure { serial, width, height } => {
                proxy.ack_configure(serial);
                let buffer = state.buffer.clone();
                if let Some(o) = state.outputs.iter_mut().find(|o| o.global == *global) {
                    if let Some((s, _, v)) = &o.layer {
                        v.set_destination(width as i32, height as i32);
                        s.attach(buffer.as_ref(), 0, 0);
                        s.damage_buffer(0, 0, 1, 1);
                        s.commit();
                        o.configured = true;
                        log(&format!("overlay on output {} configured {}x{}", global, width, height));
                    }
                }
            }
            lsurf::Event::Closed => state.errors.push(format!("overlay closed on output {}", global)),
            _ => {}
        }
    }
}

delegate_noop!(State: ignore wl_compositor::WlCompositor);
delegate_noop!(State: ignore wl_shm::WlShm);
delegate_noop!(State: ignore wl_shm_pool::WlShmPool);
delegate_noop!(State: ignore wl_buffer::WlBuffer);
delegate_noop!(State: ignore wl_surface::WlSurface);
delegate_noop!(State: ignore wl_region::WlRegion);
delegate_noop!(State: ignore gmgr::ZwlrGammaControlManagerV1);
delegate_noop!(State: ignore lshell::ZwlrLayerShellV1);
delegate_noop!(State: ignore wp_viewporter::WpViewporter);
delegate_noop!(State: ignore wp_viewport::WpViewport);
