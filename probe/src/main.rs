// Experiment probe for Linux privacy mode mechanisms. Not production code.
use std::{
    error::Error,
    time::{Duration, Instant},
};

mod grab;
mod mutter;
mod wl;
mod x11;

pub type Res<T> = Result<T, Box<dyn Error>>;

pub fn log(msg: &str) {
    use std::io::Write;
    let t = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0);
    let mut out = std::io::stdout();
    let _ = writeln!(out, "[{:.3}] {}", t, msg);
    let _ = out.flush();
}

pub fn zeros(n: usize) -> Vec<u16> {
    vec![0; n]
}

pub fn identity(n: usize) -> Vec<u16> {
    if n < 2 {
        return vec![u16::MAX; n];
    }
    (0..n)
        .map(|i| ((i as u64 * 65535) / (n as u64 - 1)) as u16)
        .collect()
}

pub fn all_zero(v: &[u16]) -> bool {
    !v.is_empty() && v.iter().all(|x| *x == 0)
}

pub trait Backend {
    fn blackout(&mut self) -> Res<()>;
    fn tick(&mut self) -> Res<()> {
        self.blackout()
    }
    fn restore(&mut self) -> Res<()>;
}

fn hold(b: &mut dyn Backend, secs: u64, restore: bool) -> Res<()> {
    let t = Instant::now();
    b.blackout()?;
    log(&format!("BLACKOUT_DONE in {:?}", t.elapsed()));
    let end = Instant::now() + Duration::from_secs(secs);
    while Instant::now() < end {
        std::thread::sleep(Duration::from_millis(500));
        if let Err(e) = b.tick() {
            log(&format!("TICK_ERR {}", e));
        }
    }
    if restore {
        let t = Instant::now();
        b.restore()?;
        log(&format!("RESTORE_DONE in {:?}", t.elapsed()));
    } else {
        log("EXIT_WITHOUT_RESTORE");
    }
    Ok(())
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mode = args.get(1).cloned().unwrap_or_default();
    let mut secs = 30;
    let mut restore = true;
    let mut stop_only = false;
    let mut i = 2;
    while i < args.len() {
        match args[i].as_str() {
            "--secs" => {
                secs = args.get(i + 1).and_then(|s| s.parse().ok()).unwrap_or(30);
                i += 1;
            }
            "--no-restore" => restore = false,
            "--stop-only" => stop_only = true,
            _ => {}
        }
        i += 1;
    }
    log(&format!("mode={} secs={} restore={} pid={}", mode, secs, restore, std::process::id()));
    let r: Res<()> = (|| match mode.as_str() {
        "x11" => hold(&mut x11::X11::new()?, secs, restore),
        "x11-dump" => x11::X11::new()?.dump(),
        "x11-repair" => x11::X11::new()?.repair(),
        "mutter-legacy" => hold(&mut mutter::Legacy::new()?, secs, restore),
        "mutter-cal" => hold(&mut mutter::Cal::new(stop_only)?, secs, restore),
        "mutter-dump" => mutter::dump(),
        "mutter-repair" => mutter::repair(),
        "wlr" => hold(&mut wl::Wl::new(wl::Kind::Gamma)?, secs, restore),
        "kwin" => hold(&mut wl::Wl::new(wl::Kind::Overlay { script: true })?, secs, restore),
        "kwin-noscript" => hold(&mut wl::Wl::new(wl::Kind::Overlay { script: false })?, secs, restore),
        "kwin-unload" => wl::unload_script(),
        "grab" => grab::run(secs),
        _ => Err("unknown mode".into()),
    })();
    match r {
        Ok(()) => log("OK"),
        Err(e) => {
            log(&format!("ERROR {}", e));
            std::process::exit(1);
        }
    }
}
