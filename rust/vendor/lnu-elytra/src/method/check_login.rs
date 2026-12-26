use crate::{
    Client, Error, def,
    error::R,
    utils::{ToHtml, UseInputValue},
};

impl Client {
    pub async fn check_login(&self) -> R<String> {
        // Local change 2026-12-24. Only a recognizable login form should
        // trigger the desktop client's optional password retry.
        let response = self.get(def::LOGIN_URL)?.send().await?.error_for_status()?;
        if !response.status().is_success() {
            return Err(Error::Missing("登录检查响应".into()));
        }
        let doc = response._doc().await?;
        if let Ok(user) = doc.use_val(&def::S_SESSION_USER_KEY)
            && !user.trim().is_empty()
        {
            return Ok(user.to_owned());
        }
        if doc
            .use_val(&def::S_CSRFTOKEN)
            .is_ok_and(|v| !v.trim().is_empty())
        {
            return Err(Error::LoginFailed);
        }
        Err(Error::Missing("登录状态".into()))
    }
}
