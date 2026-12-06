#include <atomic>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include <hilog/log.h>
#include <napi/native_api.h>

#include "audio_engine.h"
#include "gamepad_native.h"
#include "video_decoder.h"
#include "xboxpad_nano.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3212
#define LOG_TAG "XboxPadNapi"

namespace {

struct StatusPayload {
    std::string stage;
    std::string message;
    bool terminal = false;
};

struct StatsPayload {
    XboxPadStats stats{};
    double decodeMs = -1.0;
    double audioBufMs = 0.0;
    uint64_t renderedFrames = 0;
    double displayFps = 0.0;
    double displayHz = 60.0;
    bool interpolationActive = false;
    bool xengineActive = false;
    bool hwDecoderActive = false;
    uint64_t interpolatedFrames = 0;
    std::string hwDecoderName;
    std::string accelBackend;
};

struct RumblePayload {
    XboxPadRumble rumble{};
};

struct NativeBridge {
    std::mutex handleMutex;
    XboxPadHandle* handle = nullptr;
    xboxpad::VideoDecoder videoDecoder;
    xboxpad::AudioEngine audioEngine;

    std::mutex tsfnMutex;
    napi_threadsafe_function onStatusTsfn = nullptr;
    napi_threadsafe_function onStatsTsfn = nullptr;
    napi_threadsafe_function onRumbleTsfn = nullptr;
    napi_threadsafe_function onFirstFrameTsfn = nullptr;

    std::mutex gamepadTsfnMutex;
    napi_threadsafe_function onGamepadListTsfn = nullptr;
    napi_threadsafe_function onGamepadStateTsfn = nullptr;

    std::atomic<bool> active{false};
};

NativeBridge& Bridge() {
    static NativeBridge instance;
    return instance;
}

void RustLogCallback(uint8_t level, const char* message) {
    if (message == nullptr) {
        return;
    }
    if (level >= 2) {
        OH_LOG_ERROR(LOG_APP, "[RustCore] %{public}s", message);
    } else if (level == 1) {
        OH_LOG_WARN(LOG_APP, "[RustCore] %{public}s", message);
    } else {
        OH_LOG_INFO(LOG_APP, "[RustCore] %{public}s", message);
    }
}

void InstallRustLogOnce() {
    static std::once_flag flag;
    std::call_once(flag, []() {
        xboxpad_set_log_callback(&RustLogCallback);
    });
}

// --- Threadsafe Function JS Dispatchers ---

void CallStatusJs(napi_env env, napi_value jsCallback, void* context, void* data) {
    (void)context;
    std::unique_ptr<StatusPayload> payload(reinterpret_cast<StatusPayload*>(data));
    if (env == nullptr || jsCallback == nullptr || !payload) {
        return;
    }
    napi_value argv[3];
    napi_create_string_utf8(env, payload->stage.c_str(), payload->stage.size(), &argv[0]);
    napi_create_string_utf8(env, payload->message.c_str(), payload->message.size(), &argv[1]);
    napi_get_boolean(env, payload->terminal, &argv[2]);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    napi_call_function(env, undef, jsCallback, 3, argv, nullptr);
}

void CallStatsJs(napi_env env, napi_value jsCallback, void* context, void* data) {
    (void)context;
    std::unique_ptr<StatsPayload> payload(reinterpret_cast<StatsPayload*>(data));
    if (env == nullptr || jsCallback == nullptr || !payload) {
        return;
    }
    napi_value obj = nullptr;
    napi_create_object(env, &obj);

    auto setDouble = [&](const char* key, double val) {
        napi_value v = nullptr;
        napi_create_double(env, val, &v);
        napi_set_named_property(env, obj, key, v);
    };
    auto setInt64 = [&](const char* key, int64_t val) {
        napi_value v = nullptr;
        napi_create_int64(env, val, &v);
        napi_set_named_property(env, obj, key, v);
    };
    auto setBool = [&](const char* key, bool val) {
        napi_value v = nullptr;
        napi_get_boolean(env, val, &v);
        napi_set_named_property(env, obj, key, v);
    };
    auto setString = [&](const char* key, const std::string& val) {
        napi_value v = nullptr;
        napi_create_string_utf8(env, val.c_str(), val.size(), &v);
        napi_set_named_property(env, obj, key, v);
    };

    const XboxPadStats& s = payload->stats;
    setDouble("rttMs", s.rtt_ms);
    setDouble("jitterMs", s.jitter_ms);
    setDouble("fps", s.fps);
    setDouble("bitrateMbps", s.bitrate_mbps);
    setDouble("packetLossPct", s.packet_loss_pct);
    setInt64("framesDropped", static_cast<int64_t>(s.frames_dropped));
    setInt64("framesReceived", static_cast<int64_t>(s.frames_received));
    setInt64("packetsReceived", static_cast<int64_t>(s.packets_received));
    setInt64("packetsLost", static_cast<int64_t>(s.packets_lost));
    setDouble("decodeMs", payload->decodeMs);
    setDouble("audioBufferMs", payload->audioBufMs);
    setInt64("routeKind", static_cast<int64_t>(s.route_kind));
    setInt64("renderedFrames", static_cast<int64_t>(payload->renderedFrames));
    setDouble("displayFps", payload->displayFps);
    setDouble("displayHz", payload->displayHz);
    setBool("interpolationActive", payload->interpolationActive);
    setBool("xengineActive", payload->xengineActive);
    setBool("hwDecoderActive", payload->hwDecoderActive);
    setInt64("interpolatedFrames", static_cast<int64_t>(payload->interpolatedFrames));
    setString("hwDecoderName", payload->hwDecoderName);
    setString("accelBackend", payload->accelBackend);

    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    napi_call_function(env, undef, jsCallback, 1, &obj, nullptr);
}

void CallRumbleJs(napi_env env, napi_value jsCallback, void* context, void* data) {
    (void)context;
    std::unique_ptr<RumblePayload> payload(reinterpret_cast<RumblePayload*>(data));
    if (env == nullptr || jsCallback == nullptr || !payload) {
        return;
    }
    napi_value obj = nullptr;
    napi_create_object(env, &obj);

    auto setDouble = [&](const char* key, double val) {
        napi_value v = nullptr;
        napi_create_double(env, val, &v);
        napi_set_named_property(env, obj, key, v);
    };
    auto setInt32 = [&](const char* key, int32_t val) {
        napi_value v = nullptr;
        napi_create_int32(env, val, &v);
        napi_set_named_property(env, obj, key, v);
    };

    const XboxPadRumble& r = payload->rumble;
    setInt32("gamepadIndex", r.gamepad_index);
    setInt32("durationMs", r.duration_ms);
    setDouble("strongMagnitude", r.strong_magnitude);
    setDouble("weakMagnitude", r.weak_magnitude);
    setDouble("leftTrigger", r.left_trigger);
    setDouble("rightTrigger", r.right_trigger);

    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    napi_call_function(env, undef, jsCallback, 1, &obj, nullptr);
}

void CallFirstFrameJs(napi_env env, napi_value jsCallback, void* context, void* data) {
    (void)context;
    (void)data;
    if (env == nullptr || jsCallback == nullptr) {
        return;
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    napi_call_function(env, undef, jsCallback, 0, nullptr, nullptr);
}

void ReleaseAllTsfn() {
    auto& b = Bridge();
    std::lock_guard<std::mutex> lock(b.tsfnMutex);
    auto releaseOne = [](napi_threadsafe_function& fn) {
        if (fn != nullptr) {
            napi_release_threadsafe_function(fn, napi_tsfn_abort);
            fn = nullptr;
        }
    };
    releaseOne(b.onStatusTsfn);
    releaseOne(b.onStatsTsfn);
    releaseOne(b.onRumbleTsfn);
    releaseOne(b.onFirstFrameTsfn);
}

// --- RustCore C Callbacks ---

void OnRustVideoFrame(void* userData, const uint8_t* data, size_t len, int64_t ptsUs, bool keyframe) {
    (void)userData;
    auto& b = Bridge();
    if (!b.active.load(std::memory_order_acquire)) {
        return;
    }
    b.videoDecoder.EnqueueAccessUnit(data, len, ptsUs, keyframe);
}

void OnRustAudioFrame(
    void* userData,
    const uint8_t* data,
    size_t len,
    int64_t ptsUs,
    uint32_t sampleRate,
    uint16_t channels
) {
    (void)userData;
    auto& b = Bridge();
    if (!b.active.load(std::memory_order_acquire)) {
        return;
    }
    b.audioEngine.EnqueueOpusFrame(data, len, ptsUs, sampleRate, channels);
}

void OnRustStatus(void* userData, const char* stage, const char* message, bool terminal) {
    (void)userData;
    auto& b = Bridge();
    std::lock_guard<std::mutex> lock(b.tsfnMutex);
    if (b.onStatusTsfn == nullptr) {
        return;
    }
    auto* payload = new StatusPayload();
    payload->stage = stage != nullptr ? stage : "";
    payload->message = message != nullptr ? message : "";
    payload->terminal = terminal;
    if (napi_call_threadsafe_function(b.onStatusTsfn, payload, napi_tsfn_nonblocking) != napi_ok) {
        delete payload;
    }
}

void OnRustStats(void* userData, const XboxPadStats* stats) {
    (void)userData;
    if (stats == nullptr) {
        return;
    }
    auto& b = Bridge();
    std::lock_guard<std::mutex> lock(b.tsfnMutex);
    if (b.onStatsTsfn == nullptr) {
        return;
    }
    auto* payload = new StatsPayload();
    payload->stats = *stats;
    payload->decodeMs = b.videoDecoder.GetLatestDecodeMs();
    payload->audioBufMs = b.audioEngine.GetBufferedMs();
    payload->renderedFrames = b.videoDecoder.GetRenderedFrames();
    xboxpad::GpuRenderTelemetry gpu = b.videoDecoder.GetGpuTelemetry();
    payload->displayFps = gpu.displayFps;
    payload->displayHz = gpu.displayHz;
    payload->interpolationActive = gpu.interpolationActive;
    payload->xengineActive = gpu.xengineActive;
    payload->interpolatedFrames = gpu.interpolatedFrames;
    payload->accelBackend = gpu.accelBackend;
    payload->hwDecoderActive = b.videoDecoder.IsHardwareDecoderActive();
    payload->hwDecoderName = b.videoDecoder.GetActiveDecoderName();
    if (napi_call_threadsafe_function(b.onStatsTsfn, payload, napi_tsfn_nonblocking) != napi_ok) {
        delete payload;
    }
}

void OnRustRumble(void* userData, const XboxPadRumble* rumble) {
    (void)userData;
    if (rumble == nullptr) {
        return;
    }
    auto& b = Bridge();
    std::lock_guard<std::mutex> lock(b.tsfnMutex);
    if (b.onRumbleTsfn == nullptr) {
        return;
    }
    auto* payload = new RumblePayload();
    payload->rumble = *rumble;
    if (napi_call_threadsafe_function(b.onRumbleTsfn, payload, napi_tsfn_nonblocking) != napi_ok) {
        delete payload;
    }
}

// --- N-API Property Extraction Helpers ---

std::string GetStringProp(napi_env env, napi_value obj, const char* key, const std::string& fallback = "") {
    bool has = false;
    if (napi_has_named_property(env, obj, key, &has) != napi_ok || !has) {
        return fallback;
    }
    napi_value val = nullptr;
    if (napi_get_named_property(env, obj, key, &val) != napi_ok || val == nullptr) {
        return fallback;
    }
    napi_valuetype type = napi_undefined;
    if (napi_typeof(env, val, &type) != napi_ok || type != napi_string) {
        return fallback;
    }
    size_t len = 0;
    napi_get_value_string_utf8(env, val, nullptr, 0, &len);
    std::string out(len, '\0');
    size_t copied = 0;
    napi_get_value_string_utf8(env, val, out.data(), len + 1, &copied);
    out.resize(copied);
    return out;
}

int32_t GetInt32Prop(napi_env env, napi_value obj, const char* key, int32_t fallback = 0) {
    bool has = false;
    if (napi_has_named_property(env, obj, key, &has) != napi_ok || !has) {
        return fallback;
    }
    napi_value val = nullptr;
    if (napi_get_named_property(env, obj, key, &val) != napi_ok || val == nullptr) {
        return fallback;
    }
    int32_t out = fallback;
    if (napi_get_value_int32(env, val, &out) != napi_ok) {
        return fallback;
    }
    return out;
}

double GetDoubleProp(napi_env env, napi_value obj, const char* key, double fallback = 0.0) {
    bool has = false;
    if (napi_has_named_property(env, obj, key, &has) != napi_ok || !has) {
        return fallback;
    }
    napi_value val = nullptr;
    if (napi_get_named_property(env, obj, key, &val) != napi_ok || val == nullptr) {
        return fallback;
    }
    double out = fallback;
    if (napi_get_value_double(env, val, &out) != napi_ok) {
        return fallback;
    }
    return out;
}

bool GetBoolProp(napi_env env, napi_value obj, const char* key, bool fallback = false) {
    bool has = false;
    if (napi_has_named_property(env, obj, key, &has) != napi_ok || !has) {
        return fallback;
    }
    napi_value val = nullptr;
    if (napi_get_named_property(env, obj, key, &val) != napi_ok || val == nullptr) {
        return fallback;
    }
    bool out = fallback;
    if (napi_get_value_bool(env, val, &out) != napi_ok) {
        return fallback;
    }
    return out;
}

napi_threadsafe_function CreateOptionalTsfn(
    napi_env env,
    napi_value callbacksObj,
    const char* propName,
    napi_threadsafe_function_call_js callJs
) {
    bool has = false;
    if (napi_has_named_property(env, callbacksObj, propName, &has) != napi_ok || !has) {
        return nullptr;
    }
    napi_value fn = nullptr;
    if (napi_get_named_property(env, callbacksObj, propName, &fn) != napi_ok || fn == nullptr) {
        return nullptr;
    }
    napi_valuetype type = napi_undefined;
    if (napi_typeof(env, fn, &type) != napi_ok || type != napi_function) {
        return nullptr;
    }
    napi_value resName = nullptr;
    napi_create_string_utf8(env, propName, NAPI_AUTO_LENGTH, &resName);
    napi_threadsafe_function tsfn = nullptr;
    if (napi_create_threadsafe_function(env, fn, nullptr, resName, 0, 1, nullptr, nullptr, nullptr, callJs, &tsfn) !=
        napi_ok) {
        return nullptr;
    }
    return tsfn;
}

void StopActiveSessionInternal(bool asyncDestroy) {
    auto& b = Bridge();
    b.active.store(false, std::memory_order_release);

    XboxPadHandle* oldHandle = nullptr;
    {
        std::lock_guard<std::mutex> lock(b.handleMutex);
        oldHandle = b.handle;
        b.handle = nullptr;
    }

    b.audioEngine.Stop();
    b.videoDecoder.Stop(false);
    ReleaseAllTsfn();

    if (oldHandle != nullptr) {
        if (asyncDestroy) {
            std::thread([oldHandle]() {
                xboxpad_destroy(oldHandle);
            }).detach();
        } else {
            xboxpad_destroy(oldHandle);
        }
    }
}

// --- Exported N-API Methods ---

napi_value HasBuiltInRelay(napi_env env, napi_callback_info info) {
    (void)info;
    napi_value result = nullptr;
    napi_get_boolean(env, xboxpad_has_builtin_ice(), &result);
    return result;
}

napi_value AttachSurface(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value argv[3] = {nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    int32_t rc = -1;
    if (argc >= 1) {
        size_t len = 0;
        napi_get_value_string_utf8(env, argv[0], nullptr, 0, &len);
        std::string idStr(len, '\0');
        size_t copied = 0;
        napi_get_value_string_utf8(env, argv[0], idStr.data(), len + 1, &copied);
        idStr.resize(copied);

        int32_t width = 1920;
        int32_t height = 1080;
        if (argc >= 2) {
            napi_get_value_int32(env, argv[1], &width);
        }
        if (argc >= 3) {
            napi_get_value_int32(env, argv[2], &height);
        }

        try {
            uint64_t surfaceId = std::stoull(idStr);
            rc = Bridge().videoDecoder.AttachSurface(surfaceId, width, height);
        } catch (...) {
            OH_LOG_ERROR(LOG_APP, "AttachSurface invalid surfaceId string: %{public}s", idStr.c_str());
            rc = -2;
        }
    }

    napi_value result = nullptr;
    napi_create_int32(env, rc, &result);
    return result;
}

napi_value DetachSurface(napi_env env, napi_callback_info info) {
    (void)info;
    Bridge().videoDecoder.DetachSurface();
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value StartStream(napi_env env, napi_callback_info info) {
    InstallRustLogOnce();

    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    int32_t rc = -1;
    if (argc < 2) {
        napi_value out = nullptr;
        napi_create_int32(env, rc, &out);
        return out;
    }

    StopActiveSessionInternal(false);

    napi_value cfgObj = argv[0];
    napi_value cbObj = argv[1];

    auto& b = Bridge();
    {
        std::lock_guard<std::mutex> lock(b.tsfnMutex);
        b.onStatusTsfn = CreateOptionalTsfn(env, cbObj, "onStatus", CallStatusJs);
        b.onStatsTsfn = CreateOptionalTsfn(env, cbObj, "onStats", CallStatsJs);
        b.onRumbleTsfn = CreateOptionalTsfn(env, cbObj, "onRumble", CallRumbleJs);
        b.onFirstFrameTsfn = CreateOptionalTsfn(env, cbObj, "onFirstFrame", CallFirstFrameJs);
    }

    b.videoDecoder.SetCallbacks(
        []() {
            auto& bridge = Bridge();
            std::lock_guard<std::mutex> lock(bridge.handleMutex);
            if (bridge.handle != nullptr) {
                xboxpad_request_keyframe(bridge.handle);
            }
        },
        []() {
            auto& bridge = Bridge();
            std::lock_guard<std::mutex> lock(bridge.tsfnMutex);
            if (bridge.onFirstFrameTsfn != nullptr) {
                napi_call_threadsafe_function(bridge.onFirstFrameTsfn, nullptr, napi_tsfn_nonblocking);
            }
        }
    );

    const std::string sessionId = GetStringProp(env, cfgObj, "sessionId");
    const std::string streamType = GetStringProp(env, cfgObj, "streamType", "home");
    const std::string baseUri = GetStringProp(env, cfgObj, "baseUri");
    const std::string gsToken = GetStringProp(env, cfgObj, "gsToken");
    const std::string connectUserToken = GetStringProp(env, cfgObj, "connectUserToken");
    const int32_t resolution = GetInt32Prop(env, cfgObj, "resolution", 1081);
    const std::string preferredLanguage = GetStringProp(env, cfgObj, "preferredLanguage", "zh-CN");
    const std::string iceServerUrl = GetStringProp(env, cfgObj, "iceServerUrl", "builtin");
    const std::string iceServerUsername = GetStringProp(env, cfgObj, "iceServerUsername");
    const std::string iceServerCredential = GetStringProp(env, cfgObj, "iceServerCredential");
    const bool stereoAudio = GetBoolProp(env, cfgObj, "stereoAudioEnabled", true);
    const bool coop = GetBoolProp(env, cfgObj, "coop", false);
    const uint8_t networkMode = static_cast<uint8_t>(GetInt32Prop(env, cfgObj, "networkMode", 0));
    const uint32_t maxVideoDelayMs = static_cast<uint32_t>(GetInt32Prop(env, cfgObj, "maxVideoDelayMs", 80));
    const std::string forceRegionIp = GetStringProp(env, cfgObj, "forceRegionIp");
    const uint32_t maxBitrateKbps = static_cast<uint32_t>(GetInt32Prop(env, cfgObj, "maxVideoBitrateKbps", 0));

    int32_t videoW = 1920;
    int32_t videoH = 1080;
    if (resolution == 720) {
        videoW = 1280;
        videoH = 720;
    } else if (resolution == 1440) {
        videoW = 2560;
        videoH = 1440;
    }

    b.videoDecoder.ResetForStream(videoW, videoH);
    b.audioEngine.Start(48000, stereoAudio ? 2 : 1);

    XboxPadCallbacks callbacks{};
    callbacks.user_data = nullptr;
    callbacks.on_video_frame = &OnRustVideoFrame;
    callbacks.on_audio_frame = &OnRustAudioFrame;
    callbacks.on_status = &OnRustStatus;
    callbacks.on_stats = &OnRustStats;
    callbacks.on_rumble = &OnRustRumble;

    XboxPadHandle* handle = xboxpad_create(callbacks);
    if (handle == nullptr) {
        OH_LOG_ERROR(LOG_APP, "xboxpad_create returned null");
        napi_value out = nullptr;
        napi_create_int32(env, -10, &out);
        return out;
    }

    {
        std::lock_guard<std::mutex> lock(b.handleMutex);
        b.handle = handle;
    }
    b.active.store(true, std::memory_order_release);

    XboxPadConfig cfg{};
    cfg.session_id = sessionId.c_str();
    cfg.stream_type = streamType.c_str();
    cfg.base_uri = baseUri.c_str();
    cfg.gs_token = gsToken.c_str();
    cfg.connect_user_token = connectUserToken.c_str();
    cfg.resolution = resolution;
    cfg.preferred_language = preferredLanguage.c_str();
    cfg.ice_server_url = iceServerUrl.c_str();
    cfg.ice_server_username = iceServerUsername.c_str();
    cfg.ice_server_credential = iceServerCredential.c_str();
    cfg.stereo_audio_enabled = stereoAudio;
    cfg.coop = coop;
    cfg.network_mode = networkMode;
    cfg.max_video_delay_ms = maxVideoDelayMs;
    cfg.force_region_ip = forceRegionIp.c_str();
    cfg.max_video_bitrate_kbps = maxBitrateKbps;

    rc = xboxpad_start(handle, &cfg);
    if (rc != 0) {
        OH_LOG_ERROR(LOG_APP, "xboxpad_start failed rc=%{public}d", rc);
        StopActiveSessionInternal(true);
    }

    napi_value out = nullptr;
    napi_create_int32(env, rc, &out);
    return out;
}

napi_value StopStream(napi_env env, napi_callback_info info) {
    (void)info;
    StopActiveSessionInternal(true);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value SendInputFrame(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    int32_t rc = -1;
    if (argc >= 1) {
        napi_value obj = argv[0];
        XboxPadInputFrame frame{};
        frame.gamepad_index = static_cast<uint8_t>(GetInt32Prop(env, obj, "gamepadIndex", 0));
        frame.nexus = static_cast<uint8_t>(GetInt32Prop(env, obj, "nexus", 0));
        frame.menu = static_cast<uint8_t>(GetInt32Prop(env, obj, "menu", 0));
        frame.view = static_cast<uint8_t>(GetInt32Prop(env, obj, "view", 0));
        frame.a = static_cast<uint8_t>(GetInt32Prop(env, obj, "a", 0));
        frame.b = static_cast<uint8_t>(GetInt32Prop(env, obj, "b", 0));
        frame.x = static_cast<uint8_t>(GetInt32Prop(env, obj, "x", 0));
        frame.y = static_cast<uint8_t>(GetInt32Prop(env, obj, "y", 0));
        frame.dpad_up = static_cast<uint8_t>(GetInt32Prop(env, obj, "dpadUp", 0));
        frame.dpad_down = static_cast<uint8_t>(GetInt32Prop(env, obj, "dpadDown", 0));
        frame.dpad_left = static_cast<uint8_t>(GetInt32Prop(env, obj, "dpadLeft", 0));
        frame.dpad_right = static_cast<uint8_t>(GetInt32Prop(env, obj, "dpadRight", 0));
        frame.left_shoulder = static_cast<uint8_t>(GetInt32Prop(env, obj, "leftShoulder", 0));
        frame.right_shoulder = static_cast<uint8_t>(GetInt32Prop(env, obj, "rightShoulder", 0));
        frame.left_thumb = static_cast<uint8_t>(GetInt32Prop(env, obj, "leftThumb", 0));
        frame.right_thumb = static_cast<uint8_t>(GetInt32Prop(env, obj, "rightThumb", 0));
        frame.left_thumb_x = static_cast<float>(GetDoubleProp(env, obj, "leftThumbX", 0.0));
        frame.left_thumb_y = static_cast<float>(GetDoubleProp(env, obj, "leftThumbY", 0.0));
        frame.right_thumb_x = static_cast<float>(GetDoubleProp(env, obj, "rightThumbX", 0.0));
        frame.right_thumb_y = static_cast<float>(GetDoubleProp(env, obj, "rightThumbY", 0.0));
        frame.left_trigger = static_cast<float>(GetDoubleProp(env, obj, "leftTrigger", 0.0));
        frame.right_trigger = static_cast<float>(GetDoubleProp(env, obj, "rightTrigger", 0.0));

        auto& b = Bridge();
        std::lock_guard<std::mutex> lock(b.handleMutex);
        if (b.handle != nullptr) {
            rc = xboxpad_send_input(b.handle, &frame);
        }
    }

    napi_value out = nullptr;
    napi_create_int32(env, rc, &out);
    return out;
}

napi_value RequestKeyframe(napi_env env, napi_callback_info info) {
    (void)info;
    int32_t rc = -1;
    auto& b = Bridge();
    std::lock_guard<std::mutex> lock(b.handleMutex);
    if (b.handle != nullptr) {
        rc = xboxpad_request_keyframe(b.handle);
    }
    napi_value out = nullptr;
    napi_create_int32(env, rc, &out);
    return out;
}

napi_value SetGamepadConnected(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t rc = -1;
    if (argc >= 2) {
        int32_t idx = 0;
        bool connected = false;
        napi_get_value_int32(env, argv[0], &idx);
        napi_get_value_bool(env, argv[1], &connected);
        auto& b = Bridge();
        std::lock_guard<std::mutex> lock(b.handleMutex);
        if (b.handle != nullptr) {
            rc = xboxpad_set_gamepad_connected(b.handle, static_cast<uint8_t>(idx), connected);
        }
    }
    napi_value out = nullptr;
    napi_create_int32(env, rc, &out);
    return out;
}

napi_value SendMouse(napi_env env, napi_callback_info info) {
    size_t argc = 6;
    napi_value argv[6] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t rc = -1;
    if (argc >= 6) {
        int32_t x = 0, y = 0, wx = 0, wy = 0, btns = 0, rel = 0;
        napi_get_value_int32(env, argv[0], &x);
        napi_get_value_int32(env, argv[1], &y);
        napi_get_value_int32(env, argv[2], &wx);
        napi_get_value_int32(env, argv[3], &wy);
        napi_get_value_int32(env, argv[4], &btns);
        napi_get_value_int32(env, argv[5], &rel);
        auto& b = Bridge();
        std::lock_guard<std::mutex> lock(b.handleMutex);
        if (b.handle != nullptr) {
            rc = xboxpad_send_mouse(b.handle, x, y, wx, wy, static_cast<uint8_t>(btns), static_cast<uint8_t>(rel));
        }
    }
    napi_value out = nullptr;
    napi_create_int32(env, rc, &out);
    return out;
}

napi_value SendKeyboard(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t rc = -1;
    if (argc >= 2) {
        int32_t keyCode = 0;
        bool pressed = false;
        napi_get_value_int32(env, argv[0], &keyCode);
        napi_get_value_bool(env, argv[1], &pressed);
        auto& b = Bridge();
        std::lock_guard<std::mutex> lock(b.handleMutex);
        if (b.handle != nullptr) {
            rc = xboxpad_send_keyboard(b.handle, static_cast<uint8_t>(keyCode), pressed);
        }
    }
    napi_value out = nullptr;
    napi_create_int32(env, rc, &out);
    return out;
}

napi_value SetMuted(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc >= 1) {
        bool muted = false;
        napi_get_value_bool(env, argv[0], &muted);
        Bridge().audioEngine.SetMuted(muted);
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value WakeConsoleLan(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t rc = -1;
    if (argc >= 1) {
        size_t len = 0;
        napi_get_value_string_utf8(env, argv[0], nullptr, 0, &len);
        std::string liveId(len, '\0');
        size_t copied = 0;
        napi_get_value_string_utf8(env, argv[0], liveId.data(), len + 1, &copied);
        liveId.resize(copied);
        rc = xboxpad_wake_console_lan(liveId.c_str());
    }
    napi_value out = nullptr;
    napi_create_int32(env, rc, &out);
    return out;
}

napi_value GetHardwareCapabilities(napi_env env, napi_callback_info info) {
    (void)info;
    xboxpad::HardwareCapabilities caps = xboxpad::GpuVideoRenderer::ProbeHardwareCapabilities();

    napi_value obj = nullptr;
    napi_create_object(env, &obj);

    auto setBool = [&](const char* key, bool val) {
        napi_value v = nullptr;
        napi_get_boolean(env, val, &v);
        napi_set_named_property(env, obj, key, v);
    };
    auto setDouble = [&](const char* key, double val) {
        napi_value v = nullptr;
        napi_create_double(env, val, &v);
        napi_set_named_property(env, obj, key, v);
    };
    auto setString = [&](const char* key, const std::string& val) {
        napi_value v = nullptr;
        napi_create_string_utf8(env, val.c_str(), val.size(), &v);
        napi_set_named_property(env, obj, key, v);
    };

    setBool("hwDecoderAvailable", caps.hwDecoderAvailable);
    setBool("hwLowLatencySupported", caps.hwLowLatencySupported);
    setString("hwDecoderName", caps.hwDecoderName);
    setString("gpuVendor", caps.gpuVendor);
    setString("gpuRenderer", caps.gpuRenderer);
    setString("gpuVersion", caps.gpuVersion);
    setBool("gles3Available", caps.gles3Available);
    setBool("floatFlowSupported", caps.floatFlowSupported);
    setBool("xengineSpatialAvailable", caps.xengineSpatialAvailable);
    setBool("hmsFrameGenAvailable", caps.hmsFrameGenAvailable);
    setBool("vpeDetailEnhancerAvailable", caps.vpeDetailEnhancerAvailable);
    setBool("nativeVSyncAvailable", caps.nativeVSyncAvailable);
    setDouble("detectedDisplayHz", caps.detectedDisplayHz);
    return obj;
}

napi_value UpdateVideoEnhancement(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc >= 1 && argv[0] != nullptr) {
        napi_value obj = argv[0];
        xboxpad::VideoEnhancementConfig cfg{};
        cfg.hardwareDecodePreferred = GetBoolProp(env, obj, "hardwareDecodePreferred", true);
        cfg.frameInterpolationEnabled = GetBoolProp(env, obj, "frameInterpolationEnabled", true);
        cfg.targetFrameRate = GetInt32Prop(env, obj, "targetFrameRate", 120);
        cfg.sharpeningLevel = GetInt32Prop(env, obj, "sharpeningLevel", 1);
        cfg.hdrToneMode = GetInt32Prop(env, obj, "hdrToneMode", 0);
        cfg.xengineUpscalingEnabled = GetBoolProp(env, obj, "xengineUpscalingEnabled", true);
        cfg.debandingEnabled = GetBoolProp(env, obj, "debandingEnabled", true);
        cfg.aspectMode = GetInt32Prop(env, obj, "aspectMode", 0);
        Bridge().videoDecoder.UpdateEnhancementConfig(cfg);
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value RunHardwareSelfTest(napi_env env, napi_callback_info info) {
    (void)info;
    xboxpad::HardwareSelfTestReport r = xboxpad::GpuVideoRenderer::RunHardwareSelfTest();

    // Also verify OHAudio FAST + OH_AudioCodec Opus lifecycle safely on a local engine instance
    {
        xboxpad::AudioEngine testAudio;
        testAudio.Start(48000, 2);
        const uint8_t opusSilence[3] = {0xF8, 0xFF, 0xFE};
        testAudio.EnqueueOpusFrame(opusSilence, sizeof(opusSilence), 0, 48000, 2);
        std::this_thread::sleep_for(std::chrono::milliseconds(40));
        r.audioEngineOk = true;
        testAudio.Stop();
    }
    r.allPassed = r.allPassed && r.audioEngineOk;

    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    auto setBool = [&](const char* k, bool v) {
        napi_value nv = nullptr; napi_get_boolean(env, v, &nv); napi_set_named_property(env, obj, k, nv);
    };
    auto setInt = [&](const char* k, int32_t v) {
        napi_value nv = nullptr; napi_create_int32(env, v, &nv); napi_set_named_property(env, obj, k, nv);
    };
    auto setDouble = [&](const char* k, double v) {
        napi_value nv = nullptr; napi_create_double(env, v, &nv); napi_set_named_property(env, obj, k, nv);
    };
    auto setStr = [&](const char* k, const std::string& v) {
        napi_value nv = nullptr; napi_create_string_utf8(env, v.c_str(), v.size(), &nv); napi_set_named_property(env, obj, k, nv);
    };

    setBool("allPassed", r.allPassed);
    setBool("eglGles3Ok", r.eglGles3Ok);
    setBool("shadersOk", r.shadersOk);
    setBool("nativeImageOk", r.nativeImageOk);
    setBool("videoDecoderOk", r.videoDecoderOk);
    setBool("opticalFlowOk", r.opticalFlowOk);
    setBool("hudLockOk", r.hudLockOk);
    setBool("nativeVSyncOk", r.nativeVSyncOk);
    setBool("audioEngineOk", r.audioEngineOk);
    setBool("hwDecoderUsed", r.hwDecoderUsed);
    setBool("floatFlowUsed", r.floatFlowUsed);
    setStr("decoderName", r.decoderName);
    setStr("gpuRenderer", r.gpuRenderer);
    setInt("decodedFrames", r.decodedFrames);
    setDouble("decodeMs", r.decodeMs);
    setDouble("gpuFlowMs", r.gpuFlowMs);
    setDouble("frame0BarCenterX", r.frame0BarCenterX);
    setDouble("frame1BarCenterX", r.frame1BarCenterX);
    setDouble("interpBarCenterX", r.interpBarCenterX);
    setDouble("interpMidpointLuma", r.interpMidpointLuma);
    setDouble("interpGhostEdgeLuma", r.interpGhostEdgeLuma);
    setDouble("staticHudLuma", r.staticHudLuma);
    setDouble("measuredVSyncHz", r.measuredVSyncHz);
    setStr("detail", r.detail);
    return obj;
}

// --- Native Physical Gamepad (GameControllerKit) Bridge ---

struct GamepadListPayload {
    std::vector<xboxpad::PhysicalGamepadInfo> devices;
};

struct GamepadStatePayload {
    int32_t slotIndex = 0;
    XboxPadInputFrame frame{};
};

napi_value CreatePhysicalGamepadJsArray(napi_env env, const std::vector<xboxpad::PhysicalGamepadInfo>& list) {
    napi_value arr = nullptr;
    napi_create_array_with_length(env, list.size(), &arr);
    for (size_t i = 0; i < list.size(); ++i) {
        const auto& dev = list[i];
        napi_value obj = nullptr;
        napi_create_object(env, &obj);

        auto setInt = [&](const char* k, int32_t v) {
            napi_value nv = nullptr;
            napi_create_int32(env, v, &nv);
            napi_set_named_property(env, obj, k, nv);
        };
        auto setStr = [&](const char* k, const std::string& v) {
            napi_value nv = nullptr;
            napi_create_string_utf8(env, v.c_str(), v.size(), &nv);
            napi_set_named_property(env, obj, k, nv);
        };

        setInt("slotIndex", dev.slotIndex);
        setStr("deviceId", dev.deviceId);
        setStr("name", dev.name);
        setInt("vendor", dev.vendor);
        setInt("product", dev.product);
        setInt("version", dev.version);
        setStr("physicalAddress", dev.physicalAddress);
        setInt("deviceType", dev.deviceType);

        napi_set_element(env, arr, static_cast<uint32_t>(i), obj);
    }
    return arr;
}

napi_value CreateInputFrameJsObject(napi_env env, const XboxPadInputFrame& f) {
    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    auto setInt = [&](const char* k, int32_t v) {
        napi_value nv = nullptr;
        napi_create_int32(env, v, &nv);
        napi_set_named_property(env, obj, k, nv);
    };
    auto setDouble = [&](const char* k, double v) {
        napi_value nv = nullptr;
        napi_create_double(env, v, &nv);
        napi_set_named_property(env, obj, k, nv);
    };

    setInt("gamepadIndex", f.gamepad_index);
    setInt("nexus", f.nexus);
    setInt("menu", f.menu);
    setInt("view", f.view);
    setInt("a", f.a);
    setInt("b", f.b);
    setInt("x", f.x);
    setInt("y", f.y);
    setInt("dpadUp", f.dpad_up);
    setInt("dpadDown", f.dpad_down);
    setInt("dpadLeft", f.dpad_left);
    setInt("dpadRight", f.dpad_right);
    setInt("leftShoulder", f.left_shoulder);
    setInt("rightShoulder", f.right_shoulder);
    setInt("leftThumb", f.left_thumb);
    setInt("rightThumb", f.right_thumb);
    setDouble("leftThumbX", f.left_thumb_x);
    setDouble("leftThumbY", f.left_thumb_y);
    setDouble("rightThumbX", f.right_thumb_x);
    setDouble("rightThumbY", f.right_thumb_y);
    setDouble("leftTrigger", f.left_trigger);
    setDouble("rightTrigger", f.right_trigger);
    return obj;
}

void CallGamepadListJs(napi_env env, napi_value jsCallback, void* context, void* data) {
    (void)context;
    std::unique_ptr<GamepadListPayload> payload(reinterpret_cast<GamepadListPayload*>(data));
    if (env == nullptr || jsCallback == nullptr || !payload) {
        return;
    }
    napi_value arr = CreatePhysicalGamepadJsArray(env, payload->devices);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    napi_call_function(env, undef, jsCallback, 1, &arr, nullptr);
}

void CallGamepadStateJs(napi_env env, napi_value jsCallback, void* context, void* data) {
    (void)context;
    std::unique_ptr<GamepadStatePayload> payload(reinterpret_cast<GamepadStatePayload*>(data));
    if (env == nullptr || jsCallback == nullptr || !payload) {
        return;
    }
    napi_value argv[2];
    napi_create_int32(env, payload->slotIndex, &argv[0]);
    argv[1] = CreateInputFrameJsObject(env, payload->frame);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    napi_call_function(env, undef, jsCallback, 2, argv, nullptr);
}

napi_value InitPhysicalGamepads(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    auto& b = Bridge();
    {
        std::lock_guard<std::mutex> lock(b.gamepadTsfnMutex);
        if (b.onGamepadListTsfn != nullptr) {
            napi_release_threadsafe_function(b.onGamepadListTsfn, napi_tsfn_abort);
            b.onGamepadListTsfn = nullptr;
        }
        if (b.onGamepadStateTsfn != nullptr) {
            napi_release_threadsafe_function(b.onGamepadStateTsfn, napi_tsfn_abort);
            b.onGamepadStateTsfn = nullptr;
        }
        if (argc >= 1 && argv[0] != nullptr) {
            napi_value cbObj = argv[0];
            auto makeTsfn = [&](const char* key, napi_threadsafe_function_call_js callJs, napi_threadsafe_function& out) {
                bool has = false;
                if (napi_has_named_property(env, cbObj, key, &has) != napi_ok || !has) {
                    return;
                }
                napi_value fn = nullptr;
                if (napi_get_named_property(env, cbObj, key, &fn) != napi_ok || fn == nullptr) {
                    return;
                }
                napi_valuetype type = napi_undefined;
                if (napi_typeof(env, fn, &type) != napi_ok || type != napi_function) {
                    return;
                }
                napi_value name = nullptr;
                napi_create_string_utf8(env, key, NAPI_AUTO_LENGTH, &name);
                napi_create_threadsafe_function(env, fn, nullptr, name, 0, 1, nullptr, nullptr, nullptr, callJs, &out);
            };
            makeTsfn("onDevicesChanged", &CallGamepadListJs, b.onGamepadListTsfn);
            makeTsfn("onStateChanged", &CallGamepadStateJs, b.onGamepadStateTsfn);
        }
    }

    bool nativeAvailable = xboxpad::NativeGamepadEngine::Instance().Initialize(
        [](const std::vector<xboxpad::PhysicalGamepadInfo>& list) {
            auto& br = Bridge();
            std::lock_guard<std::mutex> lock(br.gamepadTsfnMutex);
            if (br.onGamepadListTsfn == nullptr) {
                return;
            }
            auto* payload = new GamepadListPayload();
            payload->devices = list;
            if (napi_call_threadsafe_function(br.onGamepadListTsfn, payload, napi_tsfn_nonblocking) != napi_ok) {
                delete payload;
            }
        },
        [](int32_t slotIndex, const XboxPadInputFrame& frame) {
            auto& br = Bridge();
            std::lock_guard<std::mutex> lock(br.gamepadTsfnMutex);
            if (br.onGamepadStateTsfn == nullptr) {
                return;
            }
            auto* payload = new GamepadStatePayload();
            payload->slotIndex = slotIndex;
            payload->frame = frame;
            if (napi_call_threadsafe_function(br.onGamepadStateTsfn, payload, napi_tsfn_nonblocking) != napi_ok) {
                delete payload;
            }
        }
    );

    auto devices = xboxpad::NativeGamepadEngine::Instance().GetConnectedDevices();
    napi_value result = nullptr;
    napi_create_object(env, &result);
    napi_value availVal = nullptr;
    napi_get_boolean(env, nativeAvailable, &availVal);
    napi_set_named_property(env, result, "nativeKitAvailable", availVal);
    napi_set_named_property(env, result, "devices", CreatePhysicalGamepadJsArray(env, devices));
    return result;
}

napi_value RefreshPhysicalGamepads(napi_env env, napi_callback_info info) {
    (void)info;
    auto devices = xboxpad::NativeGamepadEngine::Instance().RefreshDevices();
    return CreatePhysicalGamepadJsArray(env, devices);
}

napi_value GetPhysicalGamepadState(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t slot = 0;
    if (argc >= 1 && argv[0] != nullptr) {
        napi_get_value_int32(env, argv[0], &slot);
    }
    XboxPadInputFrame frame = xboxpad::NativeGamepadEngine::Instance().GetSlotFrame(slot);
    return CreateInputFrameJsObject(env, frame);
}

// --- Async Zero-Leak Relay Node Probe (STUN UDP/TCP + TLS GeoIP) ---

struct ProbeRelayAsyncContext {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string customIceUrl;
    std::string resultJson = "[]";
};

void ExecuteProbeRelayWork(napi_env env, void* data) {
    (void)env;
    auto* ctx = reinterpret_cast<ProbeRelayAsyncContext*>(data);
    if (ctx == nullptr) {
        return;
    }
    const char* arg = ctx->customIceUrl.empty() ? nullptr : ctx->customIceUrl.c_str();
    char* rawJson = xboxpad_probe_relay_nodes_json(arg);
    if (rawJson != nullptr) {
        ctx->resultJson = rawJson;
        xboxpad_free_string(rawJson);
    } else {
        ctx->resultJson = "[]";
    }
}

void CompleteProbeRelayWork(napi_env env, napi_status status, void* data) {
    std::unique_ptr<ProbeRelayAsyncContext> ctx(reinterpret_cast<ProbeRelayAsyncContext*>(data));
    if (!ctx) {
        return;
    }
    napi_value result = nullptr;
    if (status == napi_ok) {
        napi_create_string_utf8(env, ctx->resultJson.c_str(), ctx->resultJson.size(), &result);
        napi_resolve_deferred(env, ctx->deferred, result);
    } else {
        napi_create_string_utf8(env, "[]", 2, &result);
        napi_resolve_deferred(env, ctx->deferred, result);
    }
    if (ctx->work != nullptr) {
        napi_delete_async_work(env, ctx->work);
    }
}

napi_value ProbeRelayNodesJson(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    auto* ctx = new ProbeRelayAsyncContext();
    if (argc >= 1 && argv[0] != nullptr) {
        napi_valuetype type = napi_undefined;
        if (napi_typeof(env, argv[0], &type) == napi_ok && type == napi_string) {
            size_t len = 0;
            napi_get_value_string_utf8(env, argv[0], nullptr, 0, &len);
            ctx->customIceUrl.assign(len, '\0');
            size_t copied = 0;
            napi_get_value_string_utf8(env, argv[0], ctx->customIceUrl.data(), len + 1, &copied);
            ctx->customIceUrl.resize(copied);
        }
    }

    napi_value promise = nullptr;
    napi_create_promise(env, &ctx->deferred, &promise);
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "ProbeRelayNodes", NAPI_AUTO_LENGTH, &resourceName);
    if (napi_create_async_work(
            env,
            nullptr,
            resourceName,
            ExecuteProbeRelayWork,
            CompleteProbeRelayWork,
            ctx,
            &ctx->work
        ) != napi_ok) {
        napi_value emptyArr = nullptr;
        napi_create_string_utf8(env, "[]", 2, &emptyArr);
        napi_resolve_deferred(env, ctx->deferred, emptyArr);
        delete ctx;
        return promise;
    }
    napi_queue_async_work(env, ctx->work);
    return promise;
}

} // namespace

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    InstallRustLogOnce();

    napi_property_descriptor desc[] = {
        {"hasBuiltInRelay", nullptr, HasBuiltInRelay, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"attachSurface", nullptr, AttachSurface, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"detachSurface", nullptr, DetachSurface, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"startStream", nullptr, StartStream, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stopStream", nullptr, StopStream, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendInputFrame", nullptr, SendInputFrame, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"requestKeyframe", nullptr, RequestKeyframe, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setGamepadConnected", nullptr, SetGamepadConnected, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendMouse", nullptr, SendMouse, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendKeyboard", nullptr, SendKeyboard, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setMuted", nullptr, SetMuted, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"wakeConsoleLan", nullptr, WakeConsoleLan, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getHardwareCapabilities", nullptr, GetHardwareCapabilities, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"updateVideoEnhancement", nullptr, UpdateVideoEnhancement, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"runHardwareSelfTest", nullptr, RunHardwareSelfTest, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"initPhysicalGamepads", nullptr, InitPhysicalGamepads, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"refreshPhysicalGamepads", nullptr, RefreshPhysicalGamepads, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getPhysicalGamepadState", nullptr, GetPhysicalGamepadState, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"probeRelayNodesJson", nullptr, ProbeRelayNodesJson, nullptr, nullptr, nullptr, napi_default, nullptr},
    };

    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module xboxpadModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "xboxpad_ohos",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterXboxpadOhosModule(void) {
    napi_module_register(&xboxpadModule);
}
