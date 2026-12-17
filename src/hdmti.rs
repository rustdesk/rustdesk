//! HDMTIDesk build variants.
//!
//! One source tree produces two Windows programs, chosen by `HDMTI_VARIANT` at build time:
//!
//! * `cliente`: only receives connections, network settings hidden, default permanent password.
//! * `suporte`: only makes connections.
//!
//! In both, the servers and the server key are fixed by the build. Secrets are read from the build
//! environment (see `docs/HDMTI-BUILD.md`) and must never be written in this file.

use std::collections::HashMap;

use base::config::keys;
use hbb_common::config;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Variant {
    Cliente,
    Suporte,
}

/// Builtin option the UI reads to know which variant it is drawing.
const OPTION_VARIANT: &str = "hdmti-variant";
const OPTION_ALLOW_HIDE_CM: &str = "allow-hide-cm";

const DEFAULT_ID_SERVER: &str = "suporte.hdmti.com.br";
const DEFAULT_RELAY_SERVER: &str = "suporte2.hdmti.com.br:21117";

/// Options no user, command line, imported file or server policy can change.
const SERVER_KEYS: [&str; 4] = [
    keys::OPTION_CUSTOM_RENDEZVOUS_SERVER,
    keys::OPTION_RELAY_SERVER,
    keys::OPTION_API_SERVER,
    keys::OPTION_KEY,
];

pub fn variant() -> Option<Variant> {
    parse_variant(option_env!("HDMTI_VARIANT"))
}

fn parse_variant(value: Option<&str>) -> Option<Variant> {
    match value {
        Some("cliente") => Some(Variant::Cliente),
        Some("suporte") => Some(Variant::Suporte),
        _ => None,
    }
}

pub fn app_name() -> &'static str {
    match variant() {
        Some(Variant::Suporte) => "HdmtiDeskSuporte",
        _ => "HdmtiDesk",
    }
}

fn non_empty(value: Option<&'static str>) -> Option<&'static str> {
    value.filter(|v| !v.is_empty())
}

/// The servers this build connects to. The key is absent when the build did not provide it.
pub fn server_settings() -> Vec<(&'static str, &'static str)> {
    let mut settings = vec![
        (
            keys::OPTION_CUSTOM_RENDEZVOUS_SERVER,
            non_empty(option_env!("HDMTI_ID_SERVER")).unwrap_or(DEFAULT_ID_SERVER),
        ),
        (
            keys::OPTION_RELAY_SERVER,
            non_empty(option_env!("HDMTI_RELAY_SERVER")).unwrap_or(DEFAULT_RELAY_SERVER),
        ),
        (
            keys::OPTION_API_SERVER,
            option_env!("HDMTI_API_SERVER").unwrap_or_default(),
        ),
    ];
    if let Some(key) = non_empty(option_env!("HDMTI_SERVER_KEY")) {
        settings.push((keys::OPTION_KEY, key));
    }
    settings
}

/// Whether the servers are fixed by the build.
#[inline]
pub fn is_locked() -> bool {
    variant().is_some()
}

#[inline]
pub fn is_locked_option(key: &str) -> bool {
    is_locked() && SERVER_KEYS.contains(&key)
}

/// Options whose value must not reach the UI.
pub fn is_hidden_from_ui(key: &str) -> bool {
    is_hidden_for(variant(), key)
}

fn is_hidden_for(variant: Option<Variant>, key: &str) -> bool {
    match variant {
        Some(Variant::Cliente) => SERVER_KEYS.contains(&key),
        Some(Variant::Suporte) => key == keys::OPTION_KEY,
        None => false,
    }
}

/// The preset password storage and its salt are enough to log in, so the UI never gets them.
pub fn is_secret_hard_option(key: &str) -> bool {
    key == "password" || key == "salt"
}

/// Puts the build's servers back in a set of options that came from outside.
pub fn restore_locked_options(options: &mut HashMap<String, String>) {
    if !is_locked() {
        return;
    }
    options.retain(|k, _| !SERVER_KEYS.contains(&k.as_str()));
    for (k, v) in server_settings() {
        options.insert(k.to_owned(), v.to_owned());
    }
}

fn hard_settings(variant: Variant, password: Option<(&str, &str)>) -> Vec<(&'static str, String)> {
    match variant {
        Variant::Cliente => {
            let mut settings = vec![("conn-type", "incoming".to_owned())];
            if let Some((storage, salt)) = password {
                settings.push(("password", storage.to_owned()));
                settings.push(("salt", salt.to_owned()));
            }
            settings
        }
        Variant::Suporte => vec![("conn-type", "outgoing".to_owned())],
    }
}

fn builtin_settings(variant: Variant) -> Vec<(&'static str, &'static str)> {
    match variant {
        Variant::Cliente => vec![
            (OPTION_VARIANT, "cliente"),
            (keys::OPTION_HIDE_NETWORK_SETTINGS, "Y"),
            (keys::OPTION_HIDE_SERVER_SETTINGS, "Y"),
            (keys::OPTION_HIDE_PROXY_SETTINGS, "Y"),
            (keys::OPTION_HIDE_WEBSOCKET_SETTINGS, "Y"),
            (keys::OPTION_DISABLE_CHANGE_PERMANENT_PASSWORD, "Y"),
            // The home page shows only the id and the password.
            (keys::OPTION_REMOVE_PRESET_PASSWORD_WARNING, "Y"),
        ],
        Variant::Suporte => vec![
            (OPTION_VARIANT, "suporte"),
            (keys::OPTION_HIDE_SERVER_SETTINGS, "Y"),
        ],
    }
}

/// Applies the variant. Returns false when the build has none, so the caller goes on as upstream.
pub fn apply() -> bool {
    let Some(variant) = variant() else {
        return false;
    };
    {
        let mut settings = config::OVERWRITE_SETTINGS.write().unwrap();
        for (k, v) in server_settings() {
            settings.insert(k.to_owned(), v.to_owned());
        }
        if variant == Variant::Cliente {
            // The person at the computer must always see that someone is connected.
            settings.insert(OPTION_ALLOW_HIDE_CM.to_owned(), "N".to_owned());
        }
    }
    {
        let password = non_empty(option_env!("HDMTI_PASSWORD_HASH"))
            .zip(non_empty(option_env!("HDMTI_PASSWORD_SALT")));
        let mut settings = config::HARD_SETTINGS.write().unwrap();
        for (k, v) in hard_settings(variant, password) {
            settings.insert(k.to_owned(), v);
        }
    }
    let mut settings = config::BUILTIN_SETTINGS.write().unwrap();
    for (k, v) in builtin_settings(variant) {
        settings.insert(k.to_owned(), v.to_owned());
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn variant_names() {
        assert_eq!(parse_variant(Some("cliente")), Some(Variant::Cliente));
        assert_eq!(parse_variant(Some("suporte")), Some(Variant::Suporte));
        assert_eq!(parse_variant(Some("Cliente")), None);
        assert_eq!(parse_variant(None), None);
    }

    #[test]
    fn cliente_hides_every_server_option() {
        for key in SERVER_KEYS {
            assert!(is_hidden_for(Some(Variant::Cliente), key));
        }
        assert!(!is_hidden_for(Some(Variant::Cliente), "lang"));
        assert!(is_hidden_for(Some(Variant::Suporte), keys::OPTION_KEY));
    }

    #[test]
    fn only_cliente_carries_the_password() {
        let password = Some(("storage", "salt"));
        let has_password = |variant| {
            hard_settings(variant, password)
                .iter()
                .any(|(k, _)| is_secret_hard_option(k))
        };
        assert!(has_password(Variant::Cliente));
        assert!(!has_password(Variant::Suporte));
    }

    #[test]
    fn connection_direction() {
        let direction = |variant| hard_settings(variant, None)[0].1.clone();
        assert_eq!(direction(Variant::Cliente), "incoming");
        assert_eq!(direction(Variant::Suporte), "outgoing");
    }

    #[test]
    fn locked_options_cannot_be_replaced() {
        if !is_locked() {
            return;
        }
        let mut options = HashMap::from([
            (keys::OPTION_KEY.to_owned(), "other".to_owned()),
            (
                keys::OPTION_CUSTOM_RENDEZVOUS_SERVER.to_owned(),
                "evil.example".to_owned(),
            ),
            ("lang".to_owned(), "pt".to_owned()),
        ]);
        restore_locked_options(&mut options);
        for (k, v) in server_settings() {
            assert_eq!(options.get(k).map(String::as_str), Some(v));
        }
        assert_ne!(
            options.get(keys::OPTION_KEY).map(String::as_str),
            Some("other")
        );
        assert_eq!(options.get("lang").map(String::as_str), Some("pt"));
    }
}
