use core::fmt;

use crate::auth::{AuthBundle, Platform};
use crate::channels::{default_channel_vec, ChannelSpec};
use crate::error::NanoError;
use serde_json::Value;

pub const NANO_VERSION: &str = "V3;WebrtcTransport.dll";
pub const CLIENT_APP_ID: &str = "www.xbox.com";
pub const CLIENT_APP_TYPE: &str = "browser";
pub const CLIENT_APP_VERSION: &str = "29.9.35";
pub const CLIENT_SDK_VERSION: &str = "10.6.8";
pub const HTTP_ENVIRONMENT: &str = "prod";
pub const DEFAULT_TIMEZONE_OFFSET_MINUTES: i32 = 120;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CodecProfile {
    Auto,
    H264High,
    H264Medium,
    H264Low,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VideoProfile {
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub bitrate_kbps: u32,
    pub codec: CodecProfile,
    pub max_operating_rate: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TransceiverDirection {
    SendRecv,
    SendOnly,
    RecvOnly,
    Inactive,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TransceiverSpec {
    pub kind: &'static str,
    pub direction: TransceiverDirection,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IceServer {
    pub urls: String,
    pub username: Option<String>,
    pub credential: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PeerConnectionPlan {
    pub transceivers: Vec<TransceiverSpec>,
    pub channels: Vec<ChannelSpec>,
    pub ice_servers: Vec<IceServer>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StreamRequest {
    pub platform: Platform,
    /// Cloud uses this as `titleId`; Home uses this as `serverId`.
    pub session_id: String,
    pub title_id: Option<String>,
    pub console_id: Option<String>,
    pub base_uri: String,
    pub video: VideoProfile,
    pub preferred_language: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionBlueprint {
    pub platform: Platform,
    /// The user-selected title id or console id passed from RN.
    pub session_id: String,
    pub title_id: Option<String>,
    pub console_id: Option<String>,
    pub base_uri: String,
    pub gs_token: String,
    pub web_token: Option<String>,
    pub video: VideoProfile,
    pub preferred_language: String,
    pub peer: PeerConnectionPlan,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HttpMethod {
    Get,
    Post,
    Delete,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HttpRequestSpec {
    pub method: HttpMethod,
    pub url: String,
    pub authorization: Option<String>,
    pub accept: Option<&'static str>,
    pub content_type: Option<&'static str>,
    pub x_ms_device_info: Option<String>,
    pub body: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionPlayBody {
    pub client_session_id: String,
    pub title_id: String,
    pub server_id: String,
    pub system_update_group: String,
    pub settings: SessionPlaySettings,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionPlaySettings {
    pub nano_version: String,
    pub enable_text_to_speech: bool,
    pub high_contrast: u8,
    pub locale: String,
    pub use_ice_connection: bool,
    pub timezone_offset_minutes: i32,
    pub sdk_type: String,
    pub os_name: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceInfo {
    pub client_app_version: String,
    pub client_sdk_version: String,
    pub os_name: String,
    pub os_version: String,
    pub display_width: u32,
    pub display_height: u32,
    pub browser_name: String,
    pub browser_version: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionEndpoints {
    pub base_uri: String,
    pub platform: Platform,
    pub remote_session_id: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionConfiguration {
    pub keep_alive_pulse_in_seconds: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionStateResponse {
    pub state: String,
    pub error_message: Option<String>,
    pub transfer_uri: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionPlayResponse {
    pub session_path: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SdpOfferKind {
    Primary,
    ChatRenegotiation,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SdpOfferBody {
    pub kind: SdpOfferKind,
    pub sdp: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SdpExchangeResponse {
    pub sdp: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IceCandidate {
    pub candidate: String,
    pub sdp_mid: String,
    pub sdp_mline_index: String,
    pub message_type: &'static str,
    pub username_fragment: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum IceCandidateInput {
    Raw(String),
    Structured(IceCandidate),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IceExchangeBody {
    pub candidates: Vec<IceCandidate>,
}

impl Platform {
    pub fn route_name(self) -> &'static str {
        match self {
            Platform::Home => "home",
            Platform::Cloud => "cloud",
        }
    }
}

impl SessionBlueprint {
    pub fn from_request(auth: &AuthBundle, request: StreamRequest) -> Result<Self, NanoError> {
        let token = auth.selected_streaming_token(request.platform)?;
        let base_uri = if request.base_uri.trim().is_empty() {
            token.base_uri.clone()
        } else {
            request.base_uri
        };

        if base_uri.trim().is_empty() {
            return Err(NanoError::InvalidBaseUri);
        }

        Ok(Self {
            platform: request.platform,
            session_id: request.session_id,
            title_id: request.title_id,
            console_id: request.console_id,
            base_uri,
            gs_token: token.gs_token.clone(),
            web_token: auth.web.as_ref().map(|value| value.raw.clone()),
            video: request.video,
            preferred_language: request.preferred_language,
            peer: PeerConnectionPlan::default(),
        })
    }

    pub fn play_body(&self) -> SessionPlayBody {
        SessionPlayBody {
            client_session_id: String::new(),
            title_id: if self.platform == Platform::Cloud {
                self.title_id
                    .clone()
                    .unwrap_or_else(|| self.session_id.clone())
            } else {
                String::new()
            },
            server_id: if self.platform == Platform::Home {
                self.console_id
                    .clone()
                    .unwrap_or_else(|| self.session_id.clone())
            } else {
                String::new()
            },
            system_update_group: String::new(),
            settings: SessionPlaySettings {
                nano_version: NANO_VERSION.to_owned(),
                enable_text_to_speech: false,
                high_contrast: 0,
                locale: if self.preferred_language.trim().is_empty() {
                    "en-US".to_owned()
                } else {
                    self.preferred_language.clone()
                },
                use_ice_connection: false,
                timezone_offset_minutes: DEFAULT_TIMEZONE_OFFSET_MINUTES,
                sdk_type: "web".to_owned(),
                os_name: os_name_for_platform(self.platform, self.video.height),
            },
        }
    }

    pub fn device_info(&self) -> DeviceInfo {
        DeviceInfo {
            client_app_version: CLIENT_APP_VERSION.to_owned(),
            client_sdk_version: CLIENT_SDK_VERSION.to_owned(),
            os_name: os_name_for_platform(self.platform, self.video.height),
            os_version: "22631.2715".to_owned(),
            display_width: 4096,
            display_height: 2160,
            browser_name: "edge".to_owned(),
            browser_version: "140.0.3485.66".to_owned(),
        }
    }

    pub fn play_request(&self) -> HttpRequestSpec {
        HttpRequestSpec::post(
            format!(
                "{}/v5/sessions/{}/play",
                trim_trailing_slash(&self.base_uri),
                self.platform.route_name()
            ),
            Some(format!("Bearer {}", self.gs_token)),
            Some(self.play_body().to_json()),
        )
        .with_device_info(self.device_info().to_json())
    }

    pub fn web_token(&self) -> Option<&str> {
        self.web_token.as_deref()
    }

    pub fn endpoints(&self, remote_session_id: impl Into<String>) -> SessionEndpoints {
        SessionEndpoints {
            base_uri: self.base_uri.clone(),
            platform: self.platform,
            remote_session_id: remote_session_id.into(),
        }
    }
}

impl HttpRequestSpec {
    pub fn get(url: impl Into<String>, authorization: Option<String>) -> Self {
        Self {
            method: HttpMethod::Get,
            url: url.into(),
            authorization,
            accept: None,
            content_type: Some("application/json"),
            x_ms_device_info: None,
            body: None,
        }
    }

    pub fn post(
        url: impl Into<String>,
        authorization: Option<String>,
        body: Option<String>,
    ) -> Self {
        Self {
            method: HttpMethod::Post,
            url: url.into(),
            authorization,
            accept: Some("application/json"),
            content_type: Some("application/json"),
            x_ms_device_info: None,
            body,
        }
    }

    pub fn delete(url: impl Into<String>, authorization: Option<String>) -> Self {
        Self {
            method: HttpMethod::Delete,
            url: url.into(),
            authorization,
            accept: None,
            content_type: Some("application/json"),
            x_ms_device_info: None,
            body: None,
        }
    }

    pub fn with_device_info(mut self, value: String) -> Self {
        self.x_ms_device_info = Some(value);
        self
    }
}

impl SessionEndpoints {
    fn base_path(&self) -> String {
        format!(
            "{}/v5/sessions/{}/{}",
            trim_trailing_slash(&self.base_uri),
            self.platform.route_name(),
            self.remote_session_id
        )
    }

    pub fn state_request(&self, gs_token: &str) -> HttpRequestSpec {
        HttpRequestSpec::get(format!("{}/state", self.base_path()), bearer(gs_token))
    }

    pub fn configuration_request(&self, gs_token: &str) -> HttpRequestSpec {
        HttpRequestSpec::get(
            format!("{}/configuration", self.base_path()),
            bearer(gs_token),
        )
    }

    pub fn sdp_post_request(&self, gs_token: &str, body: SdpOfferBody) -> HttpRequestSpec {
        HttpRequestSpec::post(
            format!("{}/sdp", self.base_path()),
            bearer(gs_token),
            Some(body.to_json()),
        )
    }

    pub fn sdp_poll_request(&self, gs_token: &str) -> HttpRequestSpec {
        HttpRequestSpec::get(format!("{}/sdp", self.base_path()), bearer(gs_token))
    }

    pub fn ice_post_request(&self, gs_token: &str, body: IceExchangeBody) -> HttpRequestSpec {
        HttpRequestSpec::post(
            format!("{}/ice", self.base_path()),
            bearer(gs_token),
            Some(body.to_json()),
        )
    }

    pub fn ice_poll_request(&self, gs_token: &str) -> HttpRequestSpec {
        HttpRequestSpec::get(format!("{}/ice", self.base_path()), bearer(gs_token))
    }

    pub fn connect_request(&self, gs_token: &str, user_token: &str) -> HttpRequestSpec {
        HttpRequestSpec::post(
            format!("{}/connect", self.base_path()),
            bearer(gs_token),
            Some(json_object(vec![field(
                "userToken",
                json_string(user_token),
            )])),
        )
    }

    pub fn keepalive_request(&self, gs_token: &str) -> HttpRequestSpec {
        HttpRequestSpec::post(
            format!("{}/keepalive", self.base_path()),
            bearer(gs_token),
            Some("{}".to_owned()),
        )
    }

    pub fn stop_request(&self, gs_token: &str) -> HttpRequestSpec {
        HttpRequestSpec::delete(self.base_path(), bearer(gs_token))
    }
}

impl SessionConfiguration {
    pub fn to_json(&self) -> String {
        json_object(vec![field(
            "keepAlivePulseInSeconds",
            self.keep_alive_pulse_in_seconds.to_string(),
        )])
    }

    pub fn from_keepalive_pulse(value: u32) -> Self {
        Self {
            keep_alive_pulse_in_seconds: value,
        }
    }

    pub fn from_json(value: &str) -> Result<Self, NanoError> {
        let parsed = parse_json(value)?;
        let keep_alive = parsed
            .get("keepAlivePulseInSeconds")
            .and_then(Value::as_u64)
            .unwrap_or(20) as u32;
        Ok(Self::from_keepalive_pulse(keep_alive))
    }
}

impl SessionStateResponse {
    pub fn from_json(value: &str) -> Result<Self, NanoError> {
        let parsed = parse_json(value)?;
        let state = parsed
            .get("state")
            .and_then(Value::as_str)
            .ok_or_else(|| NanoError::Json("missing state".to_owned()))?
            .to_owned();
        let error_message = parsed
            .get("errorDetails")
            .and_then(|details| details.get("message"))
            .and_then(Value::as_str)
            .map(|value| value.to_owned());
        let transfer_uri = parsed
            .get("transferUri")
            .and_then(Value::as_str)
            .map(|value| value.to_owned());
        Ok(Self {
            state,
            error_message,
            transfer_uri,
        })
    }
}

impl SessionPlayResponse {
    pub fn session_id(&self) -> Option<&str> {
        self.session_path.split('/').nth(3)
    }

    pub fn into_session_id(self) -> Option<String> {
        self.session_id().map(|value| value.to_owned())
    }

    pub fn from_json(value: &str) -> Result<Self, NanoError> {
        let parsed = parse_json(value)?;
        let session_path = parsed
            .get("sessionPath")
            .and_then(Value::as_str)
            .ok_or_else(|| NanoError::Json("missing sessionPath".to_owned()))?
            .to_owned();
        Ok(Self { session_path })
    }
}

impl SdpExchangeResponse {
    pub fn from_offer_sdp(sdp: impl Into<String>) -> Self {
        Self { sdp: sdp.into() }
    }

    pub fn from_json(value: &str) -> Result<Self, NanoError> {
        let parsed = parse_json(value)?;
        if let Some(exchange_response) = parsed.get("exchangeResponse") {
            if let Some(text) = exchange_response.as_str() {
                if let Ok(inner) = serde_json::from_str::<Value>(text) {
                    if let Some(sdp) = inner.get("sdp").and_then(Value::as_str) {
                        return Ok(Self::from_offer_sdp(sdp.to_owned()));
                    }
                    return Ok(Self::from_offer_sdp(text.to_owned()));
                }
                return Ok(Self::from_offer_sdp(text.to_owned()));
            }
            if let Some(sdp) = exchange_response.get("sdp").and_then(Value::as_str) {
                return Ok(Self::from_offer_sdp(sdp.to_owned()));
            }
        }
        if let Some(sdp) = parsed.get("sdp").and_then(Value::as_str) {
            return Ok(Self::from_offer_sdp(sdp.to_owned()));
        }
        Err(NanoError::Json(
            "missing sdp in exchange response".to_owned(),
        ))
    }
}

impl SessionPlayBody {
    pub fn to_json(&self) -> String {
        json_object(vec![
            field("clientSessionId", json_string(&self.client_session_id)),
            field("titleId", json_string(&self.title_id)),
            field("systemUpdateGroup", json_string(&self.system_update_group)),
            field("settings", self.settings.to_json()),
            field("serverId", json_string(&self.server_id)),
            field("fallbackRegionNames", json_array(Vec::new())),
        ])
    }
}

impl SessionPlaySettings {
    pub fn to_json(&self) -> String {
        json_object(vec![
            field("nanoVersion", json_string(&self.nano_version)),
            field("enableTextToSpeech", json_bool(self.enable_text_to_speech)),
            field("highContrast", self.high_contrast.to_string()),
            field("locale", json_string(&self.locale)),
            field("useIceConnection", json_bool(self.use_ice_connection)),
            field(
                "timezoneOffsetMinutes",
                self.timezone_offset_minutes.to_string(),
            ),
            field("sdkType", json_string(&self.sdk_type)),
            field("osName", json_string(&self.os_name)),
        ])
    }
}

impl DeviceInfo {
    pub fn to_json(&self) -> String {
        json_object(vec![
            field(
                "appInfo",
                json_object(vec![field(
                    "env",
                    json_object(vec![
                        field("clientAppId", json_string(CLIENT_APP_ID)),
                        field("clientAppType", json_string(CLIENT_APP_TYPE)),
                        field("clientAppVersion", json_string(&self.client_app_version)),
                        field("clientSdkVersion", json_string(&self.client_sdk_version)),
                        field("httpEnvironment", json_string(HTTP_ENVIRONMENT)),
                        field("sdkInstallId", json_string("")),
                    ]),
                )]),
            ),
            field(
                "dev",
                json_object(vec![
                    field(
                        "hw",
                        json_object(vec![
                            field("make", json_string("Microsoft")),
                            field("model", json_string("unknown")),
                            field("platformType", json_string("desktop")),
                            field("sdktype", json_string("web")),
                        ]),
                    ),
                    field(
                        "os",
                        json_object(vec![
                            field("name", json_string(&self.os_name)),
                            field("ver", json_string(&self.os_version)),
                            field("platform", json_string("desktop")),
                        ]),
                    ),
                    field(
                        "displayInfo",
                        json_object(vec![
                            field(
                                "dimensions",
                                json_object(vec![
                                    field("widthInPixels", self.display_width.to_string()),
                                    field("heightInPixels", self.display_height.to_string()),
                                ]),
                            ),
                            field(
                                "pixelDensity",
                                json_object(vec![
                                    field("dpiX", "1".to_owned()),
                                    field("dpiY", "1".to_owned()),
                                ]),
                            ),
                        ]),
                    ),
                    field(
                        "browser",
                        json_object(vec![
                            field("browserName", json_string(&self.browser_name)),
                            field("browserVersion", json_string(&self.browser_version)),
                        ]),
                    ),
                ]),
            ),
        ])
    }
}

impl SdpOfferBody {
    pub fn primary(sdp: impl Into<String>) -> Self {
        Self {
            kind: SdpOfferKind::Primary,
            sdp: sdp.into(),
        }
    }

    pub fn chat_renegotiation(sdp: impl Into<String>) -> Self {
        Self {
            kind: SdpOfferKind::ChatRenegotiation,
            sdp: sdp.into(),
        }
    }

    pub fn to_json(&self) -> String {
        let configuration = match self.kind {
            SdpOfferKind::Primary => primary_sdp_configuration_json(),
            SdpOfferKind::ChatRenegotiation => json_object(vec![field(
                "isMediaStreamsChatRenegotiation",
                json_bool(true),
            )]),
        };

        json_object(vec![
            field("messageType", json_string("offer")),
            field("sdp", json_string(&self.sdp)),
            field("configuration", configuration),
        ])
    }
}

impl IceCandidate {
    pub fn new(candidate: impl Into<String>, sdp_mid: impl Into<String>, index: u32) -> Self {
        let raw_cand = candidate.into();
        let trimmed = raw_cand.trim();
        let normalized_cand = if trimmed == "a=end-of-candidates" {
            trimmed.to_owned()
        } else {
            trimmed.strip_prefix("a=").unwrap_or(trimmed).to_owned()
        };
        let raw_mid = sdp_mid.into();
        let normalized_mid = if raw_mid.trim().is_empty() {
            "0".to_owned()
        } else {
            raw_mid.trim().to_owned()
        };
        Self {
            candidate: normalized_cand,
            sdp_mid: normalized_mid,
            sdp_mline_index: index.to_string(),
            message_type: "iceCandidate",
            username_fragment: None,
        }
    }

    pub fn with_username_fragment(mut self, ufrag: Option<String>) -> Self {
        self.username_fragment = ufrag
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty());
        self
    }

    pub fn end_of_candidates() -> Self {
        Self::new("a=end-of-candidates", "0", 0)
    }

    pub fn is_end_of_candidates(&self) -> bool {
        self.candidate.trim() == "a=end-of-candidates"
    }

    pub fn has_invalid_tcp_type(&self) -> bool {
        self.candidate.contains("UDP") && self.candidate.contains("tcptype")
    }

    /// Serializes a single candidate payload object for the GSSV v5 `/ice` batch endpoint:
    /// `{"candidate":"candidate:...","sdpMid":"0","sdpMLineIndex":0,"usernameFragment":"..."}`
    pub fn to_json(&self) -> String {
        let trimmed = self.candidate.trim();
        let cand_line = trimmed.strip_prefix("a=").unwrap_or(trimmed);
        let sdp_mid = if self.sdp_mid.trim().is_empty() {
            "0"
        } else {
            self.sdp_mid.trim()
        };
        let mline_index = self.sdp_mline_index.trim().parse::<u32>().unwrap_or(0);
        let mut fields = vec![
            field("candidate", json_string(cand_line)),
            field("sdpMid", json_string(sdp_mid)),
            field("sdpMLineIndex", mline_index.to_string()),
        ];
        if let Some(ufrag) = self
            .username_fragment
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            fields.push(field("usernameFragment", json_string(ufrag)));
        }
        json_object(fields)
    }
}

/// Extracts `a=ice-ufrag:` from an SDP offer, preferring the media section matching `target_mid`
/// and falling back to session-level or the first `a=ice-ufrag:` line in the SDP.
pub fn extract_ice_ufrag_from_sdp(sdp: &str, target_mid: &str) -> Option<String> {
    let want_mid = target_mid.trim();
    let mut in_media = false;
    let mut session_ufrag: Option<String> = None;
    let mut first_ufrag: Option<String> = None;
    let mut current_mid: Option<String> = None;
    let mut current_ufrag: Option<String> = None;

    for raw_line in sdp.lines() {
        let line = raw_line.trim();
        if line.starts_with("m=") {
            if in_media && current_mid.as_deref() == Some(want_mid) {
                if let Some(u) = current_ufrag.clone() {
                    return Some(u);
                }
            }
            in_media = true;
            current_mid = None;
            current_ufrag = None;
            continue;
        }
        if let Some(mid) = line.strip_prefix("a=mid:") {
            let mid = mid.trim();
            if !mid.is_empty() {
                current_mid = Some(mid.to_owned());
            }
        } else if let Some(ufrag) = line.strip_prefix("a=ice-ufrag:") {
            let ufrag = ufrag.trim();
            if !ufrag.is_empty() {
                if first_ufrag.is_none() {
                    first_ufrag = Some(ufrag.to_owned());
                }
                if !in_media {
                    session_ufrag = Some(ufrag.to_owned());
                } else {
                    current_ufrag = Some(ufrag.to_owned());
                }
            }
        }
    }

    if in_media && current_mid.as_deref() == Some(want_mid) {
        if let Some(u) = current_ufrag {
            return Some(u);
        }
    }
    session_ufrag.or(first_ufrag)
}

impl IceCandidateInput {
    pub fn into_candidate(self) -> IceCandidate {
        match self {
            IceCandidateInput::Raw(candidate) => IceCandidate::new(candidate, "0", 0),
            IceCandidateInput::Structured(candidate) => candidate,
        }
    }
}

impl From<IceCandidate> for IceCandidateInput {
    fn from(value: IceCandidate) -> Self {
        IceCandidateInput::Structured(value)
    }
}

impl From<&str> for IceCandidateInput {
    fn from(value: &str) -> Self {
        IceCandidateInput::Raw(value.to_owned())
    }
}

impl From<String> for IceCandidateInput {
    fn from(value: String) -> Self {
        IceCandidateInput::Raw(value)
    }
}

impl IceExchangeBody {
    pub fn from_local_candidates(candidates: impl IntoIterator<Item = IceCandidate>) -> Self {
        Self {
            candidates: candidates
                .into_iter()
                .filter(|candidate| !candidate.is_end_of_candidates())
                .filter(|candidate| !candidate.has_invalid_tcp_type())
                .collect(),
        }
    }

    pub fn to_json(&self) -> String {
        let mut items: Vec<String> = self
            .candidates
            .iter()
            .map(|candidate| json_string(&candidate.to_json()))
            .collect();
        items.push(json_string("a=end-of-candidates"));
        json_object(vec![field("candidates", json_array(items))])
    }

    pub fn from_json(value: &str) -> Result<Vec<IceCandidate>, NanoError> {
        let parsed = parse_json(value)?;
        let exchange = parsed
            .get("exchangeResponse")
            .or_else(|| parsed.get("candidates"))
            .or_else(|| parsed.get("candidate"))
            .ok_or_else(|| NanoError::Json("missing ICE exchangeResponse".to_owned()))?;

        let candidates_value = if let Some(text) = exchange.as_str() {
            serde_json::from_str::<Value>(text).unwrap_or(Value::Null)
        } else {
            exchange.clone()
        };

        let Some(list) = candidates_value.as_array() else {
            return Err(NanoError::Json(
                "ICE exchangeResponse is not an array".to_owned(),
            ));
        };

        let mut candidates = Vec::new();
        for raw_item in list {
            let owned_item;
            let item = if let Some(text) = raw_item.as_str() {
                let trimmed = text.trim();
                if trimmed.is_empty() || trimmed == "a=end-of-candidates" {
                    continue;
                }
                if let Ok(parsed_inner) = serde_json::from_str::<Value>(trimmed) {
                    owned_item = parsed_inner;
                    &owned_item
                } else {
                    let cand_line = trimmed.strip_prefix("a=").unwrap_or(trimmed);
                    if cand_line.starts_with("candidate:")
                        && !(cand_line.contains("UDP") && cand_line.contains("tcptype"))
                    {
                        candidates.push(IceCandidate::new(cand_line.to_owned(), "0", 0));
                    }
                    continue;
                }
            } else {
                raw_item
            };

            let Some(candidate) = item.get("candidate").and_then(Value::as_str) else {
                continue;
            };
            if candidate.trim() == "a=end-of-candidates" {
                continue;
            }
            if candidate.contains("UDP") && candidate.contains("tcptype") {
                continue;
            }
            let sdp_mid = item
                .get("sdpMid")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .unwrap_or("0")
                .to_owned();
            let index = item
                .get("sdpMLineIndex")
                .and_then(|v| {
                    v.as_u64()
                        .map(|n| n as u32)
                        .or_else(|| v.as_str().and_then(|s| s.trim().parse::<u32>().ok()))
                })
                .unwrap_or(0);
            let ufrag = item
                .get("usernameFragment")
                .and_then(Value::as_str)
                .map(|s| s.to_owned());
            candidates.push(
                IceCandidate::new(candidate.to_owned(), sdp_mid, index)
                    .with_username_fragment(ufrag),
            );
        }

        Ok(candidates)
    }
}

impl Default for PeerConnectionPlan {
    fn default() -> Self {
        Self {
            transceivers: vec![
                TransceiverSpec {
                    kind: "video",
                    direction: TransceiverDirection::RecvOnly,
                },
                TransceiverSpec {
                    kind: "audio",
                    direction: TransceiverDirection::SendRecv,
                },
            ],
            channels: default_channel_vec(),
            ice_servers: default_ice_servers(),
        }
    }
}

impl fmt::Display for HttpMethod {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            HttpMethod::Get => "GET",
            HttpMethod::Post => "POST",
            HttpMethod::Delete => "DELETE",
        })
    }
}

pub fn default_ice_servers() -> Vec<IceServer> {
    vec![
        IceServer {
            urls: "stun:worldaz.relay.teams.microsoft.com:3478".to_owned(),
            username: None,
            credential: None,
        },
        IceServer {
            urls: "stun:stun.l.google.com:19302".to_owned(),
            username: None,
            credential: None,
        },
        IceServer {
            urls: "stun:stun1.l.google.com:19302".to_owned(),
            username: None,
            credential: None,
        },
        IceServer {
            urls: "stun:relay1.expressturn.com".to_owned(),
            username: None,
            credential: None,
        },
        IceServer {
            urls: "stun:relay2.expressturn.com".to_owned(),
            username: None,
            credential: None,
        },
        IceServer {
            urls: "stun:stun.kinesisvideo.us-east-1.amazonaws.com:443".to_owned(),
            username: None,
            credential: None,
        },
        IceServer {
            urls: "stun:stun.douyucdn.cn:18000".to_owned(),
            username: None,
            credential: None,
        },
    ]
}

pub fn default_stream_request(platform: Platform, session_id: impl Into<String>) -> StreamRequest {
    StreamRequest {
        platform,
        session_id: session_id.into(),
        title_id: None,
        console_id: None,
        base_uri: String::new(),
        video: VideoProfile {
            width: 1920,
            height: 1080,
            fps: 60,
            bitrate_kbps: 20_000,
            codec: CodecProfile::Auto,
            max_operating_rate: 0x7fff,
        },
        preferred_language: "en-US".to_owned(),
    }
}

pub fn os_name_for_resolution(height: u32) -> String {
    match height {
        1080 => "windows".to_owned(),
        1081 | 1440 => "tizen".to_owned(),
        _ => "android".to_owned(),
    }
}

pub fn os_name_for_platform(platform: Platform, height: u32) -> String {
    if platform == Platform::Cloud {
        if height >= 1080 {
            "windows".to_owned()
        } else {
            "android".to_owned()
        }
    } else {
        os_name_for_resolution(height)
    }
}

fn primary_sdp_configuration_json() -> String {
    let version_range = |min_version: u8, max_version: u8| {
        json_object(vec![
            field("minVersion", min_version.to_string()),
            field("maxVersion", max_version.to_string()),
        ])
    };

    json_object(vec![
        field(
            "chatConfiguration",
            json_object(vec![
                field("bytesPerSample", "2".to_owned()),
                field("expectedClipDurationMs", "20".to_owned()),
                field(
                    "format",
                    json_object(vec![
                        field("codec", json_string("opus")),
                        field("container", json_string("webm")),
                    ]),
                ),
                field("numChannels", "1".to_owned()),
                field("sampleFrequencyHz", "24000".to_owned()),
            ]),
        ),
        field("chat", version_range(1, 1)),
        field("control", version_range(1, 3)),
        field("input", version_range(1, 8)),
        field("message", version_range(1, 1)),
    ])
}

fn trim_trailing_slash(value: &str) -> &str {
    value.trim_end_matches('/')
}

fn bearer(token: &str) -> Option<String> {
    Some(format!("Bearer {}", token))
}

pub fn force_stereo_audio_sdp(sdp: &str) -> Result<String, NanoError> {
    let mut lines: Vec<String> = sdp
        .replace('\r', "")
        .split('\n')
        .map(|line| line.to_owned())
        .collect();

    let mut audio_start = None;
    let mut audio_end = lines.len();
    for (index, line) in lines.iter().enumerate() {
        if line.starts_with("m=audio ") {
            audio_start = Some(index);
            for (next_index, next_line) in lines.iter().enumerate().skip(index + 1) {
                if next_line.starts_with("m=") {
                    audio_end = next_index;
                    break;
                }
            }
            break;
        }
    }

    let Some(start) = audio_start else {
        return Err(NanoError::InvalidSdp("no audio media in SDP"));
    };

    let mut opus_payload = None;
    for line in &lines[start..audio_end] {
        if let Some(rest) = line.strip_prefix("a=rtpmap:") {
            let mut parts = rest.split_whitespace();
            if let (Some(payload), Some(codec)) = (parts.next(), parts.next()) {
                if codec.to_ascii_lowercase().starts_with("opus/") {
                    opus_payload = Some(payload.to_owned());
                    break;
                }
            }
        }
    }

    let Some(payload) = opus_payload else {
        return Err(NanoError::InvalidSdp("no opus codec in SDP"));
    };

    for line in &mut lines[start..audio_end] {
        if let Some(rest) = line.strip_prefix(&format!("a=fmtp:{payload} ")) {
            let mut updated = Vec::new();
            for item in rest.split(';') {
                let item = item.trim();
                if !item.is_empty()
                    && !item.starts_with("stereo=")
                    && !item.starts_with("minptime=")
                    && !item.starts_with("useinbandfec=")
                {
                    updated.push(item.to_owned());
                }
            }
            updated.push("stereo=1".to_owned());
            updated.push("minptime=10".to_owned());
            updated.push("useinbandfec=1".to_owned());
            *line = format!("a=fmtp:{payload} {}", updated.join(";"));
            return Ok(lines.join("\r\n"));
        }
    }

    Err(NanoError::InvalidSdp("no opus fmtp in SDP"))
}

/// Inject WebRTC video bandwidth ceiling & Chromium/libwebrtc bitrate hints into the SDP offer sent
/// to Xbox (`b=AS:<kbps>` + `x-google-start/min/max-bitrate`) so Xbox Remote Play / xCloud starts
/// sharp immediately and scales all the way up to the console encoder's ~30+ Mbps ceiling.
pub fn boost_video_bitrate_sdp(
    sdp: &str,
    min_kbps: u32,
    start_kbps: u32,
    max_kbps: u32,
) -> String {
    let mut lines: Vec<String> = sdp
        .replace('\r', "")
        .split('\n')
        .map(|line| line.to_owned())
        .collect();

    let mut video_start = None;
    let mut video_end = lines.len();
    for (index, line) in lines.iter().enumerate() {
        if line.starts_with("m=video ") {
            video_start = Some(index);
            for (next_index, next_line) in lines.iter().enumerate().skip(index + 1) {
                if next_line.starts_with("m=") {
                    video_end = next_index;
                    break;
                }
            }
            break;
        }
    }

    let Some(start) = video_start else {
        return sdp.to_owned();
    };

    // Collect H.264 payload types inside the video section
    let mut h264_payloads: Vec<String> = Vec::new();
    for line in &lines[start..video_end] {
        if let Some(rest) = line.strip_prefix("a=rtpmap:") {
            let mut parts = rest.split_whitespace();
            if let (Some(pt), Some(codec)) = (parts.next(), parts.next()) {
                if codec.to_ascii_lowercase().starts_with("h264/") {
                    h264_payloads.push(pt.to_owned());
                }
            }
        }
    }

    // Update or append x-google-*-bitrate on each H.264 fmtp line
    for line in &mut lines[start..video_end] {
        for pt in &h264_payloads {
            let prefix = format!("a=fmtp:{pt} ");
            if let Some(rest) = line.strip_prefix(&prefix) {
                let mut params: Vec<String> = rest
                    .split(';')
                    .map(|s| s.trim())
                    .filter(|s| {
                        !s.is_empty()
                            && !s.starts_with("x-google-min-bitrate=")
                            && !s.starts_with("x-google-start-bitrate=")
                            && !s.starts_with("x-google-max-bitrate=")
                    })
                    .map(|s| s.to_owned())
                    .collect();
                params.push(format!("x-google-min-bitrate={min_kbps}"));
                params.push(format!("x-google-start-bitrate={start_kbps}"));
                params.push(format!("x-google-max-bitrate={max_kbps}"));
                *line = format!("{prefix}{}", params.join(";"));
                break;
            }
        }
    }

    // Replace existing b=AS: or insert b=AS:<max_kbps> right after c=IN line in m=video
    let mut replaced_b_as = false;
    let mut insert_at = start + 1;
    for i in (start + 1)..video_end {
        if lines[i].starts_with("b=AS:") {
            lines[i] = format!("b=AS:{max_kbps}");
            replaced_b_as = true;
            break;
        }
        if lines[i].starts_with("c=") {
            insert_at = i + 1;
        }
    }
    if !replaced_b_as {
        lines.insert(insert_at, format!("b=AS:{max_kbps}"));
    }

    lines.join("\r\n")
}

pub(crate) fn json_object(fields: Vec<String>) -> String {
    format!("{{{}}}", fields.join(","))
}

pub(crate) fn json_array(items: Vec<String>) -> String {
    format!("[{}]", items.join(","))
}

pub(crate) fn field(key: &str, value: String) -> String {
    format!("{}:{}", json_string(key), value)
}

pub(crate) fn json_string(value: &str) -> String {
    format!("\"{}\"", escape_json(value))
}

pub(crate) fn json_bool(value: bool) -> String {
    if value {
        "true".to_owned()
    } else {
        "false".to_owned()
    }
}

fn escape_json(value: &str) -> String {
    let mut escaped = String::with_capacity(value.len());
    for ch in value.chars() {
        match ch {
            '"' => escaped.push_str("\\\""),
            '\\' => escaped.push_str("\\\\"),
            '\n' => escaped.push_str("\\n"),
            '\r' => escaped.push_str("\\r"),
            '\t' => escaped.push_str("\\t"),
            '\u{08}' => escaped.push_str("\\b"),
            '\u{0c}' => escaped.push_str("\\f"),
            ch if ch.is_control() => escaped.push_str(&format!("\\u{:04x}", ch as u32)),
            ch => escaped.push(ch),
        }
    }
    escaped
}

fn parse_json(value: &str) -> Result<Value, NanoError> {
    serde_json::from_str::<Value>(value).map_err(|error| NanoError::Json(error.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extract_ice_ufrag_matches_target_mid_and_falls_back() {
        let sdp = "v=0\r\n\
            o=- 1 2 IN IP4 127.0.0.1\r\n\
            s=-\r\n\
            m=video 9 UDP/TLS/RTP/SAVPF 96\r\n\
            a=mid:0\r\n\
            a=ice-ufrag:ufragVideo0\r\n\
            m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n\
            a=mid:1\r\n\
            a=ice-ufrag:ufragAudio1\r\n";

        assert_eq!(
            extract_ice_ufrag_from_sdp(sdp, "0").as_deref(),
            Some("ufragVideo0")
        );
        assert_eq!(
            extract_ice_ufrag_from_sdp(sdp, "1").as_deref(),
            Some("ufragAudio1")
        );
        // Unknown mid falls back to first global/media ufrag
        assert_eq!(
            extract_ice_ufrag_from_sdp(sdp, "9").as_deref(),
            Some("ufragVideo0")
        );

        let session_level_sdp = "v=0\r\na=ice-ufrag:sessUfrag\r\nm=video 9 RTP/AVP 96\r\na=mid:0\r\n";
        assert_eq!(
            extract_ice_ufrag_from_sdp(session_level_sdp, "0").as_deref(),
            Some("sessUfrag")
        );
    }

    #[test]
    fn ice_exchange_body_serializes_modern_gssv_v5_stringified_format() {
        let c1 = IceCandidate::new(
            "a=candidate:1 1 udp 16777215 198.51.100.10 49152 typ relay raddr 0.0.0.0 rport 54321",
            "0",
            0,
        )
        .with_username_fragment(Some("ufragAbcd".to_owned()));
        let c2 = IceCandidate::new(
            "candidate:2 1 udp 2122260223 192.0.2.5 50000 typ host",
            "",
            0,
        )
        .with_username_fragment(Some("ufragAbcd".to_owned()));

        let body = IceExchangeBody::from_local_candidates(vec![
            c1,
            c2,
            IceCandidate::end_of_candidates(),
        ]);
        let serialized = body.to_json();
        let root: Value = serde_json::from_str(&serialized).expect("valid outer JSON");

        // 1. Top-level uses "candidates" (plural), no "messageType" or singular "candidate"
        assert!(root.get("messageType").is_none());
        assert!(root.get("candidate").is_none());
        let arr = root
            .get("candidates")
            .and_then(Value::as_array)
            .expect("candidates array");
        assert_eq!(arr.len(), 3);

        // 2 & 3 & 4. Elements are JSON-encoded strings with integer sdpMLineIndex, ufrag, no a=, no messageType
        let first_str = arr[0].as_str().expect("stringified candidate 0");
        let first_obj: Value = serde_json::from_str(first_str).expect("valid inner JSON 0");
        assert!(first_obj
            .get("candidate")
            .and_then(Value::as_str)
            .unwrap()
            .starts_with("candidate:1 1 udp "));
        assert_eq!(first_obj.get("sdpMid").and_then(Value::as_str), Some("0"));
        assert_eq!(
            first_obj.get("sdpMLineIndex").and_then(Value::as_u64),
            Some(0)
        );
        assert!(first_obj.get("sdpMLineIndex").unwrap().is_u64());
        assert_eq!(
            first_obj.get("usernameFragment").and_then(Value::as_str),
            Some("ufragAbcd")
        );
        assert!(first_obj.get("messageType").is_none());

        let second_obj: Value =
            serde_json::from_str(arr[1].as_str().expect("stringified candidate 1"))
                .expect("valid inner JSON 1");
        assert_eq!(second_obj.get("sdpMid").and_then(Value::as_str), Some("0"));

        // 5. Trailing literal end-of-candidates marker
        assert_eq!(arr[2].as_str(), Some("a=end-of-candidates"));

        // Round-trip parse compatibility
        let parsed_back = IceExchangeBody::from_json(&serialized).expect("round-trip parse");
        assert_eq!(parsed_back.len(), 2);
        assert_eq!(
            parsed_back[0].username_fragment.as_deref(),
            Some("ufragAbcd")
        );
    }

    #[test]
    fn ice_exchange_body_from_json_supports_object_and_stringified_exchange_responses() {
        let obj_payload = r#"{"exchangeResponse":"[{\"candidate\":\"candidate:1 1 udp 100 198.51.100.2 9002 typ host\",\"sdpMid\":\"0\",\"sdpMLineIndex\":\"0\"},{\"candidate\":\"a=end-of-candidates\",\"sdpMid\":\"0\",\"sdpMLineIndex\":\"0\"}]"}"#;
        let parsed_obj = IceExchangeBody::from_json(obj_payload).expect("parse object array");
        assert_eq!(parsed_obj.len(), 1);
        assert_eq!(parsed_obj[0].sdp_mid, "0");
        assert_eq!(parsed_obj[0].sdp_mline_index, "0");

        let str_payload = r#"{"exchangeResponse":["{\"candidate\":\"candidate:9 1 udp 200 198.51.100.3 9002 typ srflx\",\"sdpMid\":\"0\",\"sdpMLineIndex\":0,\"usernameFragment\":\"remUfrag\"}","a=end-of-candidates"]}"#;
        let parsed_str = IceExchangeBody::from_json(str_payload).expect("parse string array");
        assert_eq!(parsed_str.len(), 1);
        assert_eq!(
            parsed_str[0].username_fragment.as_deref(),
            Some("remUfrag")
        );
    }
}
