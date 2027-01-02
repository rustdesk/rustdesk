use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
    time::Duration,
};

#[cfg(not(any(target_os = "ios")))]
use crate::{common::API_LOG_INTERVAL, ui_interface::get_builtin_option, Connection};
use hbb_common::{
    config::{self, Config, LocalConfig},
    log,
    tokio::{self, sync::broadcast, time::Instant},
};
use base::config::keys;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

const UPLOAD_SYSINFO_TIMEOUT: Duration = Duration::from_secs(120);
const TIME_CONN: Duration = Duration::from_secs(3);

#[cfg(any(not(target_os = "ios"), test))]
fn idle_heartbeat_interval() -> Duration {
    const MIN_SECS: u64 = 15;
    const MAX_SECS: u64 = 300;
    let value = Config::get_option(keys::OPTION_API_IDLE_HEARTBEAT_INTERVAL_SECONDS);
    let seconds = value.trim().parse::<u64>().unwrap_or(MIN_SECS);
    Duration::from_secs(seconds.clamp(MIN_SECS, MAX_SECS))
}

#[cfg(any(not(target_os = "ios"), test))]
fn idle_heartbeat_due(url: &str, last_sent: Option<&(String, Instant)>) -> bool {
    last_sent.map_or(true, |(last_url, at)| {
        last_url != url || at.elapsed() >= idle_heartbeat_interval()
    })
}

#[cfg(not(any(target_os = "ios")))]
lazy_static::lazy_static! {
    static ref SENDER : Mutex<broadcast::Sender<Vec<i32>>> = Mutex::new(start_hbbs_sync());
    static ref PRO: Arc<Mutex<bool>> = Default::default();
}

#[cfg(not(any(target_os = "ios")))]
pub fn start() {
    let _sender = SENDER.lock().unwrap();
}

#[cfg(not(target_os = "ios"))]
pub fn signal_receiver() -> broadcast::Receiver<Vec<i32>> {
    SENDER.lock().unwrap().subscribe()
}

#[cfg(not(any(target_os = "ios")))]
fn start_hbbs_sync() -> broadcast::Sender<Vec<i32>> {
    let (tx, _rx) = broadcast::channel::<Vec<i32>>(16);
    std::thread::spawn(move || start_hbbs_sync_async());
    return tx;
}

#[derive(Debug, Serialize, Deserialize)]
pub struct StrategyOptions {
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    pub config_options: HashMap<String, String>,
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    pub extra: HashMap<String, String>,
}

struct InfoUploaded {
    uploaded: bool,
    url: String,
    last_uploaded: Option<Instant>,
    id: String,
    username: Option<String>,
}

impl Default for InfoUploaded {
    fn default() -> Self {
        Self {
            uploaded: false,
            url: "".to_owned(),
            last_uploaded: None,
            id: "".to_owned(),
            username: None,
        }
    }
}

impl InfoUploaded {
    fn uploaded(url: String, id: String, username: String) -> Self {
        Self {
            uploaded: true,
            url,
            last_uploaded: None,
            id,
            username: Some(username),
        }
    }
}

#[cfg(not(any(target_os = "ios")))]
#[tokio::main(flavor = "current_thread")]
async fn start_hbbs_sync_async() {
    let mut interval = crate::rustdesk_interval(tokio::time::interval_at(
        Instant::now() + TIME_CONN,
        TIME_CONN,
    ));
    let mut last_sent = None;
    let mut http_client = None;
    let mut info_uploaded = InfoUploaded::default();
    let mut sysinfo_ver = "".to_owned();
    loop {
        tokio::select! {
            _ = interval.tick() => {
                let url = heartbeat_url();
                let id = Config::get_id();
                if url.is_empty() {
                    *PRO.lock().unwrap() = false;
                    continue;
                }
                if config::option2bool("stop-service", &Config::get_option("stop-service")) {
                    continue;
                }
                let conns = Connection::alive_conns();
                if info_uploaded.uploaded && (url != info_uploaded.url || id != info_uploaded.id) {
                    info_uploaded.uploaded = false;
                    *PRO.lock().unwrap() = false;
                }
                // For Windows:
                // We can't skip uploading sysinfo when the username is empty, because the username may
                // always be empty before login. We also need to upload the other sysinfo info.
                //
                // https://github.com/rustdesk/rustdesk/discussions/8031
                // We still need to check the username after uploading sysinfo, because
                // 1. The username may be empty when logining in, and it can be fetched after a while.
                //    In this case, we need to upload sysinfo again.
                // 2. The username may be changed after uploading sysinfo, and we need to upload sysinfo again.
                //
                // The Windows session will switch to the last user session before the restart,
                // so it may be able to get the username before login.
                // But strangely, sometimes we can get the username before login,
                // we may not be able to get the username before login after the next restart.
                let mut v = crate::get_sysinfo();
                let sys_username = v["username"].as_str().unwrap_or_default().to_string();
                // Though the username comparison is only necessary on Windows,
                // we still keep the comparison on other platforms for consistency.
                let need_upload = (!info_uploaded.uploaded || info_uploaded.username.as_ref() != Some(&sys_username)) &&
                    info_uploaded.last_uploaded.map(|x| x.elapsed() >= UPLOAD_SYSINFO_TIMEOUT).unwrap_or(true);
                if need_upload {
                    v["version"] = json!(crate::VERSION);
                    v["id"] = json!(id);
                    v["uuid"] = json!(crate::encode64(hbb_common::get_uuid()));
                    let ab_name = Config::get_option(keys::OPTION_PRESET_ADDRESS_BOOK_NAME);
                    if !ab_name.is_empty() {
                        v[keys::OPTION_PRESET_ADDRESS_BOOK_NAME] = json!(ab_name);
                    }
                    let ab_tag = Config::get_option(keys::OPTION_PRESET_ADDRESS_BOOK_TAG);
                    if !ab_tag.is_empty() {
                        v[keys::OPTION_PRESET_ADDRESS_BOOK_TAG] = json!(ab_tag);
                    }
                    let ab_alias = Config::get_option(keys::OPTION_PRESET_ADDRESS_BOOK_ALIAS);
                    if !ab_alias.is_empty() {
                        v[keys::OPTION_PRESET_ADDRESS_BOOK_ALIAS] = json!(ab_alias);
                    }
                    let ab_note = Config::get_option(keys::OPTION_PRESET_ADDRESS_BOOK_NOTE);
                    if !ab_note.is_empty() {
                        v[keys::OPTION_PRESET_ADDRESS_BOOK_NOTE] = json!(ab_note);
                    }
                    let username = get_builtin_option(keys::OPTION_PRESET_USERNAME);
                    if !username.is_empty() {
                        v[keys::OPTION_PRESET_USERNAME] = json!(username);
                    }
                    let strategy_name = get_builtin_option(keys::OPTION_PRESET_STRATEGY_NAME);
                    if !strategy_name.is_empty() {
                        v[keys::OPTION_PRESET_STRATEGY_NAME] = json!(strategy_name);
                    }
                    let device_group_name = get_builtin_option(keys::OPTION_PRESET_DEVICE_GROUP_NAME);
                    if !device_group_name.is_empty() {
                        v[keys::OPTION_PRESET_DEVICE_GROUP_NAME] = json!(device_group_name);
                    }
                    let device_username = Config::get_option(keys::OPTION_PRESET_DEVICE_USERNAME);
                    if !device_username.is_empty() {
                        v["username"] = json!(device_username);
                    }
                    let device_name = Config::get_option(keys::OPTION_PRESET_DEVICE_NAME);
                    if !device_name.is_empty() {
                        v["hostname"] = json!(device_name);
                    }
                    let note = Config::get_option(keys::OPTION_PRESET_NOTE);
                    if !note.is_empty() {
                        v[keys::OPTION_PRESET_NOTE] = json!(note);
                    }
                    let v = v.to_string();
                    let mut hash = "".to_owned();
                    if crate::is_public(&url) {
                        use sha2::{Digest, Sha256};
                        let mut hasher = Sha256::new();
                        hasher.update(url.as_bytes());
                        hasher.update(&v.as_bytes());
                        let res = hasher.finalize();
                        hash = hbb_common::base64::encode(&res[..]);
                        let old_hash = config::Status::get("sysinfo_hash");
                        let ver = config::Status::get("sysinfo_ver"); // sysinfo_ver is the version of sysinfo on server's side
                        if hash == old_hash {
                            // When the api doesn't exist, Ok("") will be returned in test.
                            let samever = match post_request_kept(&mut http_client, url.replace("heartbeat", "sysinfo_ver"), "".to_owned()).await {
                                Ok(x)  => {
                                    sysinfo_ver = x.clone();
                                    *PRO.lock().unwrap() = true;
                                    x == ver
                                }
                                _ => {
                                    false // to make sure Pro can be assigned in below post for old
                                            // hbbs pro not supporting sysinfo_ver, use false for ensuring
                                }
                            };
                            if samever {
                                info_uploaded = InfoUploaded::uploaded(url.clone(), id.clone(), sys_username);
                                log::info!("sysinfo not changed, skip upload");
                                continue;
                            }
                        }
                    }
                    match post_request_kept(&mut http_client, url.replace("heartbeat", "sysinfo"), v).await {
                        Ok(x)  => {
                            if x == "SYSINFO_UPDATED" {
                                info_uploaded = InfoUploaded::uploaded(url.clone(), id.clone(), sys_username);
                                log::info!("sysinfo updated");
                                if !hash.is_empty() {
                                    config::Status::set("sysinfo_hash", hash);
                                    config::Status::set("sysinfo_ver", sysinfo_ver.clone());
                                }
                                *PRO.lock().unwrap() = true;
                            } else if x == "ID_NOT_FOUND" {
                                info_uploaded.last_uploaded = None; // next heartbeat will upload sysinfo again
                            } else {
                                info_uploaded.last_uploaded = Some(Instant::now());
                            }
                        }
                        _ => {
                            info_uploaded.last_uploaded = Some(Instant::now());
                        }
                    }
                }
                if conns.is_empty() && !idle_heartbeat_due(&url, last_sent.as_ref()) {
                    continue;
                }
                last_sent = Some((url.clone(), Instant::now()));
                let mut v = Value::default();
                v["id"] = json!(id);
                v["uuid"] = json!(crate::encode64(hbb_common::get_uuid()));
                v["ver"] = json!(hbb_common::get_version_number(crate::VERSION));
                if !conns.is_empty() {
                    v["conns"] = json!(conns);
                }
                let modified_at = LocalConfig::get_option("strategy_timestamp").parse::<i64>().unwrap_or(0);
                v["modified_at"] = json!(modified_at);
                let response = post_request_kept(&mut http_client, url, v.to_string()).await;
                if let Err(err) = &response {
                    hbb_common::throttled_log!(API_LOG_INTERVAL, warn, "Heartbeat failed: {err:?}");
                }
                if let Ok(s) = response {
                    if let Ok(mut rsp) = serde_json::from_str::<HashMap::<&str, Value>>(&s) {
                        if rsp.remove("sysinfo").is_some() {
                            info_uploaded.uploaded = false;
                            config::Status::set("sysinfo_hash", "".to_owned());
                            log::info!("sysinfo required to forcely update");
                        }
                        if let Some(conns)  = rsp.remove("disconnect") {
                                if let Ok(conns) = serde_json::from_value::<Vec<i32>>(conns) {
                                    SENDER.lock().unwrap().send(conns).ok();
                                }
                        }
                        if let Some(strategy) = rsp.remove("strategy") {
                            if let Ok(strategy) = serde_json::from_value::<StrategyOptions>(strategy) {
                                #[cfg(all(target_os = "linux", feature = "drm"))]
                                let drm_capture_was_on = crate::platform::linux::drm_capture_enabled();
                                let result = handle_config_options(strategy.config_options).await;
                                // Also after a rejected update: the options outside authentication are applied.
                                #[cfg(all(target_os = "linux", feature = "drm"))]
                                crate::platform::linux::sync_drm_capture_to_service(drm_capture_was_on).await;
                                if let Err(error) = result {
                                    hbb_common::throttled_log!(API_LOG_INTERVAL, error, "Strategy update rejected: {error}");
                                    continue;
                                }
                                log::info!("strategy updated");
                            }
                        }
                        if let Some(rsp_modified_at) = rsp.remove("modified_at") {
                            if let Ok(rsp_modified_at) = serde_json::from_value::<i64>(rsp_modified_at) {
                                if rsp_modified_at != modified_at {
                                    LocalConfig::set_option("strategy_timestamp".to_string(), rsp_modified_at.to_string());
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// A client kept after a whole non-5xx response, so it may hold a pooled connection that has died
/// since.
#[cfg(not(any(target_os = "ios")))]
struct KeptHttpClient {
    // What the client was built from.
    proxy: Option<config::Socks5Server>,
    tls_type: u8,
    danger_accept_invalid_cert: bool,
    client: reqwest::Client,
}

/// `crate::post_request`, with its HTTP attempt made on a client that outlives the call, so that
/// a request goes out on the connection the previous one left open. A client built for one
/// request starts with an empty pool: every heartbeat resolved the API host and connected again.
///
/// The connection is driven by the runtime that opened it, so `kept` must live and die with the
/// runtime of its caller.
#[cfg(not(any(target_os = "ios")))]
async fn post_request_kept(
    kept: &mut Option<KeptHttpClient>,
    url: String,
    body: String,
) -> hbb_common::ResultType<String> {
    use crate::{
        common::{post_request_via_tcp_proxy, with_tcp_proxy_fallback},
        hbbs_http::{create_http_client_async, get_url_for_tls},
    };
    use hbb_common::{
        anyhow::{anyhow, Error},
        tls::{get_cached_tls_accept_invalid_cert, get_cached_tls_type},
    };

    let proxy = Config::get_socks();
    let tls_url = get_url_for_tls(&url, &proxy);
    let tls = get_cached_tls_type(tls_url).zip(get_cached_tls_accept_invalid_cert(tls_url));
    // Finding out the TLS settings of a server stays with `post_request`.
    let Some((tls_type, danger_accept_invalid_cert)) = tls else {
        *kept = None;
        return crate::post_request(url, body, "").await;
    };
    let http = async {
        let fits = matches!(kept, Some(k) if k.proxy == proxy && k.tls_type == tls_type as u8
            && k.danger_accept_invalid_cert == danger_accept_invalid_cert);
        // The client is taken for the request and kept again only after a good answer, so after a
        // failure or a 5xx the next request starts from scratch, as every request used to.
        let (client, reused) = match kept.take().filter(|_| fits) {
            Some(kept) => (kept.client, true),
            None => (
                create_http_client_async(tls_type, danger_accept_invalid_cert),
                false,
            ),
        };
        let post = |client: &reqwest::Client| {
            client
                .post(&url)
                .header("Content-Type", "application/json")
                .body(body.clone())
                .timeout(Duration::from_secs(12))
                .send()
        };
        let (client, response) = match post(&client).await {
            Ok(response) => (client, response),
            // A kept client's pooled connection may be all that failed: try once on a new client.
            Err(e) if reused => {
                log::trace!("kept connection failed, trying a new one: {e:?}");
                let client = create_http_client_async(tls_type, danger_accept_invalid_cert);
                let response = post(&client).await.map_err(|e| anyhow!("{:?}", e))?;
                (client, response)
            }
            Err(e) => return Err(anyhow!("{:?}", e)),
        };
        let status = response.status().as_u16();
        let text = response.text().await?;
        // A proxy the API name no longer points to can keep answering 5xx on this connection, and
        // a client built after the proxy setting changed during the request would not match it.
        if status < 500 && Config::get_socks() == proxy {
            *kept = Some(KeptHttpClient {
                proxy,
                tls_type: tls_type as u8,
                danger_accept_invalid_cert,
                client,
            });
        }
        Ok::<_, Error>((status, text))
    };
    let tcp = post_request_via_tcp_proxy(&url, &body, "");
    with_tcp_proxy_fallback(&url, "POST", http, tcp).await
}

fn heartbeat_url() -> String {
    let url = crate::common::get_api_server(
        Config::get_option("api-server"),
        Config::get_option("custom-rendezvous-server"),
    );
    if url.is_empty() || crate::is_public(&url) {
        return "".to_owned();
    }
    format!("{}/api/heartbeat", url)
}

const BLOCKED_CONFIG_OPTIONS: &[&str] = &[
    // Server endpoints and trust.
    keys::OPTION_CUSTOM_RENDEZVOUS_SERVER,
    "rendezvous-servers",
    keys::OPTION_API_SERVER,
    keys::OPTION_RELAY_SERVER,
    keys::OPTION_KEY,
    keys::OPTION_ICE_SERVERS,
    // Transport security.
    keys::OPTION_ALLOW_INSECURE_TLS_FALLBACK,
    keys::OPTION_ALLOW_WEBSOCKET,
    keys::OPTION_WEBSOCKET_PORT,
    // Authentication and credentials.
    "2fa",
    "bot",
    keys::OPTION_PRESET_ADDRESS_BOOK_PASSWORD,
    keys::OPTION_ENABLE_TRUSTED_DEVICES,
    keys::OPTION_TRUSTED_DEVICE_EXPIRATION,
    // Deployment and address book metadata.
    keys::OPTION_PRESET_ADDRESS_BOOK_NAME,
    keys::OPTION_PRESET_ADDRESS_BOOK_TAG,
    keys::OPTION_PRESET_ADDRESS_BOOK_ALIAS,
    keys::OPTION_PRESET_ADDRESS_BOOK_NOTE,
    keys::OPTION_PRESET_DEVICE_NAME,
    keys::OPTION_PRESET_DEVICE_USERNAME,
    keys::OPTION_PRESET_NOTE,
    // Recording location and service state.
    keys::OPTION_WINDOWS_SERVICE_VIDEO_SAVE_DIRECTORY,
    "stop-service",
    "reg_recovery",
];

fn filter_config_options(options: &mut HashMap<String, String>) {
    let rejected: Vec<_> = BLOCKED_CONFIG_OPTIONS
        .iter()
        .copied()
        .filter(|key| options.contains_key(*key))
        .collect();
    if !rejected.is_empty() {
        hbb_common::throttled_log!(
            crate::common::API_LOG_INTERVAL,
            warn,
            "Rejected heartbeat strategy options: {rejected:?}"
        );
    }
    options.retain(|key, _| !BLOCKED_CONFIG_OPTIONS.contains(&key.as_str()));
}

async fn handle_config_options(
    mut config_options: HashMap<String, String>,
) -> hbb_common::ResultType<()> {
    filter_config_options(&mut config_options);
    let mut options = Config::get_options();
    let default_settings = config::DEFAULT_SETTINGS.read().unwrap().clone();
    config_options
        .iter()
        .map(|(k, v)| {
            // Priority: user config > default advanced options.
            // Only when default advanced options are also empty, remove user option (fallback to built-in default);
            // otherwise insert an empty value so user config remains present.
            if v.is_empty() && default_settings.get(k).map_or("", |v| v).is_empty() {
                options.remove(k);
            } else {
                options.insert(k.to_string(), v.to_string());
            }
        })
        .count();
    if crate::trusted_devices::config::changes_authentication(&options) {
        let current = Config::get_options();
        let mut non_auth_options = options.clone();
        for key in [
            "2fa",
            keys::OPTION_ENABLE_TRUSTED_DEVICES,
            keys::OPTION_TRUSTED_DEVICE_EXPIRATION,
        ] {
            match current.get(key) {
                Some(value) => {
                    non_auth_options.insert(key.to_owned(), value.clone());
                }
                None => {
                    non_auth_options.remove(key);
                }
            }
        }
        // Authentication update failures must not block unrelated strategy options.
        Config::set_options(non_auth_options);
        return crate::trusted_devices::config::update_options(options).await;
    }
    Config::set_options(options);
    Ok(())
}

#[allow(unused)]
#[cfg(not(any(target_os = "ios")))]
pub fn is_pro() -> bool {
    PRO.lock().unwrap().clone()
}

// Fire-and-forget by design: the switch flow must not block on this POST.
// If the device clock is outside the server's accepted window, the server
// returns its current Unix time and this task re-signs and retries once.
#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn register_switch_grant(switch_uuid: String) {
    tokio::spawn(async move {
        let api_server = crate::common::get_api_server(
            Config::get_option("api-server"),
            Config::get_option("custom-rendezvous-server"),
        );
        if api_server.is_empty() || crate::is_public(&api_server) {
            return;
        }
        use hbb_common::sodiumoxide::crypto::{hash::sha256, sign};
        let switch_code = crate::encode64(sha256::hash(switch_uuid.as_bytes()).0);
        let switch_code_verifier = switch_code_verifier(&switch_code);
        let timestamp = (hbb_common::get_time() / 1000).to_string();
        let id = Config::get_id();
        let kp = Config::get_key_pair();
        let Some(sk) = sign::SecretKey::from_slice(&kp.0) else {
            log::error!("Failed to register switch grant: no device key");
            return;
        };
        let url = format!("{}/api/switch-grant", api_server);
        let mut timestamp = timestamp;
        for attempt in 0..2 {
            let signature = sign::sign_detached(
                &switch_grant_signed_msg(&id, &switch_code_verifier, &timestamp),
                &sk,
            );
            let body = json!({
                "id": &id,
                "switch_code_verifier": &switch_code_verifier,
                "timestamp": &timestamp,
                "signature": crate::encode64(signature.to_bytes()),
            })
            .to_string();
            let response = match crate::post_request(url.clone(), body, "").await {
                Ok(response) => response,
                Err(e) => {
                    log::error!("Failed to register switch grant: {}", e);
                    return;
                }
            };
            let response = match serde_json::from_str::<Value>(&response) {
                Ok(response) => response,
                Err(e) => {
                    log::error!("Failed to register switch grant: invalid response: {}", e);
                    return;
                }
            };
            match response.get("accepted").and_then(Value::as_bool) {
                Some(true) => return,
                Some(false) => {}
                None => {
                    log::error!("Failed to register switch grant: missing accepted response");
                    return;
                }
            }
            let Some(server_time) = response["server_time"].as_i64() else {
                log::error!("Failed to register switch grant: rejected by server");
                return;
            };
            if attempt == 0 {
                log::warn!("Switch grant timestamp rejected, retrying with server time");
                timestamp = server_time.to_string();
            } else {
                log::error!("Failed to register switch grant after retrying with server time");
            }
        }
    });
}

#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn switch_code_verifier(switch_code: &str) -> String {
    use hbb_common::sodiumoxide::crypto::hash::sha256;

    let prefix = b"switch-grant-verifier\0";
    let mut msg = Vec::with_capacity(prefix.len() + switch_code.len());
    msg.extend_from_slice(prefix);
    msg.extend_from_slice(switch_code.as_bytes());
    crate::encode64(sha256::hash(&msg).0)
}

#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn switch_grant_signed_msg(id: &str, switch_code_verifier: &str, timestamp: &str) -> Vec<u8> {
    let mut msg =
        Vec::with_capacity(13 + id.len() + 1 + switch_code_verifier.len() + 1 + timestamp.len());
    msg.extend_from_slice(b"switch-grant\0");
    msg.extend_from_slice(id.as_bytes());
    msg.push(0);
    msg.extend_from_slice(switch_code_verifier.as_bytes());
    msg.push(0);
    msg.extend_from_slice(timestamp.as_bytes());
    msg
}

#[cfg(all(
    test,
    feature = "flutter",
    not(any(target_os = "android", target_os = "ios"))
))]
mod tests {
    use super::{switch_code_verifier, switch_grant_signed_msg};

    #[test]
    fn test_switch_code_verifier_is_not_raw_switch_code() {
        let switch_code = "code-abc";
        let verifier = switch_code_verifier(switch_code);
        assert_ne!(verifier, switch_code);
        assert_eq!(verifier, switch_code_verifier(switch_code));
        assert_eq!(
            verifier,
            "dMIn3uiPe77XodFB5IKi7PrKJ7l7+zVquNn0ObSaHQc="
        );
    }

    #[test]
    fn test_switch_grant_signed_msg_layout() {
        let expected: Vec<u8> = [
            &b"switch-grant\0"[..],
            b"id1",
            b"\0",
            b"c1",
            b"\0",
            b"1700000000",
        ]
        .concat();
        assert_eq!(switch_grant_signed_msg("id1", "c1", "1700000000"), expected);
    }
}

#[cfg(test)]
mod heartbeat_tests {
    use super::{
        config::OVERWRITE_SETTINGS, idle_heartbeat_due, idle_heartbeat_interval, keys, Instant,
    };

    #[tokio::test(start_paused = true)]
    async fn switching_api_bypasses_the_idle_interval() {
        let url = "https://a.example/api/heartbeat";
        let last_sent = (url.to_owned(), Instant::now());
        tokio::time::advance(super::TIME_CONN).await;
        assert!(!idle_heartbeat_due(url, Some(&last_sent)));
        assert!(idle_heartbeat_due(
            "https://b.example/api/heartbeat",
            Some(&last_sent)
        ));
    }

    #[test]
    fn configured_idle_heartbeat_interval() {
        let key = keys::OPTION_API_IDLE_HEARTBEAT_INTERVAL_SECONDS;
        let actual = ["", "invalid", "10", "60", "600"].map(|value| {
            OVERWRITE_SETTINGS
                .write()
                .unwrap()
                .insert(key.into(), value.into());
            idle_heartbeat_interval().as_secs()
        });
        OVERWRITE_SETTINGS.write().unwrap().remove(key);
        assert_eq!(actual, [15, 15, 15, 60, 300]);
    }
}

#[cfg(test)]
mod strategy_tests {
    use super::{filter_config_options, HashMap};

    #[test]
    fn strategy_cannot_replace_or_clear_server_trust_and_credentials() {
        for value in ["attacker", "Y", "N", ""] {
            let mut options = [
                "custom-rendezvous-server",
                "rendezvous-servers",
                "api-server",
                "relay-server",
                "key",
                "ice-servers",
                "allow-insecure-tls-fallback",
                "allow-websocket",
                "websocket-port",
                "2fa",
                "bot",
                "preset-address-book-password",
                "enable-trusted-devices",
                "trusted-device-expiration-days",
                "preset-address-book-name",
                "preset-address-book-tag",
                "preset-address-book-alias",
                "preset-address-book-note",
                "preset-device-name",
                "preset-device-username",
                "preset-note",
                "windows-service-video-save-directory",
                "stop-service",
                "reg_recovery",
            ]
            .into_iter()
            .map(|key| (key.to_owned(), value.to_owned()))
            .collect::<HashMap<_, _>>();
            options.insert("enable-clipboard".to_owned(), "N".to_owned());
            options.insert("allow-auto-disconnect".to_owned(), String::new());
            filter_config_options(&mut options);
            assert_eq!(
                options,
                HashMap::from([
                    ("enable-clipboard".to_owned(), "N".to_owned()),
                    ("allow-auto-disconnect".to_owned(), String::new()),
                ])
            );
        }
    }

    #[test]
    fn existing_and_unknown_policy_options_are_preserved() {
        let policy_keys = [
            // Existing server strategy options.
            "access-mode",
            "enable-keyboard",
            "enable-remote-printer",
            "enable-clipboard",
            "enable-file-transfer",
            "enable-audio",
            "enable-terminal",
            "enable-tunnel",
            "enable-remote-restart",
            "enable-record-session",
            "enable-block-input",
            "enable-privacy-mode",
            "enable-camera",
            "allow-remote-config-modification",
            "approve-mode",
            "verification-method",
            "temporary-password-length",
            "allow-numeric-one-time-password",
            "allow-hide-cm",
            "enable-lan-discovery",
            "direct-server",
            "direct-access-port",
            "whitelist",
            "ip-blacklist",
            "id-whitelist",
            "allow-auto-disconnect",
            "auto-disconnect-timeout",
            "allow-remove-wallpaper",
            // Security policy controls.
            "allow-only-conn-window-open",
            "allow-scope-violation-close",
            "allow-scope-violation-alarm",
            // Future strategy option.
            "future-strategy-option",
        ];
        for value in ["Y", "N", ""] {
            let mut options: HashMap<_, _> = policy_keys
                .into_iter()
                .map(|key| (key.to_owned(), value.to_owned()))
                .collect();
            let expected = options.clone();
            filter_config_options(&mut options);
            assert_eq!(options, expected);
        }
    }
}

#[cfg(all(test, not(target_os = "ios")))]
mod kept_client_tests {
    use super::post_request_kept;
    use hbb_common::tokio::{
        self,
        io::{AsyncReadExt, AsyncWriteExt},
        net::TcpListener,
    };
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    };

    /// An HTTP server that answers `{}` to the first `answers` requests of a connection and
    /// hangs up on the next one. Returns its URL and the number of connections it has accepted.
    async fn http_stub(answers: usize) -> (String, Arc<AtomicUsize>) {
        http_stub_answering(answers, b"HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\n{}").await
    }

    /// `http_stub`, answering with `response`.
    async fn http_stub_answering(
        answers: usize,
        response: &'static [u8],
    ) -> (String, Arc<AtomicUsize>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/api/heartbeat", listener.local_addr().unwrap());
        let accepted = Arc::new(AtomicUsize::new(0));
        let counter = accepted.clone();
        tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                counter.fetch_add(1, Ordering::SeqCst);
                tokio::spawn(async move {
                    let mut received = Vec::new();
                    let mut buf = [0u8; 1024];
                    let mut answered = 0;
                    loop {
                        // A whole request is its head plus the body length the head announces.
                        let head_end = received.windows(4).position(|w| w == b"\r\n\r\n");
                        if let Some(head_end) = head_end {
                            let head = String::from_utf8_lossy(&received[..head_end]);
                            let body_len = head
                                .lines()
                                .filter_map(|line| line.split_once(':'))
                                .find(|(name, _)| name.eq_ignore_ascii_case("content-length"))
                                .and_then(|(_, value)| value.trim().parse::<usize>().ok())
                                .unwrap_or(0);
                            let request_len = head_end + 4 + body_len;
                            if received.len() >= request_len {
                                if answered == answers {
                                    return;
                                }
                                answered += 1;
                                received.drain(..request_len);
                                if stream.write_all(response).await.is_err() {
                                    return;
                                }
                                continue;
                            }
                        }
                        match stream.read(&mut buf).await {
                            Ok(n) if n > 0 => received.extend_from_slice(&buf[..n]),
                            _ => return,
                        }
                    }
                });
            }
        });
        (url, accepted)
    }

    #[tokio::test]
    async fn heartbeats_share_one_connection() {
        let (url, accepted) = http_stub(usize::MAX).await;
        let mut kept = None;
        for _ in 0..3 {
            let response = post_request_kept(&mut kept, url.clone(), "{}".to_owned()).await;
            assert_eq!(response.unwrap(), "{}");
        }
        assert_eq!(accepted.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn a_server_that_never_answers_gets_one_attempt() {
        let (url, accepted) = http_stub(0).await;
        let mut kept = None;
        assert!(post_request_kept(&mut kept, url, "{}".to_owned())
            .await
            .is_err());
        assert_eq!(accepted.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn a_5xx_answer_moves_the_next_request_to_a_new_connection() {
        let response = b"HTTP/1.1 502 Bad Gateway\r\ncontent-length: 0\r\n\r\n";
        let (url, accepted) = http_stub_answering(usize::MAX, response).await;
        let mut kept = None;
        for _ in 0..2 {
            post_request_kept(&mut kept, url.clone(), "{}".to_owned())
                .await
                .unwrap();
        }
        assert_eq!(accepted.load(Ordering::SeqCst), 2);
    }

    #[tokio::test]
    async fn a_heartbeat_survives_a_connection_the_server_dropped() {
        let (url, accepted) = http_stub(1).await;
        let mut kept = None;
        for _ in 0..2 {
            let response = post_request_kept(&mut kept, url.clone(), "{}".to_owned()).await;
            assert_eq!(response.unwrap(), "{}");
        }
        assert_eq!(accepted.load(Ordering::SeqCst), 2);
    }
}
