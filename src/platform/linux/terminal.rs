use dbus::{
    arg::{cast, prop_cast, PropMap},
    blocking::{stdintf::org_freedesktop_dbus::Properties, Connection},
    Path,
};
use hbb_common::{log, tokio, users::get_effective_uid, ResultType};
use std::time::Duration;

pub(crate) async fn login_error() -> Option<&'static str> {
    if get_effective_uid() != 0 {
        return None;
    }
    match active_root_desktop().await {
        Ok(true) => None,
        Ok(false) => {
            Some("Remote terminal access as root requires an active root desktop session.")
        }
        Err(err) => {
            log::trace!("Could not verify the active desktop for a root terminal: {err}");
            Some("Could not verify the active root desktop session.")
        }
    }
}

async fn active_root_desktop() -> ResultType<bool> {
    const LOGIND: &str = "org.freedesktop.login1";
    const TIMEOUT: Duration = Duration::from_secs(2);

    tokio::task::spawn_blocking(|| {
        let bus = Connection::new_system()?;
        let seat = bus.with_proxy(LOGIND, "/org/freedesktop/login1/seat/seat0", TIMEOUT);
        let (id, path): (String, Path<'static>) =
            seat.get("org.freedesktop.login1.Seat", "ActiveSession")?;
        if id.is_empty() {
            return Ok(false);
        }
        let session = bus.with_proxy(LOGIND, path, TIMEOUT);
        let properties = session.get_all("org.freedesktop.login1.Session")?;
        Ok(is_active_root_desktop(&properties))
    })
    .await?
}

fn is_active_root_desktop(properties: &PropMap) -> bool {
    // logind returns User and Seat as (identifier, object path) pairs.
    let id = |name: &str| properties.get(name)?.0.as_static_inner(0);
    let text = |name: &str| prop_cast::<String>(properties, name).map(String::as_str);
    id("User").and_then(cast::<u32>) == Some(&0)
        && id("Seat").and_then(cast::<String>).map(String::as_str) == Some("seat0")
        && prop_cast::<bool>(properties, "Active") == Some(&true)
        && prop_cast::<bool>(properties, "Remote") == Some(&false)
        && matches!(text("Type"), Some("x11" | "wayland"))
        && matches!(
            text("Class"),
            Some("user" | "user-early" | "user-light" | "user-early-light")
        )
}

#[cfg(test)]
mod tests {
    use super::*;
    use dbus::arg::{RefArg, Variant};

    fn desktop(class: &str, kind: &str) -> PropMap {
        let mut properties = PropMap::new();
        let mut set = |name: &str, value: Box<dyn RefArg>| {
            properties.insert(name.to_owned(), Variant(value));
        };
        set("User", Box::new((0u32, Path::from("/user"))));
        set("Seat", Box::new(("seat0".to_owned(), Path::from("/seat"))));
        set("Active", Box::new(true));
        set("Remote", Box::new(false));
        set("Type", Box::new(kind.to_owned()));
        set("Class", Box::new(class.to_owned()));
        properties
    }

    #[test]
    fn allows_logged_in_root_desktop() {
        assert!(is_active_root_desktop(&desktop("user", "x11")));
        assert!(is_active_root_desktop(&desktop("user-early", "wayland")));
    }

    #[test]
    fn rejects_greeter_and_unverified_sessions() {
        assert!(!is_active_root_desktop(&desktop("greeter", "wayland")));
        assert!(!is_active_root_desktop(&PropMap::new()));
    }

    #[test]
    fn rejects_sessions_outside_the_active_local_root_desktop() {
        let other_properties: [(&str, Box<dyn RefArg>); 5] = [
            ("User", Box::new((1000u32, Path::from("/user")))),
            ("Seat", Box::new(("seat1".to_owned(), Path::from("/seat")))),
            ("Active", Box::new(false)),
            ("Remote", Box::new(true)),
            ("Type", Box::new("tty".to_owned())),
        ];
        for (name, value) in other_properties {
            let mut session = desktop("user", "wayland");
            session.insert(name.to_owned(), Variant(value));
            assert!(!is_active_root_desktop(&session), "{name}");
        }
    }
}
