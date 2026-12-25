use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use crate::audio_sink::AudioFrameSink;
use crate::auth::{AuthBundle, Platform, StreamingTokenSnapshot, WebTokenSnapshot};
use crate::backend::{NanoSessionConfig, NanoSessionHandle, SessionEventSink};
use crate::channels::{InputFrame, KeyboardFrame, MouseFrame, RumbleData};
use crate::error::NanoError;
use crate::protocol::{default_stream_request, IceServer};
use crate::stats::StreamStats;
use crate::video_sink::VideoFrameSink;

#[repr(C)]
pub struct XboxPadConfig {
    pub session_id: *const c_char,
    pub stream_type: *const c_char,
    pub base_uri: *const c_char,
    pub gs_token: *const c_char,
    pub connect_user_token: *const c_char,
    pub resolution: i32,
    pub preferred_language: *const c_char,
    pub ice_server_url: *const c_char,
    pub ice_server_username: *const c_char,
    pub ice_server_credential: *const c_char,
    pub stereo_audio_enabled: bool,
    pub coop: bool,
    pub network_mode: u8,
    pub max_video_delay_ms: u32,
    pub force_region_ip: *const c_char,
    pub max_video_bitrate_kbps: u32,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct XboxPadInputFrame {
    pub gamepad_index: u8,
    pub nexus: u8,
    pub menu: u8,
    pub view: u8,
    pub a: u8,
    pub b: u8,
    pub x: u8,
    pub y: u8,
    pub dpad_up: u8,
    pub dpad_down: u8,
    pub dpad_left: u8,
    pub dpad_right: u8,
    pub left_shoulder: u8,
    pub right_shoulder: u8,
    pub left_thumb: u8,
    pub right_thumb: u8,
    pub left_thumb_x: f32,
    pub left_thumb_y: f32,
    pub right_thumb_x: f32,
    pub right_thumb_y: f32,
    pub left_trigger: f32,
    pub right_trigger: f32,
}

impl From<XboxPadInputFrame> for InputFrame {
    fn from(v: XboxPadInputFrame) -> Self {
        InputFrame {
            gamepad_index: v.gamepad_index,
            nexus: v.nexus,
            menu: v.menu,
            view: v.view,
            a: v.a,
            b: v.b,
            x: v.x,
            y: v.y,
            dpad_up: v.dpad_up,
            dpad_down: v.dpad_down,
            dpad_left: v.dpad_left,
            dpad_right: v.dpad_right,
            left_shoulder: v.left_shoulder,
            right_shoulder: v.right_shoulder,
            left_thumb: v.left_thumb,
            right_thumb: v.right_thumb,
            left_thumb_x_axis: v.left_thumb_x,
            left_thumb_y_axis: v.left_thumb_y,
            right_thumb_x_axis: v.right_thumb_x,
            right_thumb_y_axis: v.right_thumb_y,
            left_trigger: v.left_trigger,
            right_trigger: v.right_trigger,
            physical_physicality: None,
            virtual_physicality: None,
        }
    }
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct XboxPadRumble {
    pub gamepad_index: u8,
    pub start_delay_ms: u16,
    pub duration_ms: u16,
    pub delay_ms: u16,
    pub repeat: u8,
    pub weak_magnitude: f32,
    pub strong_magnitude: f32,
    pub left_trigger: f32,
    pub right_trigger: f32,
}

impl From<RumbleData> for XboxPadRumble {
    fn from(r: RumbleData) -> Self {
        Self {
            gamepad_index: r.gamepad_index,
            start_delay_ms: r.start_delay_ms,
            duration_ms: r.duration_ms,
            delay_ms: r.delay_ms,
            repeat: r.repeat,
            weak_magnitude: r.weak_magnitude,
            strong_magnitude: r.strong_magnitude,
            left_trigger: r.left_trigger,
            right_trigger: r.right_trigger,
        }
    }
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct XboxPadStats {
    pub rtt_ms: f64,
    pub jitter_ms: f64,
    pub fps: f64,
    pub frames_dropped: u64,
    pub frames_received: u64,
    pub packets_received: u64,
    pub packets_lost: u64,
    pub packet_loss_pct: f64,
    pub bitrate_mbps: f64,
    pub decode_time_ms: f64,
    pub route_kind: u8,
}

impl From<&StreamStats> for XboxPadStats {
    fn from(s: &StreamStats) -> Self {
        Self {
            rtt_ms: s.round_trip_time_ms.unwrap_or(-1.0),
            jitter_ms: s.jitter_ms.unwrap_or(-1.0),
            fps: s.fps.unwrap_or(-1.0),
            frames_dropped: s.frames_dropped,
            frames_received: s.frames_received,
            packets_received: s.packets_received,
            packets_lost: s.packets_lost,
            packet_loss_pct: s.packet_loss_pct.unwrap_or(-1.0),
            bitrate_mbps: s
                .bitrate_bps
                .map(|b| b as f64 / 1_000_000.0)
                .unwrap_or(-1.0),
            decode_time_ms: s.decode_time_ms.unwrap_or(-1.0),
            route_kind: s.route_kind,
        }
    }
}

pub type XboxPadVideoCallback = Option<
    unsafe extern "C" fn(
        user_data: *mut c_void,
        data: *const u8,
        len: usize,
        pts_us: i64,
        keyframe: bool,
    ),
>;

pub type XboxPadAudioCallback = Option<
    unsafe extern "C" fn(
        user_data: *mut c_void,
        data: *const u8,
        len: usize,
        pts_us: i64,
        sample_rate: u32,
        channels: u16,
    ),
>;

pub type XboxPadStatusCallback = Option<
    unsafe extern "C" fn(
        user_data: *mut c_void,
        stage: *const c_char,
        message: *const c_char,
        terminal: bool,
    ),
>;

pub type XboxPadStatsCallback =
    Option<unsafe extern "C" fn(user_data: *mut c_void, stats: *const XboxPadStats)>;

pub type XboxPadRumbleCallback =
    Option<unsafe extern "C" fn(user_data: *mut c_void, rumble: *const XboxPadRumble)>;

pub type XboxPadLogCallback = Option<extern "C" fn(level: u8, message: *const c_char)>;

#[no_mangle]
pub extern "C" fn xboxpad_set_log_callback(callback: XboxPadLogCallback) {
    crate::logging::set_log_sink(callback);
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct XboxPadCallbacks {
    pub user_data: *mut c_void,
    pub on_video_frame: XboxPadVideoCallback,
    pub on_audio_frame: XboxPadAudioCallback,
    pub on_status: XboxPadStatusCallback,
    pub on_stats: XboxPadStatsCallback,
    pub on_rumble: XboxPadRumbleCallback,
}

unsafe impl Send for XboxPadCallbacks {}
unsafe impl Sync for XboxPadCallbacks {}

struct CallbackSink {
    callbacks: XboxPadCallbacks,
    active: Arc<AtomicBool>,
}

impl CallbackSink {
    fn new(callbacks: XboxPadCallbacks, active: Arc<AtomicBool>) -> Self {
        Self { callbacks, active }
    }
}

impl VideoFrameSink for CallbackSink {
    fn push_h264_access_unit(&self, data: &[u8], pts_us: i64, keyframe: bool) {
        if !self.active.load(Ordering::Acquire) || data.is_empty() {
            return;
        }
        if let Some(cb) = self.callbacks.on_video_frame {
            unsafe {
                cb(
                    self.callbacks.user_data,
                    data.as_ptr(),
                    data.len(),
                    pts_us,
                    keyframe,
                );
            }
        }
    }
}

impl AudioFrameSink for CallbackSink {
    fn push_opus_frame(&self, data: &[u8], pts_us: i64, sample_rate: u32, channels: u16) {
        if !self.active.load(Ordering::Acquire) || data.is_empty() {
            return;
        }
        if let Some(cb) = self.callbacks.on_audio_frame {
            unsafe {
                cb(
                    self.callbacks.user_data,
                    data.as_ptr(),
                    data.len(),
                    pts_us,
                    sample_rate,
                    channels,
                );
            }
        }
    }
}

impl SessionEventSink for CallbackSink {
    fn update_status(&self, stage: &str, message: &str, terminal: bool) {
        if !self.active.load(Ordering::Acquire) {
            return;
        }
        if let Some(cb) = self.callbacks.on_status {
            let stage_c = CString::new(stage.replace('\0', " "))
                .unwrap_or_else(|_| CString::new("unknown").unwrap());
            let message_c = CString::new(message.replace('\0', " "))
                .unwrap_or_else(|_| CString::new("").unwrap());
            unsafe {
                cb(
                    self.callbacks.user_data,
                    stage_c.as_ptr(),
                    message_c.as_ptr(),
                    terminal,
                );
            }
        }
    }

    fn update_stats(&self, stats: &StreamStats) {
        if !self.active.load(Ordering::Acquire) {
            return;
        }
        if let Some(cb) = self.callbacks.on_stats {
            let c_stats = XboxPadStats::from(stats);
            unsafe {
                cb(self.callbacks.user_data, &c_stats);
            }
        }
    }

    fn on_rumble(&self, rumble: RumbleData) {
        if !self.active.load(Ordering::Acquire) {
            return;
        }
        if let Some(cb) = self.callbacks.on_rumble {
            let c_rumble = XboxPadRumble::from(rumble);
            unsafe {
                cb(self.callbacks.user_data, &c_rumble);
            }
        }
    }
}

pub struct XboxPadHandle {
    callbacks: XboxPadCallbacks,
    active: Arc<AtomicBool>,
    session: Mutex<Option<NanoSessionHandle>>,
}

unsafe fn cstr_to_string(ptr: *const c_char) -> String {
    if ptr.is_null() {
        return String::new();
    }
    CStr::from_ptr(ptr).to_string_lossy().into_owned()
}

fn parse_builtin_ice_servers(
    builtin_nodes: &str,
    builtin_user: Option<String>,
    builtin_pass: Option<String>,
) -> Vec<IceServer> {
    let mut out = Vec::new();
    let mut seen_stun_hosts = std::collections::HashSet::new();
    for raw_entry in builtin_nodes.split(|c| c == ',' || c == ';' || c == '\n') {
        let trimmed = raw_entry.trim();
        if trimmed.is_empty() {
            continue;
        }
        let entry = match trimmed.split_once('|') {
            Some((_label, addr)) => addr.trim(),
            None => trimmed,
        };
        if entry.is_empty() {
            continue;
        }
        let host_port = entry
            .strip_prefix("turns:")
            .or_else(|| entry.strip_prefix("turn:"))
            .or_else(|| entry.strip_prefix("stuns:"))
            .or_else(|| entry.strip_prefix("stun:"))
            .unwrap_or(entry);
        let stun_host = host_port.split('?').next().unwrap_or(host_port).trim();
        if !stun_host.is_empty() && seen_stun_hosts.insert(stun_host.to_ascii_lowercase()) {
            out.push(IceServer {
                urls: format!("stun:{stun_host}"),
                username: None,
                credential: None,
            });
        }
        if builtin_user.is_some()
            || builtin_pass.is_some()
            || entry.starts_with("turn:")
            || entry.starts_with("turns:")
        {
            out.push(IceServer {
                urls: if entry.starts_with("turn:") || entry.starts_with("turns:") {
                    entry.to_owned()
                } else {
                    format!("turn:{host_port}")
                },
                username: builtin_user.clone(),
                credential: builtin_pass.clone(),
            });
        }
    }
    out
}

fn build_session_config(
    raw: &XboxPadConfig,
    sink: Arc<CallbackSink>,
) -> Result<NanoSessionConfig, NanoError> {
    let session_id = unsafe { cstr_to_string(raw.session_id) };
    let stream_type = unsafe { cstr_to_string(raw.stream_type) };
    let base_uri = unsafe { cstr_to_string(raw.base_uri) };
    let gs_token = unsafe { cstr_to_string(raw.gs_token) };
    let connect_user_token = unsafe { cstr_to_string(raw.connect_user_token) };
    let preferred_language = unsafe { cstr_to_string(raw.preferred_language) };
    let ice_server_url = unsafe { cstr_to_string(raw.ice_server_url) };
    let ice_server_username = unsafe { cstr_to_string(raw.ice_server_username) };
    let ice_server_credential = unsafe { cstr_to_string(raw.ice_server_credential) };

    if gs_token.trim().is_empty() || base_uri.trim().is_empty() {
        return Err(NanoError::MissingStreamingToken);
    }
    if session_id.trim().is_empty() {
        return Err(NanoError::InvalidSessionId);
    }

    let platform = if stream_type.eq_ignore_ascii_case("cloud") {
        Platform::Cloud
    } else {
        Platform::Home
    };

    let mut auth = AuthBundle::default();
    let token_snapshot = StreamingTokenSnapshot {
        gs_token,
        base_uri: base_uri.clone(),
        created_at_ms: None,
        expires_at_ms: None,
    };
    match platform {
        Platform::Home => auth.home = Some(token_snapshot),
        Platform::Cloud => auth.cloud = Some(token_snapshot),
    }
    if !connect_user_token.trim().is_empty() {
        auth.web = Some(WebTokenSnapshot {
            raw: connect_user_token,
            not_after_ms: None,
        });
    }

    let resolution = if raw.resolution > 0 {
        raw.resolution
    } else {
        1080
    };
    let mut request = default_stream_request(platform, session_id);
    request.base_uri = base_uri;
    request.preferred_language = if preferred_language.trim().is_empty() {
        "en-US".to_owned()
    } else {
        preferred_language
    };
    request.video.height = resolution as u32;
    request.video.width = match resolution {
        720 => 1280,
        1080 | 1081 => 1920,
        1440 => 2560,
        _ => 1920,
    };

    let mut extra_ice_servers = Vec::new();
    let trimmed_ice = ice_server_url.trim();
    if trimmed_ice.eq_ignore_ascii_case("off") {
        // Explicitly disabled by user
    } else if trimmed_ice.is_empty() || trimmed_ice.eq_ignore_ascii_case("builtin") {
        // Optional compile-time sealed relay nodes (per-build obfuscated in build.rs;
        // empty in open-source builds unless configured via build environment variables).
        if let Some(builtin_nodes) = unseal_builtin_str(BUILTIN_RELAY_NODES_SEALED, 1) {
            let builtin_user = unseal_builtin_str(BUILTIN_RELAY_USER_SEALED, 2);
            let builtin_pass = unseal_builtin_str(BUILTIN_RELAY_PASS_SEALED, 3);
            extra_ice_servers.extend(parse_builtin_ice_servers(
                &builtin_nodes,
                builtin_user,
                builtin_pass,
            ));
        }
    } else {
        let user_opt = if ice_server_username.trim().is_empty() {
            None
        } else {
            Some(ice_server_username.trim().to_owned())
        };
        let pass_opt = if ice_server_credential.trim().is_empty() {
            None
        } else {
            Some(ice_server_credential.trim().to_owned())
        };
        // Support multiple custom ICE servers separated by comma, semicolon, or newline.
        for raw_entry in trimmed_ice.split(|c| c == ',' || c == ';' || c == '\n') {
            let entry = raw_entry.trim();
            if entry.is_empty() {
                continue;
            }
            let normalized_url = if entry.starts_with("stun:")
                || entry.starts_with("stuns:")
                || entry.starts_with("turn:")
                || entry.starts_with("turns:")
            {
                entry.to_owned()
            } else if user_opt.is_some() || pass_opt.is_some() {
                format!("turn:{entry}")
            } else {
                format!("stun:{entry}")
            };
            // If user configured a TURN server, also register its companion STUN URL on the same
            // host:port so coturn provides BOTH zero-bandwidth P2P hole-punching (srflx) AND TURN relay.
            if let Some(rest) = normalized_url.strip_prefix("turn:") {
                let host_port = rest.split('?').next().unwrap_or(rest);
                extra_ice_servers.push(IceServer {
                    urls: format!("stun:{host_port}"),
                    username: None,
                    credential: None,
                });
            }
            extra_ice_servers.push(IceServer {
                urls: normalized_url,
                username: user_opt.clone(),
                credential: pass_opt.clone(),
            });
        }
    }

    let max_video_delay_ms = if raw.max_video_delay_ms == 0 {
        80
    } else {
        raw.max_video_delay_ms.clamp(30, 300) as u64
    };

    let force_region_ip_str = unsafe { cstr_to_string(raw.force_region_ip) };
    let force_region_ip = if force_region_ip_str.trim().is_empty() {
        None
    } else {
        Some(force_region_ip_str.trim().to_owned())
    };

    Ok(NanoSessionConfig {
        auth,
        request,
        stereo_audio_enabled: raw.stereo_audio_enabled,
        max_touchpoints: 10,
        coop: raw.coop,
        network_mode: raw.network_mode,
        max_video_delay_ms,
        max_video_bitrate_kbps: raw.max_video_bitrate_kbps,
        force_region_ip,
        extra_ice_servers,
        video_sink: Some(sink.clone()),
        audio_sink: Some(sink.clone()),
        event_sink: Some(sink),
    })
}

include!(concat!(env!("OUT_DIR"), "/builtin_relay_sealed.rs"));

fn unseal_builtin_str(sealed: &[u8], domain: u8) -> Option<String> {
    if !BUILTIN_RELAY_PRESENT || sealed.is_empty() {
        return None;
    }
    let bytes: Vec<u8> = sealed
        .iter()
        .enumerate()
        .map(|(i, &b)| {
            let k = BUILTIN_RELAY_KEY[(i.wrapping_mul(7).wrapping_add(domain as usize)) % BUILTIN_RELAY_KEY.len()];
            let salt = (i as u8).wrapping_mul(31).wrapping_add(domain.wrapping_mul(17));
            b ^ k ^ salt
        })
        .collect();
    String::from_utf8(bytes)
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
}

#[no_mangle]
pub extern "C" fn xboxpad_has_builtin_ice() -> bool {
    BUILTIN_RELAY_PRESENT && !BUILTIN_RELAY_NODES_SEALED.is_empty()
}

#[no_mangle]
pub extern "C" fn xboxpad_create(callbacks: XboxPadCallbacks) -> *mut XboxPadHandle {
    let handle = Box::new(XboxPadHandle {
        callbacks,
        active: Arc::new(AtomicBool::new(false)),
        session: Mutex::new(None),
    });
    Box::into_raw(handle)
}

#[no_mangle]
pub extern "C" fn xboxpad_start(
    handle: *mut XboxPadHandle,
    config: *const XboxPadConfig,
) -> i32 {
    if handle.is_null() || config.is_null() {
        return -1;
    }
    let handle_ref = unsafe { &*handle };
    let config_ref = unsafe { &*config };

    // Stop any previous active session first.
    xboxpad_stop(handle);

    handle_ref.active.store(true, Ordering::Release);
    let sink = Arc::new(CallbackSink::new(
        handle_ref.callbacks,
        Arc::clone(&handle_ref.active),
    ));

    let session_config = match build_session_config(config_ref, Arc::clone(&sink)) {
        Ok(cfg) => cfg,
        Err(err) => {
            sink.update_status("failed", &err.to_string(), true);
            handle_ref.active.store(false, Ordering::Release);
            return -2;
        }
    };

    match NanoSessionHandle::start(session_config) {
        Ok(session_handle) => {
            if let Ok(mut guard) = handle_ref.session.lock() {
                *guard = Some(session_handle);
                0
            } else {
                handle_ref.active.store(false, Ordering::Release);
                -3
            }
        }
        Err(err) => {
            sink.update_status("failed", &err.to_string(), true);
            handle_ref.active.store(false, Ordering::Release);
            -4
        }
    }
}

#[no_mangle]
pub extern "C" fn xboxpad_stop(handle: *mut XboxPadHandle) {
    if handle.is_null() {
        return;
    }
    let handle_ref = unsafe { &*handle };
    handle_ref.active.store(false, Ordering::SeqCst);
    let existing = handle_ref
        .session
        .lock()
        .ok()
        .and_then(|mut guard| guard.take());
    if let Some(mut session) = existing {
        let _ = session.stop();
    }
}

#[no_mangle]
pub extern "C" fn xboxpad_destroy(handle: *mut XboxPadHandle) {
    if handle.is_null() {
        return;
    }
    xboxpad_stop(handle);
    unsafe {
        drop(Box::from_raw(handle));
    }
}

#[no_mangle]
pub extern "C" fn xboxpad_send_input(
    handle: *mut XboxPadHandle,
    frame: *const XboxPadInputFrame,
) -> i32 {
    if handle.is_null() || frame.is_null() {
        return -1;
    }
    let handle_ref = unsafe { &*handle };
    if !handle_ref.active.load(Ordering::Acquire) {
        return -2;
    }
    let input_frame = InputFrame::from(unsafe { *frame });
    let Ok(guard) = handle_ref.session.lock() else {
        return -3;
    };
    let Some(session) = guard.as_ref() else {
        return -4;
    };
    if session.send_gamepad_frame(input_frame).is_ok() {
        0
    } else {
        -5
    }
}

#[no_mangle]
pub extern "C" fn xboxpad_request_keyframe(handle: *mut XboxPadHandle) -> i32 {
    if handle.is_null() {
        return -1;
    }
    let handle_ref = unsafe { &*handle };
    if !handle_ref.active.load(Ordering::Acquire) {
        return -2;
    }
    let Ok(guard) = handle_ref.session.lock() else {
        return -3;
    };
    let Some(session) = guard.as_ref() else {
        return -4;
    };
    if session.request_keyframe().is_ok() {
        0
    } else {
        -5
    }
}

#[no_mangle]
pub extern "C" fn xboxpad_nano_set_live_bitrate_kbps(
    handle: *mut XboxPadHandle,
    kbps: u32,
) -> i32 {
    if handle.is_null() {
        return -1;
    }
    let handle_ref = unsafe { &*handle };
    if !handle_ref.active.load(Ordering::Acquire) {
        return -2;
    }
    let Ok(guard) = handle_ref.session.lock() else {
        return -3;
    };
    let Some(session) = guard.as_ref() else {
        return -4;
    };
    if session.set_live_bitrate_kbps(kbps).is_ok() {
        0
    } else {
        -5
    }
}

#[no_mangle]
pub extern "C" fn xboxpad_nano_set_live_video_delay_ms(
    handle: *mut XboxPadHandle,
    delay_ms: u32,
) -> i32 {
    if handle.is_null() {
        return -1;
    }
    let handle_ref = unsafe { &*handle };
    if !handle_ref.active.load(Ordering::Acquire) {
        return -2;
    }
    let Ok(guard) = handle_ref.session.lock() else {
        return -3;
    };
    let Some(session) = guard.as_ref() else {
        return -4;
    };
    if session.set_live_video_delay_ms(delay_ms).is_ok() {
        0
    } else {
        -5
    }
}

#[no_mangle]
pub extern "C" fn xboxpad_send_mic_opus(
    handle: *mut XboxPadHandle,
    data: *const u8,
    len: usize,
    duration_ms: u32,
) -> i32 {
    if handle.is_null() || data.is_null() || len == 0 {
        return -1;
    }
    let handle_ref = unsafe { &*handle };
    if !handle_ref.active.load(Ordering::Acquire) {
        return -2;
    }
    let slice = unsafe { std::slice::from_raw_parts(data, len) };
    let Ok(guard) = handle_ref.session.lock() else {
        return -3;
    };
    let Some(session) = guard.as_ref() else {
        return -4;
    };
    if session.send_mic_opus(slice.to_vec(), duration_ms).is_ok() {
        0
    } else {
        -5
    }
}

#[no_mangle]
pub extern "C" fn xboxpad_set_gamepad_connected(
    handle: *mut XboxPadHandle,
    gamepad_index: u8,
    connected: bool,
) -> i32 {
    if handle.is_null() {
        return -1;
    }
    let handle_ref = unsafe { &*handle };
    if !handle_ref.active.load(Ordering::Acquire) {
        return -2;
    }
    let Ok(guard) = handle_ref.session.lock() else {
        return -3;
    };
    let Some(session) = guard.as_ref() else {
        return -4;
    };
    if session.set_gamepad_connected(gamepad_index, connected).is_ok() {
        0
    } else {
        -5
    }
}

#[no_mangle]
pub extern "C" fn xboxpad_send_mouse(
    handle: *mut XboxPadHandle,
    x: i32,
    y: i32,
    wheel_x: i32,
    wheel_y: i32,
    buttons: u8,
    relative: u8,
) -> i32 {
    if handle.is_null() {
        return -1;
    }
    let handle_ref = unsafe { &*handle };
    if !handle_ref.active.load(Ordering::Acquire) {
        return -2;
    }
    let Ok(guard) = handle_ref.session.lock() else {
        return -3;
    };
    let Some(session) = guard.as_ref() else {
        return -4;
    };
    let frame = MouseFrame {
        x,
        y,
        wheel_x,
        wheel_y,
        buttons,
        relative,
    };
    if session.send_mouse_frame(frame).is_ok() {
        0
    } else {
        -5
    }
}

#[no_mangle]
pub extern "C" fn xboxpad_send_keyboard(
    handle: *mut XboxPadHandle,
    key_code: u8,
    pressed: bool,
) -> i32 {
    if handle.is_null() {
        return -1;
    }
    let handle_ref = unsafe { &*handle };
    if !handle_ref.active.load(Ordering::Acquire) {
        return -2;
    }
    let Ok(guard) = handle_ref.session.lock() else {
        return -3;
    };
    let Some(session) = guard.as_ref() else {
        return -4;
    };
    let frame = KeyboardFrame {
        is_pressed: pressed,
        key_code,
    };
    if session.send_keyboard_frame(frame).is_ok() {
        0
    } else {
        -5
    }
}

fn build_smartglass_power_on_packet(live_id: &str) -> Option<Vec<u8>> {
    let cleaned = live_id.trim().to_ascii_uppercase();
    if cleaned.is_empty() || !cleaned.is_ascii() || cleaned.len() > 64 {
        return None;
    }
    let id_bytes = cleaned.as_bytes();
    let mut payload = Vec::with_capacity(id_bytes.len() + 3);
    payload.push(0x00);
    payload.push(id_bytes.len() as u8);
    payload.extend_from_slice(id_bytes);
    payload.push(0x00);

    let payload_len = payload.len() as u16;
    let mut packet = Vec::with_capacity(6 + payload.len());
    packet.push(0xDD);
    packet.push(0x02);
    packet.push((payload_len >> 8) as u8);
    packet.push((payload_len & 0xFF) as u8);
    packet.push(0x00);
    packet.push(0x00);
    packet.extend_from_slice(&payload);
    Some(packet)
}

#[cfg(unix)]
fn collect_ipv4_broadcast_targets() -> Vec<std::net::Ipv4Addr> {
    let mut targets = vec![std::net::Ipv4Addr::BROADCAST];
    let mut ifaddr_ptr: *mut libc::ifaddrs = std::ptr::null_mut();
    if unsafe { libc::getifaddrs(&mut ifaddr_ptr) } != 0 || ifaddr_ptr.is_null() {
        return targets;
    }
    let mut current = ifaddr_ptr;
    while !current.is_null() {
        let ifa = unsafe { &*current };
        let flags = ifa.ifa_flags as i32;
        let is_up = (flags & libc::IFF_UP) != 0;
        let is_loopback = (flags & libc::IFF_LOOPBACK) != 0;
        let has_broadcast = (flags & libc::IFF_BROADCAST) != 0;
        if is_up
            && !is_loopback
            && has_broadcast
            && !ifa.ifa_addr.is_null()
            && !ifa.ifa_netmask.is_null()
        {
            let addr = unsafe { &*ifa.ifa_addr };
            let mask = unsafe { &*ifa.ifa_netmask };
            if addr.sa_family == libc::AF_INET as libc::sa_family_t
                && mask.sa_family == libc::AF_INET as libc::sa_family_t
            {
                let sin_addr = unsafe { &*(ifa.ifa_addr as *const libc::sockaddr_in) };
                let sin_mask = unsafe { &*(ifa.ifa_netmask as *const libc::sockaddr_in) };
                let ip_u32 = u32::from_be(sin_addr.sin_addr.s_addr);
                let mask_u32 = u32::from_be(sin_mask.sin_addr.s_addr);
                let bcast = std::net::Ipv4Addr::from(ip_u32 | !mask_u32);
                if !bcast.is_unspecified() && !targets.contains(&bcast) {
                    targets.push(bcast);
                }
            }
        }
        current = ifa.ifa_next;
    }
    unsafe { libc::freeifaddrs(ifaddr_ptr) };
    targets
}

#[cfg(not(unix))]
fn collect_ipv4_broadcast_targets() -> Vec<std::net::Ipv4Addr> {
    vec![std::net::Ipv4Addr::BROADCAST]
}

/// Send native Xbox SmartGlass Power-On (`0xDD02`) UDP port 5050 LAN wake burst.
/// Returns 0 if dispatched cleanly, non-zero on invalid LiveID.
#[no_mangle]
pub extern "C" fn xboxpad_wake_console_lan(live_id: *const c_char) -> i32 {
    let id_str = unsafe { cstr_to_string(live_id) };
    let Some(packet) = build_smartglass_power_on_packet(&id_str) else {
        return -1;
    };
    std::thread::spawn(move || {
        let Ok(sock) = std::net::UdpSocket::bind("0.0.0.0:0") else {
            crate::nano_log!("local SmartGlass wake failed: UdpSocket::bind error");
            return;
        };
        let _ = sock.set_broadcast(true);
        let targets = collect_ipv4_broadcast_targets();
        crate::nano_log!(
            "local SmartGlass UDP 5050 wake burst targets={} liveIdLen={}",
            targets.len(),
            id_str.trim().len()
        );
        for attempt in 0..5 {
            for ip in &targets {
                let _ = sock.send_to(&packet, (*ip, 5050));
            }
            if attempt < 4 {
                std::thread::sleep(std::time::Duration::from_millis(180));
            }
        }
    });
    0
}

// --- Zero-Leak Relay Node Location & STUN Latency Probe ---

static RELAY_GEO_CACHE: std::sync::OnceLock<Mutex<std::collections::HashMap<String, String>>> =
    std::sync::OnceLock::new();

#[derive(Debug, Clone)]
struct ParsedRelayProbeTarget {
    index: usize,
    explicit_label: Option<String>,
    host: String,
    port: u16,
    is_builtin: bool,
}

fn parse_relay_probe_targets(raw_list: &str, is_builtin: bool) -> Vec<ParsedRelayProbeTarget> {
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for raw_entry in raw_list.split(|c| c == ',' || c == ';' || c == '\n') {
        let trimmed = raw_entry.trim();
        if trimmed.is_empty() {
            continue;
        }
        let (explicit_label, url_part) = match trimmed.split_once('|') {
            Some((lbl, rest)) => {
                let clean_lbl = lbl.trim();
                (
                    if clean_lbl.is_empty() {
                        None
                    } else {
                        Some(clean_lbl.to_owned())
                    },
                    rest.trim(),
                )
            }
            None => (None, trimmed),
        };
        if url_part.is_empty() {
            continue;
        }
        let no_scheme = url_part
            .strip_prefix("turns:")
            .or_else(|| url_part.strip_prefix("turn:"))
            .or_else(|| url_part.strip_prefix("stuns:"))
            .or_else(|| url_part.strip_prefix("stun:"))
            .unwrap_or(url_part);
        let host_port = no_scheme.split('?').next().unwrap_or(no_scheme).trim();
        if host_port.is_empty() {
            continue;
        }
        let default_port: u16 = if url_part.starts_with("turns:") || url_part.starts_with("stuns:") {
            5349
        } else {
            3478
        };
        let (host, port) = if let Some(rest) = host_port.strip_prefix('[') {
            // IPv6 literal: [::1]:3478
            if let Some((h, after)) = rest.split_once(']') {
                let p = after
                    .strip_prefix(':')
                    .and_then(|s| s.parse::<u16>().ok())
                    .unwrap_or(default_port);
                (h.to_owned(), p)
            } else {
                continue;
            }
        } else if let Some((h, p_str)) = host_port.rsplit_once(':') {
            if let Ok(p) = p_str.parse::<u16>() {
                (h.trim().to_owned(), p)
            } else {
                (host_port.to_owned(), default_port)
            }
        } else {
            (host_port.to_owned(), default_port)
        };
        if host.is_empty() {
            continue;
        }
        let dedup_key = format!("{}:{port}", host.to_ascii_lowercase());
        if !seen.insert(dedup_key) {
            continue;
        }
        out.push(ParsedRelayProbeTarget {
            index: out.len() + 1,
            explicit_label,
            host,
            port,
            is_builtin,
        });
    }
    out
}

fn build_stun_binding_request(txn_id: &[u8; 12]) -> [u8; 20] {
    let mut pkt = [0u8; 20];
    pkt[0] = 0x00;
    pkt[1] = 0x01; // Binding Request
    pkt[2] = 0x00;
    pkt[3] = 0x00; // Length = 0
    pkt[4] = 0x21;
    pkt[5] = 0x12;
    pkt[6] = 0xA4;
    pkt[7] = 0x42; // RFC 5389 Magic Cookie
    pkt[8..20].copy_from_slice(txn_id);
    pkt
}

fn is_valid_stun_binding_response(buf: &[u8], txn_id: &[u8; 12]) -> bool {
    buf.len() >= 20
        && buf[0] == 0x01
        && buf[1] == 0x01
        && buf[4..8] == [0x21, 0x12, 0xA4, 0x42]
        && &buf[8..20] == txn_id
}

fn probe_stun_udp_rtt(addr: std::net::SocketAddr) -> Option<i64> {
    let bind_addr = if addr.is_ipv6() { "[::]:0" } else { "0.0.0.0:0" };
    let sock = std::net::UdpSocket::bind(bind_addr).ok()?;
    let _ = sock.connect(addr);
    let _ = sock.set_read_timeout(Some(std::time::Duration::from_millis(850)));

    let now_nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(1);
    let mut txn_id = [0u8; 12];
    let raw = now_nanos.to_le_bytes();
    for i in 0..12 {
        txn_id[i] = raw[i % raw.len()] ^ ((i as u8).wrapping_mul(37)).wrapping_add(addr.port() as u8);
    }
    let req = build_stun_binding_request(&txn_id);
    let mut buf = [0u8; 512];

    for _attempt in 0..2 {
        let start = std::time::Instant::now();
        if sock.send(&req).is_err() {
            continue;
        }
        if let Ok(n) = sock.recv(&mut buf) {
            if is_valid_stun_binding_response(&buf[..n], &txn_id) {
                let ms = start.elapsed().as_millis().max(1) as i64;
                return Some(ms);
            }
        }
    }
    None
}

fn probe_tcp_rtt(addr: std::net::SocketAddr) -> Option<i64> {
    let start = std::time::Instant::now();
    if std::net::TcpStream::connect_timeout(&addr, std::time::Duration::from_millis(1400)).is_ok() {
        Some(start.elapsed().as_millis().max(1) as i64)
    } else {
        None
    }
}

fn translate_country_zh(code: &str, name: &str) -> String {
    match code.to_ascii_uppercase().as_str() {
        "CN" => "中国".to_owned(),
        "HK" => "中国香港".to_owned(),
        "MO" => "中国澳门".to_owned(),
        "TW" => "中国台湾".to_owned(),
        "JP" => "日本".to_owned(),
        "KR" => "韩国".to_owned(),
        "SG" => "新加坡".to_owned(),
        "US" => "美国".to_owned(),
        "CA" => "加拿大".to_owned(),
        "GB" | "UK" => "英国".to_owned(),
        "DE" => "德国".to_owned(),
        "FR" => "法国".to_owned(),
        "NL" => "荷兰".to_owned(),
        "AU" => "澳大利亚".to_owned(),
        "MY" => "马来西亚".to_owned(),
        "TH" => "泰国".to_owned(),
        "VN" => "越南".to_owned(),
        "IN" => "印度".to_owned(),
        "RU" => "俄罗斯".to_owned(),
        _ => name.trim().to_owned(),
    }
}

fn translate_city_zh(raw: &str) -> String {
    let lower = raw.trim().to_ascii_lowercase();
    match lower.as_str() {
        "beijing" => "北京",
        "shanghai" => "上海",
        "shenzhen" => "深圳",
        "guangzhou" => "广州",
        "hangzhou" => "杭州",
        "chengdu" => "成都",
        "chongqing" => "重庆",
        "nanjing" => "南京",
        "suzhou" => "苏州",
        "wuhan" => "武汉",
        "tianjin" => "天津",
        "qingdao" => "青岛",
        "ningbo" => "宁波",
        "hefei" => "合肥",
        "zhengzhou" => "郑州",
        "changsha" => "长沙",
        "fuzhou" => "福州",
        "xiamen" => "厦门",
        "guiyang" => "贵阳",
        "jinan" => "济南",
        "xi'an" | "xian" => "西安",
        "dalian" => "大连",
        "shenyang" => "沈阳",
        "kunming" => "昆明",
        "nanning" => "南宁",
        "haikou" => "海口",
        "hong kong" | "central" | "kowloon" => "香港",
        "taipei" => "台北",
        "tokyo" => "东京",
        "osaka" => "大阪",
        "seoul" => "首尔",
        "singapore" => "新加坡",
        "los angeles" => "洛杉矶",
        "san jose" => "圣何塞",
        "san francisco" => "旧金山",
        "seattle" => "西雅图",
        "silicon valley" | "santa clara" => "硅谷",
        "new york" => "纽约",
        "dallas" => "达拉斯",
        "chicago" => "芝加哥",
        "ashburn" => "阿什本",
        "frankfurt" => "法兰克福",
        "london" => "伦敦",
        "amsterdam" => "阿姆斯特丹",
        "paris" => "巴黎",
        "sydney" => "悉尼",
        "melbourne" => "墨尔本",
        "toronto" => "多伦多",
        "vancouver" => "温哥华",
        _ => return raw.trim().to_owned(),
    }
    .to_owned()
}

fn format_geo_label(country_code: &str, country: &str, region: &str, city: &str) -> String {
    let cc = country_code.trim().to_ascii_uppercase();
    if cc == "HK" {
        return "中国香港".to_owned();
    }
    if cc == "MO" {
        return "中国澳门".to_owned();
    }
    if cc == "SG" {
        return "新加坡".to_owned();
    }
    let zh_country = translate_country_zh(&cc, country);
    let place_raw = if !city.trim().is_empty() {
        city.trim()
    } else {
        region.trim()
    };
    let zh_place = translate_city_zh(place_raw);
    if zh_country.is_empty() {
        return zh_place;
    }
    if zh_place.is_empty() || zh_place == zh_country || zh_country.ends_with(&zh_place) {
        return zh_country;
    }
    format!("{zh_country} · {zh_place}")
}

fn resolve_geo_label_https(ip: std::net::IpAddr) -> Option<String> {
    if ip.is_loopback() {
        return Some("本机环回".to_owned());
    }
    if let std::net::IpAddr::V4(v4) = ip {
        if v4.is_private() || v4.is_link_local() {
            return Some("局域网节点".to_owned());
        }
    }
    let ip_str = ip.to_string();
    let cache = RELAY_GEO_CACHE.get_or_init(|| Mutex::new(std::collections::HashMap::new()));
    if let Ok(guard) = cache.lock() {
        if let Some(hit) = guard.get(&ip_str) {
            return Some(hit.clone());
        }
    }

    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .ok()?;
    let label = rt.block_on(async {
        let client = reqwest::Client::builder()
            .timeout(std::time::Duration::from_millis(2400))
            .user_agent("XboxPad/1.0")
            .build()
            .ok()?;

        // Primary: HTTPS ipwho.is (TLS encrypted, never leaks target IP over plaintext HTTP)
        if let Ok(resp) = client.get(format!("https://ipwho.is/{ip_str}")).send().await {
            if let Ok(val) = resp.json::<serde_json::Value>().await {
                if val.get("success").and_then(|v| v.as_bool()).unwrap_or(true) {
                    let cc = val.get("country_code").and_then(|v| v.as_str()).unwrap_or("");
                    let country = val.get("country").and_then(|v| v.as_str()).unwrap_or("");
                    let region = val.get("region").and_then(|v| v.as_str()).unwrap_or("");
                    let city = val.get("city").and_then(|v| v.as_str()).unwrap_or("");
                    let formatted = format_geo_label(cc, country, region, city);
                    if !formatted.is_empty() {
                        return Some(formatted);
                    }
                }
            }
        }

        // Fallback: HTTPS api.ip.sb
        if let Ok(resp) = client.get(format!("https://api.ip.sb/geoip/{ip_str}")).send().await {
            if let Ok(val) = resp.json::<serde_json::Value>().await {
                let cc = val.get("country_code").and_then(|v| v.as_str()).unwrap_or("");
                let country = val.get("country").and_then(|v| v.as_str()).unwrap_or("");
                let region = val.get("region").and_then(|v| v.as_str()).unwrap_or("");
                let city = val.get("city").and_then(|v| v.as_str()).unwrap_or("");
                let formatted = format_geo_label(cc, country, region, city);
                if !formatted.is_empty() {
                    return Some(formatted);
                }
            }
        }
        None
    });

    if let Some(ref resolved) = label {
        if let Ok(mut guard) = cache.lock() {
            guard.insert(ip_str, resolved.clone());
        }
    }
    label
}

#[no_mangle]
pub extern "C" fn xboxpad_probe_relay_nodes_json(custom_ice_url: *const c_char) -> *mut c_char {
    let custom_str = unsafe { cstr_to_string(custom_ice_url) };
    let trimmed = custom_str.trim();
    let targets = if !trimmed.is_empty()
        && !trimmed.eq_ignore_ascii_case("builtin")
        && !trimmed.eq_ignore_ascii_case("off")
    {
        parse_relay_probe_targets(trimmed, false)
    } else if let Some(builtin_nodes) = unseal_builtin_str(BUILTIN_RELAY_NODES_SEALED, 1) {
        parse_relay_probe_targets(&builtin_nodes, true)
    } else {
        Vec::new()
    };

    if targets.is_empty() {
        return CString::new("[]").map(CString::into_raw).unwrap_or(std::ptr::null_mut());
    }

    let results: Mutex<Vec<serde_json::Value>> = Mutex::new(Vec::with_capacity(targets.len()));
    std::thread::scope(|scope| {
        for target in &targets {
            let results_ref = &results;
            scope.spawn(move || {
                use std::net::ToSocketAddrs;
                let resolved_addr = (target.host.as_str(), target.port)
                    .to_socket_addrs()
                    .ok()
                    .and_then(|mut iter| {
                        let addrs: Vec<std::net::SocketAddr> = iter.by_ref().collect();
                        addrs
                            .iter()
                            .copied()
                            .find(|a| a.is_ipv4())
                            .or_else(|| addrs.first().copied())
                    });

                let (rtt_ms, transport, location) = if let Some(addr) = resolved_addr {
                    let (rtt, proto) = if let Some(ms) = probe_stun_udp_rtt(addr) {
                        (ms, "UDP")
                    } else if let Some(ms) = probe_tcp_rtt(addr) {
                        (ms, "TCP")
                    } else {
                        (-1, "")
                    };
                    let loc = target
                        .explicit_label
                        .clone()
                        .or_else(|| resolve_geo_label_https(addr.ip()))
                        .unwrap_or_else(|| {
                            if target.is_builtin {
                                format!("加速节点 #{}", target.index)
                            } else {
                                format!("自建节点 #{}", target.index)
                            }
                        });
                    (rtt, proto, loc)
                } else {
                    let loc = target.explicit_label.clone().unwrap_or_else(|| {
                        if target.is_builtin {
                            format!("加速节点 #{}", target.index)
                        } else {
                            format!("自建节点 #{}", target.index)
                        }
                    });
                    (-1, "", loc)
                };

                let entry = serde_json::json!({
                    "index": target.index,
                    "location": location,
                    "rttMs": rtt_ms,
                    "reachable": rtt_ms > 0,
                    "isBuiltIn": target.is_builtin,
                    "transport": transport,
                });
                if let Ok(mut guard) = results_ref.lock() {
                    guard.push(entry);
                }
            });
        }
    });

    let mut list = results.into_inner().unwrap_or_default();
    list.sort_by(|a, b| {
        let ra = a.get("reachable").and_then(|v| v.as_bool()).unwrap_or(false);
        let rb = b.get("reachable").and_then(|v| v.as_bool()).unwrap_or(false);
        let ta = a.get("rttMs").and_then(|v| v.as_i64()).unwrap_or(99999);
        let tb = b.get("rttMs").and_then(|v| v.as_i64()).unwrap_or(99999);
        let ia = a.get("index").and_then(|v| v.as_u64()).unwrap_or(0);
        let ib = b.get("index").and_then(|v| v.as_u64()).unwrap_or(0);
        rb.cmp(&ra).then_with(|| ta.cmp(&tb)).then_with(|| ia.cmp(&ib))
    });

    let json = serde_json::to_string(&list).unwrap_or_else(|_| "[]".to_owned());
    CString::new(json)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn xboxpad_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::channels::InputPacket;

    #[test]
    fn smartglass_power_on_packet_matches_xbox_udp_5050_spec() {
        let pkt = build_smartglass_power_on_packet("fd0012345678abcd").expect("valid live id");
        assert_eq!(pkt[0], 0xDD);
        assert_eq!(pkt[1], 0x02);
        // payload = 0x00 + len(16) + 16 ascii bytes + 0x00 = 19 bytes
        assert_eq!(u16::from_be_bytes([pkt[2], pkt[3]]), 19);
        assert_eq!(pkt[6], 0x00);
        assert_eq!(pkt[7], 16);
        assert_eq!(&pkt[8..24], b"FD0012345678ABCD");
        assert_eq!(pkt[24], 0x00);
        assert!(build_smartglass_power_on_packet("   ").is_none());
    }

    #[test]
    fn ffi_input_frame_preserves_axes_and_y_inversion_contract() {
        // W3C/nano-rs convention: pushing stick UP passes y = -1.0 into nano-rs,
        // which negates it to +32767 for Xbox.
        let c_frame = XboxPadInputFrame {
            gamepad_index: 0,
            nexus: 0,
            menu: 0,
            view: 0,
            a: 1,
            b: 0,
            x: 0,
            y: 0,
            dpad_up: 0,
            dpad_down: 0,
            dpad_left: 0,
            dpad_right: 0,
            left_shoulder: 0,
            right_shoulder: 0,
            left_thumb: 0,
            right_thumb: 0,
            left_thumb_x: 1.0,
            left_thumb_y: -1.0,
            right_thumb_x: 0.0,
            right_thumb_y: 0.0,
            left_trigger: 0.5,
            right_trigger: 1.0,
        };
        let input = InputFrame::from(c_frame);
        let pkt = InputPacket::with_data(1, vec![], vec![input], vec![], 1920, 1080);
        let bytes = pkt.to_bytes(1000.0);
        // Header (14) + count (1) + index (1) + button_mask (2) = offset 18 for LX, 20 for LY
        let mask = u16::from_le_bytes([bytes[16], bytes[17]]);
        let lx = i16::from_le_bytes([bytes[18], bytes[19]]);
        let ly = i16::from_le_bytes([bytes[20], bytes[21]]);
        assert_eq!(mask, 16); // A button
        assert_eq!(lx, 32767);
        assert_eq!(ly, 32767); // UP on Xbox
    }

    #[test]
    fn ffi_create_and_destroy_lifecycle() {
        let cb = XboxPadCallbacks {
            user_data: std::ptr::null_mut(),
            on_video_frame: None,
            on_audio_frame: None,
            on_status: None,
            on_stats: None,
            on_rumble: None,
        };
        let handle = xboxpad_create(cb);
        assert!(!handle.is_null());
        assert_eq!(xboxpad_nano_set_live_bitrate_kbps(std::ptr::null_mut(), 12_000), -1);
        assert_eq!(xboxpad_nano_set_live_video_delay_ms(std::ptr::null_mut(), 140), -1);
        assert_eq!(xboxpad_nano_set_live_bitrate_kbps(handle, 12_000), -2);
        assert_eq!(xboxpad_nano_set_live_video_delay_ms(handle, 140), -2);
        xboxpad_stop(handle);
        xboxpad_destroy(handle);
    }

    #[test]
    fn relay_probe_target_parser_supports_labels_and_deduplicates() {
        let targets = parse_relay_probe_targets(
            "香港|turn:relay1.example:3478?transport=udp, stun:relay1.example:3478, turns:relay2.example, 127.0.0.1:5000",
            true,
        );
        assert_eq!(targets.len(), 3);
        assert_eq!(targets[0].explicit_label.as_deref(), Some("香港"));
        assert_eq!(targets[0].host, "relay1.example");
        assert_eq!(targets[0].port, 3478);
        assert_eq!(targets[1].explicit_label, None);
        assert_eq!(targets[1].host, "relay2.example");
        assert_eq!(targets[1].port, 5349);
        assert_eq!(targets[2].host, "127.0.0.1");
        assert_eq!(targets[2].port, 5000);
    }

    #[test]
    fn geo_label_formatter_localizes_asia_and_global_cities() {
        assert_eq!(format_geo_label("HK", "Hong Kong", "Hong Kong", "Hong Kong"), "中国香港");
        assert_eq!(format_geo_label("CN", "China", "Guangdong", "Shenzhen"), "中国 · 深圳");
        assert_eq!(format_geo_label("JP", "Japan", "Tokyo", "Tokyo"), "日本 · 东京");
        assert_eq!(format_geo_label("SG", "Singapore", "Singapore", "Singapore"), "新加坡");
        assert_eq!(format_geo_label("US", "United States", "California", "Los Angeles"), "美国 · 洛杉矶");
    }

    #[test]
    fn builtin_ice_parser_deduplicates_stun_hosts_across_udp_and_tcp() {
        let servers = parse_builtin_ice_servers(
            "主节点|turn:relay-a.example:3478?transport=udp,\
             主节点|turn:relay-a.example:3478?transport=tcp,\
             备节点|turn:relay-b.example:3478?transport=udp,\
             备节点|turn:relay-b.example:3478?transport=tcp",
            Some("testuser".to_owned()),
            Some("testpass".to_owned()),
        );
        let stun_urls: Vec<&str> = servers
            .iter()
            .filter(|s| s.urls.starts_with("stun:"))
            .map(|s| s.urls.as_str())
            .collect();
        let turn_urls: Vec<&str> = servers
            .iter()
            .filter(|s| s.urls.starts_with("turn:"))
            .map(|s| s.urls.as_str())
            .collect();
        assert_eq!(
            stun_urls,
            vec!["stun:relay-a.example:3478", "stun:relay-b.example:3478"]
        );
        assert_eq!(turn_urls.len(), 4);
        assert!(servers
            .iter()
            .filter(|s| s.urls.starts_with("turn:"))
            .all(|s| s.username.as_deref() == Some("testuser")
                && s.credential.as_deref() == Some("testpass")));
    }

    #[test]
    fn stun_binding_packet_and_response_validator_work() {
        let txn = [1u8, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
        let req = build_stun_binding_request(&txn);
        assert_eq!(&req[0..8], &[0x00, 0x01, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42]);
        let mut resp = req;
        resp[0] = 0x01;
        resp[1] = 0x01;
        assert!(is_valid_stun_binding_response(&resp, &txn));
        resp[8] ^= 0xFF;
        assert!(!is_valid_stun_binding_response(&resp, &txn));
    }
}
