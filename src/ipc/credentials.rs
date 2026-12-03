use super::Data;
use hbb_common::{
    anyhow::{anyhow, ensure},
    config::Config2,
    password_security::decrypt_str_or_original,
    sha2::{Digest, Sha256},
    sodiumoxide::utils::memcmp,
    ResultType,
};
use serde_derive::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    io::ErrorKind,
    sync::Mutex,
    time::{Duration, Instant},
};

pub(super) const REQUIRED: &str = "Authentication Required";
const CONFIG_ENCRYPTION_VERSION: &str = "00";

#[derive(Deserialize)]
struct SettingsPin {
    unlock_pin: Option<String>,
}

pub(super) fn is_credential_key(key: &str) -> bool {
    matches!(key, "permanent-password" | "salt" | "unlock-pin")
}

pub(super) fn startup_pin() -> ResultType<String> {
    // The user main process and its GUI share this file, but have separate caches.
    let file = match std::fs::read_to_string(Config2::file()) {
        Err(err) if err.kind() == ErrorKind::NotFound => return Ok(String::new()),
        result => result?,
    };
    let stored: SettingsPin =
        hbb_common::toml::from_str(&file).map_err(|_| anyhow!("Invalid user settings file"))?;
    let stored = stored.unlock_pin.unwrap_or_default();
    Ok(decrypt_str_or_original(&stored, CONFIG_ENCRYPTION_VERSION).0)
}

pub(super) fn verified_snapshot(
    snapshot: Config2,
    candidate: &str,
    approvals: &Mutex<Approvals>,
) -> ResultType<Config2> {
    // The policy-filtered getter can hide a PIN that is still present in this snapshot.
    let pin: SettingsPin = serde_json::from_value(serde_json::to_value(&snapshot)?)?;
    let pin = pin
        .unlock_pin
        .ok_or_else(|| anyhow!("Missing PIN field in settings snapshot"))?;
    ensure!(
        pin.is_empty()
            || (!candidate.is_empty() && approvals.lock().unwrap().check_pin(candidate, &pin)?),
        "{REQUIRED}"
    );
    Ok(snapshot)
}

pub(super) fn requires_approval(data: &Data) -> bool {
    match data {
        Data::Config((key, Some(_))) => is_credential_key(key),
        Data::Config((key, None)) => key == "unlock-pin",
        Data::SyncConfig(_) => true,
        _ => false,
    }
}

pub(super) type Grant = [u8; 32];

pub(super) fn digest(token: &Grant) -> Grant {
    Sha256::digest(token).into()
}

#[derive(Clone, Serialize, Deserialize)]
pub struct PinProof {
    pub(super) candidate: String,
    pub(super) grant: Option<Grant>,
}

// The credential writer stores only the digest, scoped to the UID that unlocked Security.
#[derive(Default)]
pub(super) struct Approvals {
    grants: HashMap<(u32, Grant), Instant>,
    last_failed_pin: Option<Instant>,
}

const PIN_RETRY: Duration = Duration::from_secs(1);
const IDLE_TIMEOUT: Duration = Duration::from_secs(30 * 60);
const MAX_GRANTS: usize = 16;

impl Approvals {
    fn check_pin(&mut self, candidate: &str, existing: &str) -> ResultType<bool> {
        let now = Instant::now();
        ensure!(
            !self
                .last_failed_pin
                .is_some_and(|last| now - last < PIN_RETRY),
            "Too frequent"
        );
        let valid = !existing.is_empty() && memcmp(candidate.as_bytes(), existing.as_bytes());
        if !valid {
            self.last_failed_pin = Some(now);
        }
        Ok(valid)
    }

    pub(super) fn verify_pin(
        &mut self,
        uid: u32,
        proof: &PinProof,
        existing: &str,
    ) -> ResultType<bool> {
        if !self.check_pin(&proof.candidate, existing)? {
            return Ok(false);
        }
        if let Some(key) = proof.grant {
            ensure!(self.approve(uid, key, Instant::now()), "Please try later");
        }
        Ok(true)
    }

    pub(super) fn approve(&mut self, uid: u32, grant: Grant, now: Instant) -> bool {
        self.grants.retain(|_, deadline| *deadline > now);
        if self.grants.len() >= MAX_GRANTS && !self.grants.contains_key(&(uid, grant)) {
            return false;
        }
        self.grants.insert((uid, grant), now + IDLE_TIMEOUT);
        true
    }

    pub(super) fn is_active(&self, uid: u32, token: &Grant, now: Instant) -> bool {
        self.grants
            .get(&(uid, digest(token)))
            .is_some_and(|deadline| *deadline > now)
    }

    pub(super) fn authenticate(&mut self, uid: u32, token: &Grant, now: Instant) -> bool {
        let Some(deadline) = self.grants.get_mut(&(uid, digest(token))) else {
            return false;
        };
        if *deadline <= now {
            return false;
        }
        *deadline = now + IDLE_TIMEOUT;
        true
    }
}

#[cfg(test)]
pub(super) fn enter_pin_test_profile(test: &str) -> bool {
    use hbb_common::config::APP_NAME;
    use std::{env, fs, process::Command};

    const PROFILE: &str = "RUSTDESK_TEST_STARTUP_PIN_PROFILE";
    let test_dir = |id: uuid::Uuid| env::temp_dir().join(format!("rd-pin-{id}"));
    let Ok(id) = env::var(PROFILE) else {
        let id = uuid::Uuid::new_v4();
        let dir = test_dir(id);
        fs::create_dir(&dir).unwrap();
        let status = Command::new(env::current_exe().unwrap())
            .args(["--exact", test, "--nocapture"])
            .env(PROFILE, id.to_string())
            .status();
        let used = fs::read_dir(&dir).unwrap().next().is_some();
        fs::remove_dir_all(dir).unwrap();
        assert!(status.unwrap().success() && used);
        return false;
    };
    let dir = test_dir(uuid::Uuid::parse_str(&id).unwrap());
    *APP_NAME.write().unwrap() = dir.join("settings").to_str().unwrap().to_owned();
    assert_eq!(Config2::file().parent(), Some(dir.as_path()));
    true
}

#[cfg(test)]
#[path = "settings_sync_tests.rs"]
mod sync_tests;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gui_startup_preserves_a_pin_rotated_by_an_administrator() {
        use hbb_common::config::{store_path, Config};
        use std::{env, fs, process::Command};

        const ADMIN: &str = "RUSTDESK_TEST_STARTUP_PIN_ADMIN";
        const TEST: &str =
            "ipc::credentials::tests::gui_startup_preserves_a_pin_rotated_by_an_administrator";
        if !enter_pin_test_profile(TEST) {
            return;
        }
        let response = Config2::file().with_extension("snapshot");
        if env::var_os(ADMIN).is_some() {
            Config::set_unlock_pin("rotated-test-pin");
            store_path(response, Config2::get_for_sync().unwrap()).unwrap();
            return;
        }

        Config::set_unlock_pin("old-test-pin");
        assert!(Command::new(env::current_exe().unwrap())
            .args(["--exact", TEST])
            .env(ADMIN, "1")
            .status()
            .unwrap()
            .success());
        Config::set_option("adaptive-bitrate".into(), "N".into());
        assert_eq!(startup_pin().unwrap(), "rotated-test-pin");
        let host = hbb_common::toml::from_str(&fs::read_to_string(&response).unwrap()).unwrap();
        let proof = startup_pin().unwrap();
        assert_eq!(
            proof, "rotated-test-pin",
            "startup must use the administrator's saved PIN"
        );
        Config2::set(verified_snapshot(host, &proof, &Mutex::default()).unwrap());
        Config::set_option("pin-test-setting".into(), "Y".into());
        assert_eq!(startup_pin().unwrap(), "rotated-test-pin");
    }

    #[test]
    fn a_snapshot_with_a_pin_requires_its_own_pin() {
        let pinless = Config2::default();
        let protected: Config2 =
            serde_json::from_value(serde_json::json!({"unlock_pin": "current-test-pin"})).unwrap();
        let approvals = Mutex::default();
        assert!(verified_snapshot(pinless, "", &approvals).is_ok());
        assert!(verified_snapshot(protected.clone(), "", &approvals).is_err());
        assert!(verified_snapshot(protected.clone(), "current-test-pin", &approvals).is_ok());
        assert!(verified_snapshot(protected, "old-test-pin", &approvals).is_err());
    }

    #[test]
    fn only_an_approved_secret_authorizes_a_credential_write() {
        let now = Instant::now();
        let uid = 1000;
        let token = [42; 32];
        let grant = digest(&token);
        let mut approvals = Approvals::default();
        assert!(!approvals.authenticate(uid, &token, now));
        assert!(approvals.approve(uid, grant, now));
        assert!(!approvals.authenticate(uid + 1, &token, now));
        assert!(!approvals.authenticate(uid, &grant, now));
        assert!(approvals.authenticate(uid, &token, now));
        let next_write = now + IDLE_TIMEOUT / 2;
        assert!(approvals.authenticate(uid, &token, next_write));
        assert!(approvals.is_active(uid, &token, next_write + IDLE_TIMEOUT / 2));
        assert!(!approvals.authenticate(uid, &token, next_write + IDLE_TIMEOUT));
    }

    #[test]
    fn only_a_security_unlock_with_the_existing_pin_grants_writes() {
        let uid = 1000;
        let token = [42; 32];
        for (candidate, key, accepted, can_write) in [
            ("wrong", Some(digest(&token)), false, false),
            ("existing", None, true, false),
            ("existing", Some(digest(&token)), true, true),
        ] {
            let mut approvals = Approvals::default();
            let proof = PinProof {
                candidate: candidate.into(),
                grant: key,
            };
            assert_eq!(
                approvals.verify_pin(uid, &proof, "existing").unwrap(),
                accepted
            );
            assert_eq!(
                approvals.authenticate(uid, &token, Instant::now()),
                can_write
            );
        }
    }

    #[test]
    fn credential_writes_and_raw_pin_reads_require_approval() {
        let locked = requires_approval;
        for key in ["permanent-password", "salt", "unlock-pin"] {
            for value in ["new value", ""] {
                assert!(locked(&Data::Config((key.into(), Some(value.into())))));
            }
        }
        assert!(locked(&Data::Config(("unlock-pin".into(), None))));
        assert!(locked(&Data::SyncConfig(Some(Box::default()))));
        assert!(locked(&Data::SyncConfig(None)));
        assert!(!locked(&Data::Config(("salt".into(), None))));
        assert!(!locked(&Data::Options(None)));
        assert!(!locked(&Data::Socks(None)));
    }
}
