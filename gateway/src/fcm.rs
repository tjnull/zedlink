use super::*;

#[derive(Clone, Deserialize, Serialize, PartialEq, Eq)]
pub(super) struct Registration {
    pub device_id: Uuid,
    pub token: String,
}

#[derive(Deserialize)]
struct Account {
    project_id: String,
    client_email: String,
    private_key: String,
}

pub(super) struct Provider {
    project: String,
    issuer: String,
    key: RS256KeyPair,
    client: HttpClient,
    access: Mutex<Option<(Instant, String)>>,
}

const OAUTH: &str = "https://oauth2.googleapis.com/token";

impl Provider {
    pub fn configured(directory: &Path) -> Result<Option<Self>> {
        let path = match std::env::var_os("ZEDLINK_FCM_ACCOUNT_FILE") {
            Some(path) => PathBuf::from(path),
            None => {
                let path = directory.join("fcm-account.json");
                if !path.try_exists()? {
                    return Ok(None);
                }
                path
            }
        };
        if !path.is_absolute() {
            bail!("Use an absolute private account file");
        }
        let metadata = fs::symlink_metadata(&path)?;
        if !metadata.is_file() || !private(&path) || metadata.len() > 65536 {
            bail!("FCM account file must be a private regular file");
        }
        let account: Account = serde_json::from_slice(&fs::read(path)?)?;
        if account.project_id.is_empty()
            || !account
                .project_id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        {
            bail!("invalid Firebase project ID");
        }
        Ok(Some(Self {
            project: account.project_id,
            issuer: account.client_email,
            key: RS256KeyPair::from_pem(&account.private_key)?,
            client: HttpClient::builder()
                .timeout(PUSH_TIMEOUT)
                .redirect_policy(RedirectPolicy::None)
                .build()?,
            access: Mutex::new(None),
        }))
    }

    pub(super) fn assertion(&self) -> Result<String> {
        let mut claims = Claims::with_custom_claims(
            json!({"scope":"https://www.googleapis.com/auth/firebase.messaging"}),
            jwt_simple::prelude::Duration::from_mins(50),
        )
        .with_issuer(&self.issuer)
        .with_audience(OAUTH);
        claims.invalid_before = None;
        Ok(self.key.sign(claims)?)
    }

    async fn access_token(&self) -> Result<String> {
        let mut cache = self.access.lock().await;
        if let Some((_, token)) = cache.as_ref().filter(|(until, _)| *until > Instant::now()) {
            return Ok(token.clone());
        }
        let assertion = self.assertion()?;
        let data = url::form_urlencoded::Serializer::new(String::new())
            .append_pair("grant_type", "urn:ietf:params:oauth:grant-type:jwt-bearer")
            .append_pair("assertion", &assertion)
            .finish();
        let request = isahc::Request::post(OAUTH)
            .header("content-type", "application/x-www-form-urlencoded")
            .body(data)?;
        let mut response = self.client.send_async(request).await?;
        if !response.status().is_success() {
            bail!("FCM authorization unavailable");
        }
        let value: Value = serde_json::from_slice(&response.bytes().await?)?;
        let token = value["access_token"]
            .as_str()
            .context("missing FCM authorization")?
            .to_owned();
        let ttl = value["expires_in"]
            .as_u64()
            .unwrap_or_default()
            .min(3600)
            .saturating_sub(90);
        *cache = Some((Instant::now() + Duration::from_secs(ttl), token.clone()));
        Ok(token)
    }

    pub async fn send(
        &self,
        registration: &Registration,
        notice: &Notice,
        gateway: &str,
    ) -> Result<PushOutcome> {
        let access = self.access_token().await?;
        let request = isahc::Request::post(format!(
            "https://fcm.googleapis.com/v1/projects/{}/messages:send",
            self.project
        ))
        .header("authorization", format!("Bearer {access}"))
        .header("content-type", "application/json")
        .body(
            json!({"message": {
                "token": registration.token, "notification":{"title":"ZedLink", "body":notice.kind.body()}, "data":{"zedlink_event":notice.id,"zedlink_gateway":gateway},
                "android":{"priority":"high","ttl":"120s"}
            }})
            .to_string(),
        )?;
        let mut response = self.client.send_async(request).await?;
        if response.status().is_success() {
            return Ok(PushOutcome::Sent);
        }
        if matches!(response.status().as_u16(), 500 | 503) {
            return Ok(provider_retry(
                response
                    .headers()
                    .get("retry-after")
                    .and_then(|v| v.to_str().ok()),
            ));
        }
        if response.status().as_u16() == 401 {
            // An explicit OAuth rejection can be retried with a fresh access token.
            *self.access.lock().await = None;
            return Ok(PushOutcome::Retry(Duration::from_secs(1)));
        }
        let value: Value = serde_json::from_slice(&response.bytes().await?)?;
        Ok(Self::classify_failure(&value))
    }

    fn classify_failure(value: &Value) -> PushOutcome {
        if value["error"]["details"]
            .as_array()
            .is_some_and(|rows| rows.iter().any(|row| row["errorCode"] == "UNREGISTERED"))
        {
            PushOutcome::Stale
        } else {
            PushOutcome::Failed
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Update {
    token: Option<String>,
    enabled: bool,
}

pub(super) async fn update(
    State(state): State<Gateway>,
    headers: HeaderMap,
    Json(update): Json<Update>,
) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    if update.enabled && state.0.fcm.is_none() {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({"error":"FCM_NOT_CONFIGURED"})),
        );
    }
    let token = update.token.unwrap_or_default();
    if update.enabled
        && (!(32..=4096).contains(&token.len()) || !token.bytes().all(|b| b.is_ascii_graphic()))
    {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"INVALID_REQUEST"})),
        );
    }
    let mut persisted = state.0.persisted.lock().await;
    if !persisted
        .devices
        .iter()
        .any(|device| device.id == device_id)
    {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    }
    let mut next = persisted.clone();
    next.fcm_devices
        .retain(|row| row.device_id != device_id && (!update.enabled || row.token != token));
    if update.enabled {
        next.fcm_devices.push(Registration { device_id, token });
    }
    if save(&state.0.directory, &next).is_err() {
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({"error":"INTERNAL_ERROR"})),
        );
    }
    *persisted = next;
    (StatusCode::OK, Json(json!({"enabled":update.enabled})))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn service_assertion_is_scoped_to_messaging() -> Result<()> {
        let provider = Provider {
            key: RS256KeyPair::generate(2048)?,
            issuer: "test@example.invalid".into(),
            project: "fixture".into(),
            client: HttpClient::builder().build()?,
            access: Mutex::new(None),
        };
        let claims = provider
            .key
            .public_key()
            .verify_token::<Value>(&provider.assertion()?, None)?;
        assert_eq!(claims.issuer.as_deref(), Some("test@example.invalid"));
        assert_eq!(
            claims.custom["scope"],
            "https://www.googleapis.com/auth/firebase.messaging"
        );
        Ok(())
    }

    #[test]
    fn only_explicit_unregistration_discards_a_device() {
        let response = |code| json!({"error":{"details":[{"errorCode":code}]}});
        assert!(matches!(
            Provider::classify_failure(&response("UNREGISTERED")),
            PushOutcome::Stale
        ));
        assert!(matches!(
            Provider::classify_failure(&response("UNAVAILABLE")),
            PushOutcome::Failed
        ));
        assert!(matches!(
            Provider::classify_failure(&json!({})),
            PushOutcome::Failed
        ));
    }
}
