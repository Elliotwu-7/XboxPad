#include <jni.h>
#include <pthread.h>

#include <atomic>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <sstream>
#include <string>

#include <android/log.h>
#include <android/native_window_jni.h>

#include "audio_engine.h"
#include "video_decoder.h"
#include "xboxpad_nano.h"

#define JNI_TAG "XboxPadJni"
#define JNI_LOGI(...) __android_log_print(ANDROID_LOG_INFO, JNI_TAG, __VA_ARGS__)
#define JNI_LOGW(...) __android_log_print(ANDROID_LOG_WARN, JNI_TAG, __VA_ARGS__)
#define JNI_LOGE(...) __android_log_print(ANDROID_LOG_ERROR, JNI_TAG, __VA_ARGS__)

namespace {

JavaVM* gVm = nullptr;
pthread_key_t gThreadDetachKey;
std::once_flag gDetachKeyOnce;

void DetachCurrentThreadDestructor(void* arg) {
    (void)arg;
    if (gVm != nullptr) {
        gVm->DetachCurrentThread();
    }
}

JNIEnv* GetOrAttachEnv() {
    if (gVm == nullptr) {
        return nullptr;
    }
    JNIEnv* env = nullptr;
    jint status = gVm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6);
    if (status == JNI_OK) {
        return env;
    }
    if (status == JNI_EDETACHED) {
        if (gVm->AttachCurrentThread(&env, nullptr) == JNI_OK) {
            std::call_once(gDetachKeyOnce, []() {
                pthread_key_create(&gThreadDetachKey, &DetachCurrentThreadDestructor);
            });
            pthread_setspecific(gThreadDetachKey, reinterpret_cast<void*>(1));
            return env;
        }
    }
    return nullptr;
}

struct NativeBridge {
    std::mutex handleMutex;
    XboxPadHandle* handle = nullptr;
    xboxpad::VideoDecoder videoDecoder;
    xboxpad::AudioEngine audioEngine;

    std::mutex callbackMutex;
    jobject callbackGlobalRef = nullptr;
    jmethodID onStatusMethod = nullptr;
    jmethodID onStatsMethod = nullptr;
    jmethodID onRumbleMethod = nullptr;
    jmethodID onFirstFrameMethod = nullptr;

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
    int prio = ANDROID_LOG_INFO;
    if (level >= 2) {
        prio = ANDROID_LOG_ERROR;
    } else if (level == 1) {
        prio = ANDROID_LOG_WARN;
    }
    __android_log_print(prio, "XboxPadRust", "%s", message);
}

std::string JStringToStd(JNIEnv* env, jstring jstr) {
    if (jstr == nullptr) {
        return "";
    }
    const char* chars = env->GetStringUTFChars(jstr, nullptr);
    if (chars == nullptr) {
        return "";
    }
    std::string out(chars);
    env->ReleaseStringUTFChars(jstr, chars);
    return out;
}

std::string EscapeJsonString(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (char c : s) {
        switch (c) {
            case '\"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default: out += c; break;
        }
    }
    return out;
}

void ClearCallbackLocked(JNIEnv* env) {
    auto& b = Bridge();
    if (b.callbackGlobalRef != nullptr && env != nullptr) {
        env->DeleteGlobalRef(b.callbackGlobalRef);
    }
    b.callbackGlobalRef = nullptr;
    b.onStatusMethod = nullptr;
    b.onStatsMethod = nullptr;
    b.onRumbleMethod = nullptr;
    b.onFirstFrameMethod = nullptr;
}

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
    JNIEnv* env = GetOrAttachEnv();
    if (env == nullptr) {
        return;
    }

    jobject cbRef = nullptr;
    jmethodID mid = nullptr;
    {
        std::lock_guard<std::mutex> lock(b.callbackMutex);
        if (b.callbackGlobalRef != nullptr && b.onStatusMethod != nullptr) {
            cbRef = env->NewLocalRef(b.callbackGlobalRef);
            mid = b.onStatusMethod;
        }
    }
    if (cbRef == nullptr || mid == nullptr) {
        return;
    }

    jstring jStage = env->NewStringUTF(stage != nullptr ? stage : "");
    jstring jMessage = env->NewStringUTF(message != nullptr ? message : "");
    env->CallVoidMethod(cbRef, mid, jStage, jMessage, terminal ? JNI_TRUE : JNI_FALSE);
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
    }
    env->DeleteLocalRef(jStage);
    env->DeleteLocalRef(jMessage);
    env->DeleteLocalRef(cbRef);
}

void OnRustStats(void* userData, const XboxPadStats* stats) {
    (void)userData;
    if (stats == nullptr) {
        return;
    }
    auto& b = Bridge();
    JNIEnv* env = GetOrAttachEnv();
    if (env == nullptr) {
        return;
    }

    jobject cbRef = nullptr;
    jmethodID mid = nullptr;
    {
        std::lock_guard<std::mutex> lock(b.callbackMutex);
        if (b.callbackGlobalRef != nullptr && b.onStatsMethod != nullptr) {
            cbRef = env->NewLocalRef(b.callbackGlobalRef);
            mid = b.onStatsMethod;
        }
    }
    if (cbRef == nullptr || mid == nullptr) {
        return;
    }

    double decodeMs = b.videoDecoder.GetLatestDecodeMs();
    double audioBufMs = b.audioEngine.GetBufferedMs();
    jlong renderedFrames = static_cast<jlong>(b.videoDecoder.GetRenderedFrames());
    jboolean hwActive = b.videoDecoder.IsHardwareDecoderActive() ? JNI_TRUE : JNI_FALSE;
    std::string decName = b.videoDecoder.GetActiveDecoderName();
    jstring jDecName = env->NewStringUTF(decName.c_str());

    env->CallVoidMethod(
        cbRef,
        mid,
        stats->rtt_ms,
        stats->jitter_ms,
        stats->fps,
        stats->bitrate_mbps,
        stats->packet_loss_pct,
        static_cast<jlong>(stats->frames_dropped),
        static_cast<jlong>(stats->frames_received),
        decodeMs,
        audioBufMs,
        static_cast<jint>(stats->route_kind),
        renderedFrames,
        hwActive,
        jDecName
    );
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
    }
    env->DeleteLocalRef(jDecName);
    env->DeleteLocalRef(cbRef);
}

void OnRustRumble(void* userData, const XboxPadRumble* rumble) {
    (void)userData;
    if (rumble == nullptr) {
        return;
    }
    auto& b = Bridge();
    JNIEnv* env = GetOrAttachEnv();
    if (env == nullptr) {
        return;
    }

    jobject cbRef = nullptr;
    jmethodID mid = nullptr;
    {
        std::lock_guard<std::mutex> lock(b.callbackMutex);
        if (b.callbackGlobalRef != nullptr && b.onRumbleMethod != nullptr) {
            cbRef = env->NewLocalRef(b.callbackGlobalRef);
            mid = b.onRumbleMethod;
        }
    }
    if (cbRef == nullptr || mid == nullptr) {
        return;
    }

    env->CallVoidMethod(
        cbRef,
        mid,
        static_cast<jint>(rumble->gamepad_index),
        static_cast<jint>(rumble->duration_ms),
        rumble->strong_magnitude,
        rumble->weak_magnitude,
        rumble->left_trigger,
        rumble->right_trigger
    );
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
    }
    env->DeleteLocalRef(cbRef);
}

void NotifyFirstFrame() {
    auto& b = Bridge();
    JNIEnv* env = GetOrAttachEnv();
    if (env == nullptr) {
        return;
    }
    jobject cbRef = nullptr;
    jmethodID mid = nullptr;
    {
        std::lock_guard<std::mutex> lock(b.callbackMutex);
        if (b.callbackGlobalRef != nullptr && b.onFirstFrameMethod != nullptr) {
            cbRef = env->NewLocalRef(b.callbackGlobalRef);
            mid = b.onFirstFrameMethod;
        }
    }
    if (cbRef == nullptr || mid == nullptr) {
        return;
    }
    env->CallVoidMethod(cbRef, mid);
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
    }
    env->DeleteLocalRef(cbRef);
}

void StopActiveSessionInternal(JNIEnv* env, bool releaseCallback) {
    auto& b = Bridge();
    b.active.store(false, std::memory_order_seq_cst);

    XboxPadHandle* oldHandle = nullptr;
    {
        std::lock_guard<std::mutex> lock(b.handleMutex);
        oldHandle = b.handle;
        b.handle = nullptr;
    }
    if (oldHandle != nullptr) {
        xboxpad_destroy(oldHandle);
    }

    b.videoDecoder.Stop(false);
    b.audioEngine.Stop();

    if (releaseCallback) {
        std::lock_guard<std::mutex> lock(b.callbackMutex);
        ClearCallbackLocked(env);
    }
}

} // namespace

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void* reserved) {
    (void)reserved;
    gVm = vm;
    xboxpad_set_log_callback(&RustLogCallback);
    JNI_LOGI("libxboxpad_android.so loaded (builtinIce=%d)", xboxpad_has_builtin_ice() ? 1 : 0);
    return JNI_VERSION_1_6;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeHasBuiltinIce(
    JNIEnv* env,
    jobject thiz
) {
    (void)env;
    (void)thiz;
    return xboxpad_has_builtin_ice() ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jstring JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeProbeRelayNodesJson(
    JNIEnv* env,
    jobject thiz,
    jstring customIceUrl
) {
    (void)thiz;
    std::string custom = JStringToStd(env, customIceUrl);
    const char* arg = custom.empty() ? nullptr : custom.c_str();
    char* rawJson = xboxpad_probe_relay_nodes_json(arg);
    std::string result = "[]";
    if (rawJson != nullptr) {
        result = rawJson;
        xboxpad_free_string(rawJson);
    }
    return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jint JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeWakeConsoleLan(
    JNIEnv* env,
    jobject thiz,
    jstring liveId
) {
    (void)thiz;
    std::string id = JStringToStd(env, liveId);
    return xboxpad_wake_console_lan(id.c_str());
}

extern "C" JNIEXPORT jint JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeAttachSurface(
    JNIEnv* env,
    jobject thiz,
    jobject surface,
    jint width,
    jint height
) {
    (void)thiz;
    auto& b = Bridge();
    if (surface == nullptr) {
        b.videoDecoder.DetachWindow();
        return 0;
    }
    ANativeWindow* window = ANativeWindow_fromSurface(env, surface);
    if (window == nullptr) {
        JNI_LOGE("ANativeWindow_fromSurface returned null");
        return -1;
    }
    b.videoDecoder.SetCallbacks(
        []() {
            auto& br = Bridge();
            std::lock_guard<std::mutex> lock(br.handleMutex);
            if (br.handle != nullptr) {
                xboxpad_request_keyframe(br.handle);
            }
        },
        []() {
            NotifyFirstFrame();
        }
    );
    int32_t rc = b.videoDecoder.AttachWindow(window, width, height);
    ANativeWindow_release(window);
    return rc;
}

extern "C" JNIEXPORT void JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeDetachSurface(
    JNIEnv* env,
    jobject thiz
) {
    (void)env;
    (void)thiz;
    Bridge().videoDecoder.DetachWindow();
}

extern "C" JNIEXPORT jint JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeStartStream(
    JNIEnv* env,
    jobject thiz,
    jstring jSessionId,
    jstring jStreamType,
    jstring jBaseUri,
    jstring jGsToken,
    jstring jConnectUserToken,
    jint resolution,
    jstring jPreferredLanguage,
    jstring jIceServerUrl,
    jstring jIceServerUsername,
    jstring jIceServerCredential,
    jboolean stereoAudioEnabled,
    jboolean coop,
    jint networkMode,
    jint maxVideoDelayMs,
    jstring jForceRegionIp,
    jint maxVideoBitrateKbps,
    jobject callbackObj
) {
    (void)thiz;
    StopActiveSessionInternal(env, true);

    auto& b = Bridge();
    if (callbackObj != nullptr) {
        jclass cls = env->GetObjectClass(callbackObj);
        std::lock_guard<std::mutex> lock(b.callbackMutex);
        b.callbackGlobalRef = env->NewGlobalRef(callbackObj);
        b.onStatusMethod = env->GetMethodID(cls, "onStatus", "(Ljava/lang/String;Ljava/lang/String;Z)V");
        b.onStatsMethod = env->GetMethodID(cls, "onStats", "(DDDDDJJDDIJZLjava/lang/String;)V");
        b.onRumbleMethod = env->GetMethodID(cls, "onRumble", "(IIFFFF)V");
        b.onFirstFrameMethod = env->GetMethodID(cls, "onFirstFrame", "()V");
        env->DeleteLocalRef(cls);
        if (env->ExceptionCheck()) {
            JNI_LOGE("Failed to resolve NativeStreamCallback method IDs");
            env->ExceptionClear();
            ClearCallbackLocked(env);
            return -11;
        }
    }

    const std::string sessionId = JStringToStd(env, jSessionId);
    const std::string streamType = JStringToStd(env, jStreamType);
    const std::string baseUri = JStringToStd(env, jBaseUri);
    const std::string gsToken = JStringToStd(env, jGsToken);
    const std::string connectUserToken = JStringToStd(env, jConnectUserToken);
    const std::string preferredLanguage = JStringToStd(env, jPreferredLanguage);
    const std::string iceServerUrl = JStringToStd(env, jIceServerUrl);
    const std::string iceServerUsername = JStringToStd(env, jIceServerUsername);
    const std::string iceServerCredential = JStringToStd(env, jIceServerCredential);
    const std::string forceRegionIp = JStringToStd(env, jForceRegionIp);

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
    b.audioEngine.Start(48000, stereoAudioEnabled == JNI_TRUE ? 2 : 1);

    XboxPadCallbacks callbacks{};
    callbacks.user_data = nullptr;
    callbacks.on_video_frame = &OnRustVideoFrame;
    callbacks.on_audio_frame = &OnRustAudioFrame;
    callbacks.on_status = &OnRustStatus;
    callbacks.on_stats = &OnRustStats;
    callbacks.on_rumble = &OnRustRumble;

    XboxPadHandle* handle = xboxpad_create(callbacks);
    if (handle == nullptr) {
        JNI_LOGE("xboxpad_create returned null");
        return -10;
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
    cfg.stereo_audio_enabled = (stereoAudioEnabled == JNI_TRUE);
    cfg.coop = (coop == JNI_TRUE);
    cfg.network_mode = static_cast<uint8_t>(networkMode);
    cfg.max_video_delay_ms = static_cast<uint32_t>(maxVideoDelayMs > 0 ? maxVideoDelayMs : 140);
    cfg.force_region_ip = forceRegionIp.c_str();
    cfg.max_video_bitrate_kbps = static_cast<uint32_t>(maxVideoBitrateKbps > 0 ? maxVideoBitrateKbps : 0);

    int32_t rc = xboxpad_start(handle, &cfg);
    if (rc != 0) {
        JNI_LOGE("xboxpad_start failed rc=%d", rc);
        StopActiveSessionInternal(env, true);
    }
    return rc;
}

extern "C" JNIEXPORT void JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeStopStream(
    JNIEnv* env,
    jobject thiz
) {
    (void)thiz;
    StopActiveSessionInternal(env, true);
}

extern "C" JNIEXPORT jint JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeSendInput(
    JNIEnv* env,
    jobject thiz,
    jint gamepadIndex,
    jint nexus,
    jint menu,
    jint view,
    jint a,
    jint b,
    jint x,
    jint y,
    jint dpadUp,
    jint dpadDown,
    jint dpadLeft,
    jint dpadRight,
    jint leftShoulder,
    jint rightShoulder,
    jint leftThumb,
    jint rightThumb,
    jfloat leftThumbX,
    jfloat leftThumbY,
    jfloat rightThumbX,
    jfloat rightThumbY,
    jfloat leftTrigger,
    jfloat rightTrigger
) {
    (void)env;
    (void)thiz;
    XboxPadInputFrame frame{};
    frame.gamepad_index = static_cast<uint8_t>(gamepadIndex);
    frame.nexus = static_cast<uint8_t>(nexus);
    frame.menu = static_cast<uint8_t>(menu);
    frame.view = static_cast<uint8_t>(view);
    frame.a = static_cast<uint8_t>(a);
    frame.b = static_cast<uint8_t>(b);
    frame.x = static_cast<uint8_t>(x);
    frame.y = static_cast<uint8_t>(y);
    frame.dpad_up = static_cast<uint8_t>(dpadUp);
    frame.dpad_down = static_cast<uint8_t>(dpadDown);
    frame.dpad_left = static_cast<uint8_t>(dpadLeft);
    frame.dpad_right = static_cast<uint8_t>(dpadRight);
    frame.left_shoulder = static_cast<uint8_t>(leftShoulder);
    frame.right_shoulder = static_cast<uint8_t>(rightShoulder);
    frame.left_thumb = static_cast<uint8_t>(leftThumb);
    frame.right_thumb = static_cast<uint8_t>(rightThumb);
    frame.left_thumb_x = leftThumbX;
    frame.left_thumb_y = leftThumbY;
    frame.right_thumb_x = rightThumbX;
    frame.right_thumb_y = rightThumbY;
    frame.left_trigger = leftTrigger;
    frame.right_trigger = rightTrigger;

    auto& br = Bridge();
    std::lock_guard<std::mutex> lock(br.handleMutex);
    if (br.handle == nullptr) {
        return -4;
    }
    return xboxpad_send_input(br.handle, &frame);
}

extern "C" JNIEXPORT jint JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeRequestKeyframe(
    JNIEnv* env,
    jobject thiz
) {
    (void)env;
    (void)thiz;
    auto& br = Bridge();
    std::lock_guard<std::mutex> lock(br.handleMutex);
    if (br.handle == nullptr) {
        return -4;
    }
    return xboxpad_request_keyframe(br.handle);
}

extern "C" JNIEXPORT jint JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeSetLiveBitrateKbps(
    JNIEnv* env,
    jobject thiz,
    jint kbps
) {
    (void)env;
    (void)thiz;
    auto& br = Bridge();
    std::lock_guard<std::mutex> lock(br.handleMutex);
    if (br.handle == nullptr) {
        return -4;
    }
    return xboxpad_nano_set_live_bitrate_kbps(
        br.handle,
        static_cast<uint32_t>(kbps > 0 ? kbps : 0)
    );
}

extern "C" JNIEXPORT jint JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeSetLiveVideoDelayMs(
    JNIEnv* env,
    jobject thiz,
    jint delayMs
) {
    (void)env;
    (void)thiz;
    auto& br = Bridge();
    std::lock_guard<std::mutex> lock(br.handleMutex);
    if (br.handle == nullptr) {
        return -4;
    }
    return xboxpad_nano_set_live_video_delay_ms(
        br.handle,
        static_cast<uint32_t>(delayMs > 0 ? delayMs : 0)
    );
}

extern "C" JNIEXPORT jint JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeSetGamepadConnected(
    JNIEnv* env,
    jobject thiz,
    jint gamepadIndex,
    jboolean connected
) {
    (void)env;
    (void)thiz;
    auto& br = Bridge();
    std::lock_guard<std::mutex> lock(br.handleMutex);
    if (br.handle == nullptr) {
        return -4;
    }
    return xboxpad_set_gamepad_connected(
        br.handle,
        static_cast<uint8_t>(gamepadIndex),
        connected == JNI_TRUE
    );
}

extern "C" JNIEXPORT jint JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeSendMouse(
    JNIEnv* env,
    jobject thiz,
    jint x,
    jint y,
    jint wheelX,
    jint wheelY,
    jint buttons,
    jint relative
) {
    (void)env;
    (void)thiz;
    auto& br = Bridge();
    std::lock_guard<std::mutex> lock(br.handleMutex);
    if (br.handle == nullptr) {
        return -4;
    }
    return xboxpad_send_mouse(
        br.handle,
        x,
        y,
        wheelX,
        wheelY,
        static_cast<uint8_t>(buttons),
        static_cast<uint8_t>(relative)
    );
}

extern "C" JNIEXPORT jint JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeSendKeyboard(
    JNIEnv* env,
    jobject thiz,
    jint keyCode,
    jboolean pressed
) {
    (void)env;
    (void)thiz;
    auto& br = Bridge();
    std::lock_guard<std::mutex> lock(br.handleMutex);
    if (br.handle == nullptr) {
        return -4;
    }
    return xboxpad_send_keyboard(
        br.handle,
        static_cast<uint8_t>(keyCode),
        pressed == JNI_TRUE
    );
}

extern "C" JNIEXPORT void JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeSetUserMuted(
    JNIEnv* env,
    jobject thiz,
    jboolean muted
) {
    (void)env;
    (void)thiz;
    Bridge().audioEngine.SetUserMuted(muted == JNI_TRUE);
}

extern "C" JNIEXPORT void JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeSetGuardMuted(
    JNIEnv* env,
    jobject thiz,
    jboolean muted
) {
    (void)env;
    (void)thiz;
    Bridge().audioEngine.SetGuardMuted(muted == JNI_TRUE);
}

extern "C" JNIEXPORT jstring JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeGetDecoderInfo(
    JNIEnv* env,
    jobject thiz
) {
    (void)thiz;
    auto& b = Bridge();
    std::ostringstream oss;
    oss << "{\"name\":\"" << EscapeJsonString(b.videoDecoder.GetActiveDecoderName())
        << "\",\"hardware\":" << (b.videoDecoder.IsHardwareDecoderActive() ? "true" : "false")
        << ",\"renderedFrames\":" << b.videoDecoder.GetRenderedFrames()
        << ",\"decodeMs\":" << b.videoDecoder.GetLatestDecodeMs()
        << "}";
    return env->NewStringUTF(oss.str().c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_site_lynkco_xboxpad_z10_nativebridge_XboxPadNative_nativeRunH264SelfTest(
    JNIEnv* env,
    jobject thiz,
    jobject surface,
    jint durationMs
) {
    (void)thiz;
    if (surface == nullptr) {
        return env->NewStringUTF("{\"passed\":false,\"detail\":\"Surface is null\"}");
    }
    ANativeWindow* window = ANativeWindow_fromSurface(env, surface);
    if (window == nullptr) {
        return env->NewStringUTF("{\"passed\":false,\"detail\":\"ANativeWindow_fromSurface failed\"}");
    }

    xboxpad::VideoSelfTestReport r = xboxpad::VideoDecoder::RunH264SelfTest(window, durationMs);
    ANativeWindow_release(window);

    // Also verify AudioEngine (AMediaCodec Opus + AAudio) lifecycle safely
    bool audioOk = false;
    {
        xboxpad::AudioEngine testAudio;
        if (testAudio.Start(48000, 2)) {
            const uint8_t opusSilence[3] = {0xF8, 0xFF, 0xFE};
            testAudio.EnqueueOpusFrame(opusSilence, sizeof(opusSilence), 0, 48000, 2);
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
            audioOk = true;
            testAudio.Stop();
        }
    }

    std::ostringstream oss;
    oss << "{"
        << "\"passed\":" << (r.passed ? "true" : "false") << ","
        << "\"hwDecoderActive\":" << (r.hwDecoderActive ? "true" : "false") << ","
        << "\"decoderName\":\"" << EscapeJsonString(r.decoderName) << "\","
        << "\"decodedFrames\":" << r.decodedFrames << ","
        << "\"avgDecodeMs\":" << r.avgDecodeMs << ","
        << "\"width\":" << r.width << ","
        << "\"height\":" << r.height << ","
        << "\"audioEngineOk\":" << (audioOk ? "true" : "false") << ","
        << "\"detail\":\"" << EscapeJsonString(r.detail) << "\""
        << "}";
    return env->NewStringUTF(oss.str().c_str());
}
