use std::sync::Mutex;

use base::{
    config::keys,
    message_proto::LoginRequest,
};
use hbb_common::{
    config::{Config, LocalConfig},
    get_time,
};

lazy_static::lazy_static! {
    static ref ANDROID_INVITE_LOCK: Mutex<()> = Mutex::new(());
}

fn bare_peer_id(id: &str) -> &str {
    id.split('@').next().unwrap_or(id)
}

fn matching_invite(lr: &LoginRequest) -> Option<serde_json::Value> {
    let raw = LocalConfig::get_option(keys::OPTION_ANDROID_INVITE);
    let invite = serde_json::from_str::<serde_json::Value>(&raw).ok()?;
    let android_id = invite.get("android_id")?.as_str()?;
    let expires_ms = invite.get("expires_ms")?.as_i64()?;
    let nonce = invite.get("nonce")?.as_str()?;
    let scope = invite.get("scope")?.as_str()?;

    if android_id.is_empty()
        || nonce.len() < 16
        || scope != "remote"
        || expires_ms <= get_time()
        || expires_ms > get_time() + 10 * 60 * 1000
        || lr.union.is_some()
        || lr.android_invite_nonce.is_empty()
        || lr.android_invite_nonce != nonce
        || bare_peer_id(android_id) != bare_peer_id(&Config::get_id())
    {
        return None;
    }
    Some(invite)
}

pub fn claim_android_invite(lr: &LoginRequest) -> bool {
    let _guard = match ANDROID_INVITE_LOCK.lock() {
        Ok(guard) => guard,
        Err(poisoned) => poisoned.into_inner(),
    };
    let Some(invite) = matching_invite(lr) else {
        return false;
    };
    let controller_id = invite
        .get("controller_id")
        .and_then(|value| value.as_str())
        .unwrap_or("");
    if !controller_id.is_empty()
        && bare_peer_id(controller_id) != bare_peer_id(&lr.my_id)
    {
        return false;
    }

    if controller_id.is_empty() {
        let mut claimed = invite;
        claimed["controller_id"] = serde_json::Value::String(lr.my_id.clone());
        LocalConfig::set_option(
            keys::OPTION_ANDROID_INVITE.to_owned(),
            claimed.to_string(),
        );
    }
    true
}

pub fn consume_android_invite(lr: &LoginRequest) -> bool {
    let _guard = match ANDROID_INVITE_LOCK.lock() {
        Ok(guard) => guard,
        Err(poisoned) => poisoned.into_inner(),
    };
    if !claim_android_invite_unlocked(lr) {
        return false;
    }
    LocalConfig::set_option(keys::OPTION_ANDROID_INVITE.to_owned(), String::new());
    true
}

fn claim_android_invite_unlocked(lr: &LoginRequest) -> bool {
    let Some(invite) = matching_invite(lr) else {
        return false;
    };
    let controller_id = invite
        .get("controller_id")
        .and_then(|value| value.as_str())
        .unwrap_or("");
    controller_id.is_empty()
        || bare_peer_id(controller_id) == bare_peer_id(&lr.my_id)
}
