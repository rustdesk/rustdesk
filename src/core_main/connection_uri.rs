pub(super) fn password_param(password: &str) -> String {
    url::form_urlencoded::Serializer::new(String::new())
        .append_pair("password", password)
        .finish()
}

#[cfg(test)]
mod tests {
    #[test]
    fn forwarded_password_preserves_special_characters() {
        let password = "#a+b&%20 §";
        let param = super::password_param(password);
        let uri = url::Url::parse(&format!("rustdesk://connect/127.0.0.1:21118?{param}")).unwrap();
        assert_eq!(
            uri.query_pairs().collect::<Vec<_>>(),
            [("password".into(), password.into())]
        );
    }
}
