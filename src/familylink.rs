use std::time::{Duration, Instant};

const MAX_SESSION: Duration = Duration::from_secs(15 * 60);
const INPUT_IDLE: Duration = Duration::from_secs(3 * 60);

struct View {
    id: i32,
    started: Instant,
    ended: bool,
    last_input: Option<Instant>,
}

// Android has one projection and one accessibility service, not one per peer.
#[derive(Default)]
struct Session {
    view: Option<View>,
    generation: i64,
    projection_ready: bool,
    capturing: bool,
    accessible: bool,
}

impl Session {
    fn begin(&mut self, id: i32, now: Instant) -> bool {
        if !self.projection_ready || self.view.is_some() {
            return false;
        }
        self.view = Some(View {
            id,
            started: now,
            ended: false,
            last_input: None,
        });
        true
    }

    fn active(&self, id: i32, now: Instant) -> bool {
        self.view
            .as_ref()
            .is_some_and(|v| v.id == id && !v.ended && now.duration_since(v.started) < MAX_SESSION)
    }

    fn cancel(&mut self, id: i32) {
        if let Some(v) = self.view.as_mut().filter(|v| v.id == id) {
            v.ended = true;
            v.last_input = None;
        }
    }

    fn end(&mut self, id: i32) {
        if self.view.as_ref().is_some_and(|v| v.id == id) {
            self.view = None;
        }
    }

    fn revoke(&mut self) -> Option<i32> {
        let v = self.view.as_mut()?;
        v.last_input.take().map(|_| v.id)
    }

    fn capabilities(&mut self, capturing: Option<bool>, accessible: Option<bool>) -> Option<i32> {
        if let Some(value) = capturing {
            self.capturing = value;
        }
        if let Some(value) = accessible {
            self.accessible = value;
        }
        if !self.capturing || !self.accessible {
            self.revoke()
        } else {
            None
        }
    }

    fn allow(&mut self, id: i32, now: Instant) -> bool {
        if !self.active(id, now) || !self.capturing || !self.accessible {
            return false;
        }
        let Some(v) = self.view.as_mut() else {
            return false;
        };
        if v.last_input.is_some() {
            return false;
        }
        // A delayed Android task must not borrow the next grant, even for the same peer.
        let Some(next) = self.generation.checked_add(1) else {
            return false;
        };
        self.generation = next;
        v.last_input = Some(now);
        true
    }

    fn token(&self, id: i32, now: Instant) -> Option<i64> {
        let last = self.view.as_ref()?.last_input?;
        (self.active(id, now) && now.duration_since(last) < INPUT_IDLE).then_some(self.generation)
    }

    fn input(&mut self, id: i32, now: Instant) -> Option<i64> {
        let token = self.token(id, now)?;
        self.view.as_mut()?.last_input = Some(now);
        Some(token)
    }
}

#[cfg(target_os = "android")]
pub(crate) mod host {
    use super::*;
    use crate::ui_cm_interface as cm;
    use std::sync::Mutex;

    static SESSION: Mutex<Session> = Mutex::new(Session {
        view: None,
        generation: 0,
        projection_ready: false,
        capturing: false,
        accessible: false,
    });

    pub fn busy() -> bool {
        SESSION.lock().unwrap().view.is_some()
    }

    pub fn begin(id: i32) -> bool {
        SESSION.lock().unwrap().begin(id, Instant::now())
    }

    pub fn end(id: i32) {
        SESSION.lock().unwrap().end(id);
    }

    pub fn cancel(id: i32) {
        SESSION.lock().unwrap().cancel(id);
    }

    pub fn stop() {
        let id = {
            let mut session = SESSION.lock().unwrap();
            session.projection_ready = false;
            session.capturing = false;
            session.view.as_mut().filter(|v| !v.ended).map(|v| {
                v.ended = true;
                v.last_input = None;
                v.id
            })
        };
        if let Some(id) = id {
            cm::close(id);
        }
    }

    pub fn projection_ready() {
        SESSION.lock().unwrap().projection_ready = true;
    }

    pub fn sharing(id: i32) -> bool {
        let session = SESSION.lock().unwrap();
        session.capturing && session.active(id, Instant::now())
    }

    pub fn viewing(id: i32) -> bool {
        SESSION.lock().unwrap().active(id, Instant::now())
    }

    pub fn capabilities(capturing: Option<bool>, accessible: Option<bool>) {
        let revoked = SESSION.lock().unwrap().capabilities(capturing, accessible);
        if let Some(id) = revoked {
            cm::switch_permission(id, "keyboard".into(), false);
        }
    }

    pub fn set_input(id: i32, enabled: bool) -> bool {
        {
            let mut session = SESSION.lock().unwrap();
            let now = Instant::now();
            if enabled {
                if !session.allow(id, now) {
                    return false;
                }
            } else if session.active(id, now) {
                session.revoke();
            } else {
                return false;
            }
        }
        cm::switch_permission(id, "keyboard".into(), enabled);
        true
    }

    pub fn enabled(id: i32) -> bool {
        SESSION.lock().unwrap().token(id, Instant::now()).is_some()
    }

    pub fn input(id: i32) -> Option<i64> {
        SESSION.lock().unwrap().input(id, Instant::now())
    }

    pub fn valid(token: i64) -> bool {
        let session = SESSION.lock().unwrap();
        session
            .view
            .as_ref()
            .is_some_and(|v| session.token(v.id, Instant::now()) == Some(token))
    }

    pub fn tick(id: i32) -> bool {
        let mut session = SESSION.lock().unwrap();
        let now = Instant::now();
        if !session.active(id, now) {
            return false;
        }
        if session.token(id, now).is_none() && session.revoke().is_some() {
            drop(session);
            cm::switch_permission(id, "keyboard".into(), false);
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_an_explicit_grant_for_the_viewer_allows_input() {
        let mut s = Session::default();
        let t = Instant::now();
        assert!(!s.allow(1, t));
        assert!(!s.begin(1, t));
        s.projection_ready = true;
        assert!(s.begin(1, t));
        assert!(!s.begin(2, t));
        assert!(!s.allow(1, t));
        s.capabilities(Some(true), Some(true));
        assert_eq!(s.input(1, t), None);
        assert!(!s.allow(2, t));
        assert!(s.allow(1, t));
        assert_eq!(s.input(2, t), None);
        assert!(s.input(1, t).is_some());
    }

    #[test]
    fn stopping_and_reconnecting_never_restore_old_grants() {
        let mut s = Session::default();
        let t = Instant::now();
        s.projection_ready = true;
        s.capabilities(Some(true), Some(true));
        assert!(s.begin(7, t));
        for (capture, access) in [(false, true), (true, false), (true, true)] {
            assert!(s.allow(7, t));
            let old = s.input(7, t).unwrap();
            if capture && access {
                s.revoke();
            } else {
                s.capabilities(Some(capture), Some(access));
            }
            s.capabilities(Some(true), Some(true));
            assert_eq!(s.input(7, t), None);
            assert!(s.allow(7, t));
            assert_ne!(s.input(7, t).unwrap(), old);
            s.cancel(7);
            assert_eq!(s.input(7, t), None);
            assert!(!s.begin(8, t));
            s.end(7);
            assert!(s.begin(7, t));
            assert_eq!(s.input(7, t), None);
        }
    }

    #[test]
    fn deadlines_apply_before_the_next_timer_tick() {
        let mut s = Session::default();
        let t = Instant::now();
        s.projection_ready = true;
        s.capabilities(Some(true), Some(true));
        assert!(s.begin(1, t));
        assert!(s.allow(1, t));
        assert_eq!(s.input(1, t + INPUT_IDLE), None);
        s.revoke();
        assert!(s.allow(1, t + MAX_SESSION - Duration::from_secs(1)));
        assert_eq!(s.input(1, t + MAX_SESSION), None);
        assert!(!s.allow(1, t + MAX_SESSION));
    }
}
