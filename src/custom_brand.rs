// Brand values are baked in at compile time by .github/workflows/marca-windows.yml.
// A build without them behaves exactly like upstream RustDesk.
use base::config::keys;
use hbb_common::config;

const APP_NAME: Option<&str> = option_env!("MARCA_NOME");
const SERVER: Option<&str> = option_env!("MARCA_SERVIDOR");
const RELAY: Option<&str> = option_env!("MARCA_RELAY");
const KEY: Option<&str> = option_env!("MARCA_CHAVE");
const API: Option<&str> = option_env!("MARCA_API");

fn non_empty(v: Option<&'static str>) -> Option<&'static str> {
    v.map(str::trim).filter(|v| !v.is_empty())
}

pub fn apply() {
    if let Some(name) = non_empty(APP_NAME) {
        *config::APP_NAME.write().unwrap() = name.to_owned();
    }
    let mut defaults = config::DEFAULT_SETTINGS.write().unwrap();
    for (key, value) in [
        (keys::OPTION_CUSTOM_RENDEZVOUS_SERVER, SERVER),
        (keys::OPTION_RELAY_SERVER, RELAY),
        (keys::OPTION_KEY, KEY),
        (keys::OPTION_API_SERVER, API),
    ] {
        if let Some(value) = non_empty(value) {
            defaults.insert(key.to_owned(), value.to_owned());
        }
    }
}
