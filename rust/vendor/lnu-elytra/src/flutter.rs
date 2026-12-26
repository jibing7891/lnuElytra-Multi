use delegate::delegate;

pub struct FClient(crate::Client);

// Local change 2026-12-24. Never include serialized session data in errors.
fn session_error() -> FError {
    FError {
        error: "无法保存或恢复登录状态".to_owned(),
        kind: FErrorKind::CookieError,
    }
}

pub struct FError {
    pub error: String,
    pub kind: FErrorKind,
}

pub enum FErrorKind {
    LoginFailed,
    NotyetStarted,
    JxbNotFound,
    Missing,
    Rsa,
    Reqwest,
    UrlParseError,
    Base64Decode,
    CookieError,
    #[cfg(feature = "converter")]
    ConverterError,
}

impl From<crate::Error> for FError {
    fn from(e: crate::Error) -> Self {
        Self {
            error: format!("{e:?}"),
            kind: match e {
                crate::Error::LoginFailed => FErrorKind::LoginFailed,
                crate::Error::NotyetStarted => FErrorKind::NotyetStarted,
                crate::Error::JxbNotFound(_) => FErrorKind::JxbNotFound,
                crate::Error::Missing(_) => FErrorKind::Missing,
                crate::Error::Rsa(_) => FErrorKind::Rsa,
                crate::Error::Reqwest(_) => FErrorKind::Reqwest,
                crate::Error::UrlParseError(_) => FErrorKind::UrlParseError,
                crate::Error::Base64Decode(_) => FErrorKind::Base64Decode,
                crate::Error::CookieError(_) => FErrorKind::CookieError,
                #[cfg(feature = "converter")]
                crate::Error::ConverterError(_) => FErrorKind::ConverterError,
            },
        }
    }
}

impl FClient {
    /// flutter_rust_bridge:sync
    pub fn new() -> Self {
        Self(crate::Client::new())
    }

    pub fn new_with_base(backend: &str) -> Result<Self, FError> {
        let backend: Result<_, FError> = url::Url::parse(backend)
            .map_err(crate::Error::UrlParseError)
            .map_err(Into::into);

        Ok(Self(crate::Client::new_with_base(backend?)))
    }

    /// Keep this account's session encrypted at rest.
    pub fn save_session(&self) -> Result<Option<String>, FError> {
        let store = self.0.cookie_store.read().map_err(|_| session_error())?;
        // Serializing CookieStore directly would discard session-only cookies.
        let cookies: Vec<_> = store
            .iter_unexpired()
            .filter(|cookie| cookie.domain.matches(&self.0.base_url))
            .collect();
        if cookies.is_empty() {
            return Ok(None);
        }
        serde_json::to_string(&(self.0.base_url.as_str(), cookies))
            .map(Some)
            .map_err(|_| session_error())
    }

    /// Restore only into a fresh client, then verify the account with checkLogin.
    pub fn restore_session(&mut self, data: &str) -> Result<(), FError> {
        let (endpoint, cookies): (String, Vec<cookie_store::Cookie<'static>>) =
            serde_json::from_str(data).map_err(|_| session_error())?;
        if endpoint != self.0.base_url.as_str()
            || cookies.is_empty()
            || cookies.iter().any(|c| !c.domain.matches(&self.0.base_url))
        {
            return Err(session_error());
        }
        // Keep absolute expiry times. Expired cookies are dropped before checkLogin.
        let restored = cookie_store::CookieStore::from_cookies(
            cookies.into_iter().map(Ok::<_, FError>),
            false,
        )?;
        let mut store = self.0.cookie_store.write().map_err(|_| session_error())?;
        if store.iter_any().next().is_some() || !self.0.stores.is_empty() {
            return Err(session_error());
        }
        *store = restored;
        Ok(())
    }

    delegate! {
        #[expr($.map_err(Into::into))]
        to self.0 {
            pub async fn login(&mut self, username: &str, password: &str) -> Result<String, FError>;
            pub async fn check_login(&self) -> Result<String, FError>;
            pub async fn init(&mut self) -> Result<(), FError>;
            pub async fn fetch_course(&self, q: &str) -> Result<crate::Course, FError>;
            pub async fn select_course(&self, course_id: &str, course_do_id: &str) -> Result<crate::SelectCourseResponse, FError>;
            pub async fn select_course_jk(&self, course: &crate::Course, course_do_id: &str) -> Result<crate::SelectCourseResponse, FError>;
            pub async fn ver(&self) -> Result<Option<String>, FError>;
        }
    }

    pub async fn try_select_0(
        &self,
        course: &crate::Course,
    ) -> Result<crate::SelectCourseResponse, FError> {
        course.try_select_0(&self.0).await.map_err(Into::into)
    }

    pub async fn try_select_by_time(
        &self,
        course: &crate::Course,
        q: &str,
    ) -> Result<crate::SelectCourseResponse, FError> {
        course
            .try_select_by_time(&self.0, q)
            .await
            .map_err(Into::into)
    }

    #[cfg(feature = "reqwest_cookie_store")]
    delegate! {
        to self.0 {
            #[expr($.map_err(Into::into))]
            pub fn insert_cookie(&self, cookie: &str) -> Result<(), FError>;
            #[expr($.map_err(Into::into))]
            pub fn insert_cookies(&self, cookies: &str) -> Result<(), FError>;
            pub fn clear_cookie(&self);
        }
    }
}
