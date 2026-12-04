use super::TerminalUserToken;
use hbb_common::ResultType;

pub(super) const LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(60);
const DESKTOP_REQUIRED: &str = "Remote terminal access requires an active desktop session";

pub(super) async fn fill_token(token: &mut Option<TerminalUserToken>) -> Option<&'static str> {
    apply_session_check(token, crate::platform::linux::terminal::is_allowed().await)
}

fn apply_session_check(
    token: &mut Option<TerminalUserToken>,
    result: ResultType<bool>,
) -> Option<&'static str> {
    let error = match result {
        Ok(true) => None,
        Ok(false) => Some(DESKTOP_REQUIRED),
        Err(err) => {
            hbb_common::throttled_log!(
                LOG_INTERVAL,
                warn,
                "Could not verify the root terminal session: {err:#}"
            );
            Some("Failed to get user token.")
        }
    };
    *token = error.is_none().then_some(TerminalUserToken::SelfUser);
    error
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_an_allowed_session_gets_a_token() {
        let mut token = None;
        assert_eq!(apply_session_check(&mut token, Ok(true)), None);
        assert!(matches!(token, Some(TerminalUserToken::SelfUser)));
        assert_eq!(
            apply_session_check(&mut token, Ok(false)),
            Some(DESKTOP_REQUIRED)
        );
        assert!(token.is_none());

        let mut token = Some(TerminalUserToken::SelfUser);
        let fault = Err(hbb_common::anyhow::anyhow!("logind unavailable"));
        assert_eq!(
            apply_session_check(&mut token, fault),
            Some("Failed to get user token.")
        );
        assert!(token.is_none());
    }
}
