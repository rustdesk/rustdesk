use super::TerminalUserToken;
use crate::platform::linux::terminal;
use hbb_common::ResultType;

const DESKTOP_REQUIRED: &str = "Remote terminal access requires an active desktop session";

pub(super) async fn fill_token(token: &mut Option<TerminalUserToken>) -> Option<&'static str> {
    *token = token_from_session_check(terminal::is_allowed().await);
    token.is_none().then_some(DESKTOP_REQUIRED)
}

fn token_from_session_check(result: ResultType<bool>) -> Option<TerminalUserToken> {
    let allowed = result.unwrap_or_else(|err| {
        const LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(60);
        hbb_common::throttled_log!(
            LOG_INTERVAL,
            warn,
            "Could not verify the root terminal session with loginctl: {err}"
        );
        false
    });
    allowed.then_some(TerminalUserToken::SelfUser)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_an_allowed_session_gets_a_token() {
        assert!(matches!(
            token_from_session_check(Ok(true)),
            Some(TerminalUserToken::SelfUser)
        ));
        assert!(token_from_session_check(Ok(false)).is_none());
        assert!(
            token_from_session_check(Err(hbb_common::anyhow::anyhow!("logind unavailable")))
                .is_none()
        );
    }
}
