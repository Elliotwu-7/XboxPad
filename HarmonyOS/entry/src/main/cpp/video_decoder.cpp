#include "video_decoder.h"

#include <algorithm>
#include <chrono>
#include <cstring>

#include <hilog/log.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avformat.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3210
#define LOG_TAG "XboxPadVDec"

namespace xboxpad {

namespace {

int64_t NowMonotonicNs() {
    auto now = std::chrono::steady_clock::now().time_since_epoch();
    return std::chrono::duration_cast<std::chrono::nanoseconds>(now).count();
}

constexpr size_t kMaxPendingVideoFrames = 3;
constexpr int64_t kKeyframeThrottleNs = 400LL * 1000LL * 1000LL; // 400 ms

} // namespace

VideoDecoder::VideoDecoder() = default;

VideoDecoder::~VideoDecoder() {
    Stop(true);
}

void VideoDecoder::SetCallbacks(KeyframeRequestCallback onNeedKeyframe, FirstFrameCallback onFirstFrame) {
    std::lock_guard<std::mutex> lock(mutex_);
    onNeedKeyframe_ = std::move(onNeedKeyframe);
    onFirstFrame_ = std::move(onFirstFrame);
}

void VideoDecoder::UpdateEnhancementConfig(const VideoEnhancementConfig& config) {
    bool hwPrefChanged = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        hwPrefChanged = (enhancementConfig_.hardwareDecodePreferred != config.hardwareDecodePreferred);
        enhancementConfig_ = config;
        if (hwPrefChanged && decoderRunning_) {
            codecNeedsReset_ = true;
        }
    }
    gpuRenderer_.UpdateEnhancementConfig(config);
}

int32_t VideoDecoder::AttachSurface(uint64_t surfaceId, int32_t width, int32_t height) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (surfaceId == 0) {
        return -1;
    }

    if (width > 0) {
        width_ = width;
    }
    if (height > 0) {
        height_ = height;
    }

    if (surfaceId_ == surfaceId && displayWindow_ != nullptr) {
        gpuRenderer_.UpdateVideoSize(width_, height_);
        return 0;
    }

    // Always destroy OH_VideoDecoder BEFORE tearing down GpuVideoRenderer / OHNativeWindow.
    DestroyDecoderLocked();
    if (gpuPipelineAttached_) {
        gpuRenderer_.DetachDisplayWindow();
        gpuPipelineAttached_ = false;
    }
    if (displayWindow_ != nullptr) {
        OH_NativeWindow_DestroyNativeWindow(displayWindow_);
        displayWindow_ = nullptr;
    }

    OHNativeWindow* window = nullptr;
    int32_t ret = OH_NativeWindow_CreateNativeWindowFromSurfaceId(surfaceId, &window);
    if (ret != 0 || window == nullptr) {
        OH_LOG_ERROR(LOG_APP, "CreateNativeWindowFromSurfaceId failed: %{public}d", ret);
        return ret != 0 ? ret : -2;
    }

    displayWindow_ = window;
    surfaceId_ = surfaceId;
    awaitingKeyframe_ = true;
    firstFrameNotified_ = false;
    spsPpsInjected_ = false;
    codecNeedsReset_ = false;

    // Attach zero-copy EGL/GLES3 GPU pipeline (optical-flow interpolation + CAS + HDR + XEngine).
    // Automatically falls back to direct Surface Mode if GPU init is unavailable.
    gpuRenderer_.UpdateEnhancementConfig(enhancementConfig_);
    gpuPipelineAttached_ = gpuRenderer_.AttachDisplayWindow(displayWindow_, width_, height_);

    OH_LOG_INFO(
        LOG_APP,
        "Surface attached id=%{public}llu hint=%{public}dx%{public}d gpuPipeline=%{public}d",
        static_cast<unsigned long long>(surfaceId_),
        width_,
        height_,
        gpuPipelineAttached_ ? 1 : 0
    );

    if (!cachedSpsPps_.empty() || !pendingFrames_.empty()) {
        EnsureDecoderStartedLocked();
        DrainInputLocked();
    }
    return 0;
}

void VideoDecoder::UpdateHintSize(int32_t width, int32_t height) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (width > 0) {
        width_ = width;
    }
    if (height > 0) {
        height_ = height;
    }
    if (gpuPipelineAttached_) {
        gpuRenderer_.UpdateVideoSize(width_, height_);
    }
}

void VideoDecoder::DetachSurface() {
    Stop(true);
}

void VideoDecoder::ResetForStream(int32_t width, int32_t height) {
    std::lock_guard<std::mutex> lock(mutex_);
    DestroyDecoderLocked();
    if (width > 0) {
        width_ = width;
    }
    if (height > 0) {
        height_ = height;
    }
    cachedSpsPps_.clear();
    pendingFrames_.clear();
    availableInputs_.clear();
    ptsEnqueueNs_.clear();
    awaitingKeyframe_ = true;
    firstFrameNotified_ = false;
    spsPpsInjected_ = false;
    codecNeedsReset_ = false;
    smoothedDecodeMs_.store(-1.0, std::memory_order_relaxed);
    renderedFrames_.store(0, std::memory_order_relaxed);
    if (gpuPipelineAttached_) {
        gpuRenderer_.UpdateVideoSize(width_, height_);
        gpuRenderer_.ResetStreamState();
    }
}

void VideoDecoder::Stop(bool releaseSurface) {
    std::lock_guard<std::mutex> lock(mutex_);
    DestroyDecoderLocked();
    pendingFrames_.clear();
    availableInputs_.clear();
    ptsEnqueueNs_.clear();
    awaitingKeyframe_ = true;
    firstFrameNotified_ = false;
    spsPpsInjected_ = false;
    codecNeedsReset_ = false;

    if (gpuPipelineAttached_) {
        if (releaseSurface) {
            gpuRenderer_.DetachDisplayWindow();
            gpuPipelineAttached_ = false;
        } else {
            gpuRenderer_.ResetStreamState();
        }
    }

    if (releaseSurface && displayWindow_ != nullptr) {
        OH_NativeWindow_DestroyNativeWindow(displayWindow_);
        displayWindow_ = nullptr;
        surfaceId_ = 0;
        OH_LOG_INFO(LOG_APP, "Surface detached and OHNativeWindow released");
    }
}

double VideoDecoder::GetLatestDecodeMs() const {
    return smoothedDecodeMs_.load(std::memory_order_relaxed);
}

uint64_t VideoDecoder::GetRenderedFrames() const {
    return renderedFrames_.load(std::memory_order_relaxed);
}

bool VideoDecoder::IsHardwareDecoderActive() const {
    return activeIsHardware_.load(std::memory_order_relaxed);
}

std::string VideoDecoder::GetActiveDecoderName() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return activeDecoderName_;
}

GpuRenderTelemetry VideoDecoder::GetGpuTelemetry() const {
    if (gpuRenderer_.IsRunning()) {
        return gpuRenderer_.GetTelemetry();
    }
    GpuRenderTelemetry fallback{};
    fallback.accelBackend = "Direct Surface";
    return fallback;
}

void VideoDecoder::ExtractSpsPpsAndFlags(
    const uint8_t* data,
    size_t len,
    bool& hasSpsOrPps,
    bool& hasIdr,
    bool& hasVclSlice,
    std::vector<uint8_t>& outSpsPps
) {
    hasSpsOrPps = false;
    hasIdr = false;
    hasVclSlice = false;
    outSpsPps.clear();

    if (data == nullptr || len < 4) {
        return;
    }

    auto findStartCode = [&](size_t from, size_t& scLen) -> size_t {
        for (size_t i = from; i + 3 < len; ++i) {
            if (data[i] == 0x00 && data[i + 1] == 0x00) {
                if (data[i + 2] == 0x01) {
                    scLen = 3;
                    return i;
                }
                if (i + 3 < len && data[i + 2] == 0x00 && data[i + 3] == 0x01) {
                    scLen = 4;
                    return i;
                }
            }
        }
        scLen = 0;
        return len;
    };

    size_t scLen = 0;
    size_t pos = findStartCode(0, scLen);
    while (pos < len) {
        size_t nalStart = pos + scLen;
        size_t nextScLen = 0;
        size_t nextPos = findStartCode(nalStart, nextScLen);
        if (nalStart < nextPos) {
            uint8_t nalType = data[nalStart] & 0x1F;
            if (nalType == 7 || nalType == 8) {
                hasSpsOrPps = true;
                outSpsPps.insert(outSpsPps.end(), data + pos, data + nextPos);
            } else if (nalType == 5) {
                hasIdr = true;
                hasVclSlice = true;
            } else if (nalType >= 1 && nalType <= 4) {
                hasVclSlice = true;
            }
        }
        pos = nextPos;
        scLen = nextScLen;
    }
}

void VideoDecoder::EnqueueAccessUnit(const uint8_t* data, size_t len, int64_t ptsUs, bool keyframe) {
    if (data == nullptr || len == 0) {
        return;
    }

    bool hasSpsOrPps = false;
    bool hasIdr = false;
    bool hasVclSlice = false;
    std::vector<uint8_t> spsPpsChunk;
    ExtractSpsPpsAndFlags(data, len, hasSpsOrPps, hasIdr, hasVclSlice, spsPpsChunk);

    const bool effectiveKeyframe = keyframe || hasIdr;
    const bool pureCodecConfig = hasSpsOrPps && !hasVclSlice;

    std::lock_guard<std::mutex> lock(mutex_);

    if (hasSpsOrPps && !spsPpsChunk.empty()) {
        cachedSpsPps_ = std::move(spsPpsChunk);
    }

    if (displayWindow_ == nullptr) {
        return;
    }

    if (codecNeedsReset_) {
        DestroyDecoderLocked();
        codecNeedsReset_ = false;
        awaitingKeyframe_ = true;
        spsPpsInjected_ = false;
    }

    if (!decoderRunning_) {
        if (!EnsureDecoderStartedLocked()) {
            return;
        }
    }

    if (pureCodecConfig) {
        PendingFrame cfg;
        cfg.data.assign(data, data + len);
        cfg.ptsUs = ptsUs;
        cfg.flags = AVCODEC_BUFFER_FLAGS_CODEC_DATA;
        cfg.isKeyframe = false;
        pendingFrames_.push_back(std::move(cfg));
        spsPpsInjected_ = true;
        DrainInputLocked();
        return;
    }

    if (awaitingKeyframe_) {
        if (!effectiveKeyframe) {
            RequestKeyframeThrottledLocked();
            return;
        }
        awaitingKeyframe_ = false;
    }

    PendingFrame frame;
    if (effectiveKeyframe && !hasSpsOrPps && !cachedSpsPps_.empty()) {
        frame.data.reserve(cachedSpsPps_.size() + len);
        frame.data.insert(frame.data.end(), cachedSpsPps_.begin(), cachedSpsPps_.end());
        frame.data.insert(frame.data.end(), data, data + len);
        spsPpsInjected_ = true;
    } else {
        if (hasSpsOrPps) {
            spsPpsInjected_ = true;
        }
        frame.data.assign(data, data + len);
    }

    frame.ptsUs = ptsUs;
    frame.flags = effectiveKeyframe ? AVCODEC_BUFFER_FLAGS_SYNC_FRAME : AVCODEC_BUFFER_FLAGS_NONE;
    frame.isKeyframe = effectiveKeyframe;

    if (pendingFrames_.size() >= kMaxPendingVideoFrames) {
        if (effectiveKeyframe) {
            pendingFrames_.clear();
        } else {
            pendingFrames_.clear();
            awaitingKeyframe_ = true;
            RequestKeyframeThrottledLocked();
            return;
        }
    }

    pendingFrames_.push_back(std::move(frame));
    DrainInputLocked();
}

bool VideoDecoder::EnsureDecoderStartedLocked() {
    if (decoderRunning_ && decoder_ != nullptr) {
        return true;
    }
    if (displayWindow_ == nullptr) {
        return false;
    }

    DestroyDecoderLocked();

    // Target surface: OH_NativeImage zero-copy GPU window when GPU pipeline is active, else direct XComponent surface.
    OHNativeWindow* targetWindow = displayWindow_;
    if (gpuPipelineAttached_) {
        OHNativeWindow* gpuWin = gpuRenderer_.GetDecoderInputWindow();
        if (gpuWin != nullptr) {
            targetWindow = gpuWin;
        }
    }

    // Explicitly prefer Hardware H.264 decoder when enabled, with automatic low-latency capability detection.
    OH_AVCodec* dec = nullptr;
    bool chosenHw = false;
    bool lowLatencySupported = false;
    std::string chosenName;

    OH_AVCodecCategory preferredCat = enhancementConfig_.hardwareDecodePreferred ? HARDWARE : SOFTWARE;
    OH_AVCapability* cap = OH_AVCodec_GetCapabilityByCategory(
        OH_AVCODEC_MIMETYPE_VIDEO_AVC, false, preferredCat
    );
    if (cap != nullptr) {
        const char* name = OH_AVCapability_GetName(cap);
        if (name != nullptr && name[0] != '\0') {
            dec = OH_VideoDecoder_CreateByName(name);
            if (dec != nullptr) {
                chosenName = name;
                chosenHw = OH_AVCapability_IsHardware(cap);
                lowLatencySupported = OH_AVCapability_IsFeatureSupported(cap, VIDEO_LOW_LATENCY);
            }
        }
    }

    if (dec == nullptr) {
        OH_AVCapability* fallbackCap = OH_AVCodec_GetCapability(OH_AVCODEC_MIMETYPE_VIDEO_AVC, false);
        if (fallbackCap != nullptr) {
            const char* name = OH_AVCapability_GetName(fallbackCap);
            if (name != nullptr) chosenName = name;
            chosenHw = OH_AVCapability_IsHardware(fallbackCap);
            lowLatencySupported = OH_AVCapability_IsFeatureSupported(fallbackCap, VIDEO_LOW_LATENCY);
        }
        dec = OH_VideoDecoder_CreateByMime(OH_AVCODEC_MIMETYPE_VIDEO_AVC);
    }

    if (dec == nullptr) {
        OH_LOG_ERROR(LOG_APP, "Failed to create H.264 OH_VideoDecoder");
        return false;
    }

    OH_AVCodecCallback cb{};
    cb.onError = &VideoDecoder::OnCodecError;
    cb.onStreamChanged = &VideoDecoder::OnCodecStreamChanged;
    cb.onNeedInputBuffer = &VideoDecoder::OnCodecNeedInputBuffer;
    cb.onNewOutputBuffer = &VideoDecoder::OnCodecNewOutputBuffer;

    int32_t ret = OH_VideoDecoder_RegisterCallback(dec, cb, this);
    if (ret != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder_RegisterCallback failed: %{public}d", ret);
        OH_VideoDecoder_Destroy(dec);
        return false;
    }

    OH_AVFormat* format = OH_AVFormat_Create();
    if (format == nullptr) {
        OH_VideoDecoder_Destroy(dec);
        return false;
    }

    OH_AVFormat_SetIntValue(format, OH_MD_KEY_WIDTH, width_);
    OH_AVFormat_SetIntValue(format, OH_MD_KEY_HEIGHT, height_);
    OH_AVFormat_SetIntValue(format, OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_NV12);
    OH_AVFormat_SetDoubleValue(format, OH_MD_KEY_FRAME_RATE, 60.0);
    // Enable ultra-low-latency hardware decode mode (safe no-op if platform does not support it)
    OH_AVFormat_SetIntValue(format, OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY, 1);

    ret = OH_VideoDecoder_Configure(dec, format);
    OH_AVFormat_Destroy(format);
    if (ret != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder_Configure failed: %{public}d", ret);
        OH_VideoDecoder_Destroy(dec);
        return false;
    }

    ret = OH_VideoDecoder_SetSurface(dec, targetWindow);
    if (ret != AV_ERR_OK && targetWindow != displayWindow_) {
        OH_LOG_WARN(LOG_APP, "SetSurface(GPU NativeImage) failed=%{public}d, falling back to direct surface", ret);
        targetWindow = displayWindow_;
        ret = OH_VideoDecoder_SetSurface(dec, targetWindow);
    }
    if (ret != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder_SetSurface failed: %{public}d", ret);
        OH_VideoDecoder_Destroy(dec);
        return false;
    }

    ret = OH_VideoDecoder_Prepare(dec);
    if (ret != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder_Prepare failed: %{public}d", ret);
        OH_VideoDecoder_Destroy(dec);
        return false;
    }

    ret = OH_VideoDecoder_Start(dec);
    if (ret != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder_Start failed: %{public}d", ret);
        OH_VideoDecoder_Destroy(dec);
        return false;
    }

    decoder_ = dec;
    decoderRunning_ = true;
    spsPpsInjected_ = false;
    activeIsHardware_.store(chosenHw, std::memory_order_relaxed);
    activeDecoderName_ = chosenName.empty() ? "video/avc" : chosenName;

    OH_LOG_INFO(
        LOG_APP,
        "OH_VideoDecoder started: name=%{public}s hw=%{public}d lowLatency=%{public}d %{public}dx%{public}d gpuZeroCopy=%{public}d",
        activeDecoderName_.c_str(),
        chosenHw ? 1 : 0,
        lowLatencySupported ? 1 : 0,
        width_,
        height_,
        (targetWindow != displayWindow_) ? 1 : 0
    );
    return true;
}

void VideoDecoder::DestroyDecoderLocked() {
    if (decoder_ != nullptr) {
        OH_AVCodec* old = decoder_;
        decoder_ = nullptr;
        decoderRunning_ = false;
        availableInputs_.clear();
        ptsEnqueueNs_.clear();
        OH_VideoDecoder_Stop(old);
        OH_VideoDecoder_Destroy(old);
    }
}

void VideoDecoder::DrainInputLocked() {
    if (!decoderRunning_ || decoder_ == nullptr) {
        return;
    }

    while (!availableInputs_.empty() && !pendingFrames_.empty()) {
        AvailableInput slot = availableInputs_.front();
        PendingFrame frame = std::move(pendingFrames_.front());
        availableInputs_.pop_front();
        pendingFrames_.pop_front();

        if (slot.buffer == nullptr) {
            continue;
        }

        uint8_t* dst = OH_AVBuffer_GetAddr(slot.buffer);
        int32_t capacity = OH_AVBuffer_GetCapacity(slot.buffer);
        if (dst == nullptr || capacity <= 0 || static_cast<size_t>(capacity) < frame.data.size()) {
            OH_LOG_WARN(LOG_APP, "Video input buffer too small: cap=%{public}d need=%{public}zu",
                        capacity, frame.data.size());
            awaitingKeyframe_ = true;
            RequestKeyframeThrottledLocked();
            availableInputs_.push_front(slot);
            continue;
        }

        std::memcpy(dst, frame.data.data(), frame.data.size());

        OH_AVCodecBufferAttr attr{};
        attr.offset = 0;
        attr.size = static_cast<int32_t>(frame.data.size());
        attr.pts = frame.ptsUs;
        attr.flags = frame.flags;

        int32_t ret = OH_AVBuffer_SetBufferAttr(slot.buffer, &attr);
        if (ret != AV_ERR_OK) {
            OH_LOG_ERROR(LOG_APP, "OH_AVBuffer_SetBufferAttr failed: %{public}d", ret);
            availableInputs_.push_front(slot);
            continue;
        }

        if ((frame.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) == 0) {
            if (ptsEnqueueNs_.size() > 64) {
                ptsEnqueueNs_.clear();
            }
            ptsEnqueueNs_[frame.ptsUs] = NowMonotonicNs();
        }

        ret = OH_VideoDecoder_PushInputBuffer(decoder_, slot.index);
        if (ret != AV_ERR_OK) {
            OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder_PushInputBuffer failed: %{public}d", ret);
            codecNeedsReset_ = true;
            RequestKeyframeThrottledLocked();
            break;
        }
    }
}

void VideoDecoder::RequestKeyframeThrottledLocked() {
    int64_t now = NowMonotonicNs();
    if (now - lastKeyframeRequestNs_ < kKeyframeThrottleNs) {
        return;
    }
    lastKeyframeRequestNs_ = now;
    auto cb = onNeedKeyframe_;
    if (cb) {
        cb();
    }
}

void VideoDecoder::OnCodecError(OH_AVCodec* codec, int32_t errorCode, void* userData) {
    if (userData != nullptr) {
        reinterpret_cast<VideoDecoder*>(userData)->HandleCodecError(codec, errorCode);
    }
}

void VideoDecoder::OnCodecStreamChanged(OH_AVCodec* codec, OH_AVFormat* format, void* userData) {
    if (userData != nullptr) {
        reinterpret_cast<VideoDecoder*>(userData)->HandleStreamChanged(codec, format);
    }
}

void VideoDecoder::OnCodecNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData) {
    if (userData != nullptr) {
        reinterpret_cast<VideoDecoder*>(userData)->HandleNeedInputBuffer(codec, index, buffer);
    }
}

void VideoDecoder::OnCodecNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData) {
    if (userData != nullptr) {
        reinterpret_cast<VideoDecoder*>(userData)->HandleNewOutputBuffer(codec, index, buffer);
    }
}

void VideoDecoder::HandleCodecError(OH_AVCodec* codec, int32_t errorCode) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (codec != decoder_) {
        return;
    }
    OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder error=%{public}d, scheduling reset + IDR request", errorCode);
    codecNeedsReset_ = true;
    awaitingKeyframe_ = true;
    RequestKeyframeThrottledLocked();
}

void VideoDecoder::HandleStreamChanged(OH_AVCodec* codec, OH_AVFormat* format) {
    int32_t newW = 0;
    int32_t newH = 0;
    bool notifyGpu = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec != decoder_ || format == nullptr) {
            return;
        }
        int32_t w = 0;
        int32_t h = 0;
        if (OH_AVFormat_GetIntValue(format, OH_MD_KEY_WIDTH, &w) && w > 0) {
            width_ = w;
        }
        if (OH_AVFormat_GetIntValue(format, OH_MD_KEY_HEIGHT, &h) && h > 0) {
            height_ = h;
        }
        newW = width_;
        newH = height_;
        notifyGpu = gpuPipelineAttached_;
        OH_LOG_INFO(LOG_APP, "VideoDecoder stream changed: %{public}dx%{public}d", width_, height_);
    }
    if (notifyGpu && newW > 0 && newH > 0) {
        gpuRenderer_.UpdateVideoSize(newW, newH);
    }
}

void VideoDecoder::HandleNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (codec != decoder_ || !decoderRunning_) {
        return;
    }
    availableInputs_.push_back({index, buffer});
    DrainInputLocked();
}

void VideoDecoder::HandleNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer) {
    FirstFrameCallback firstCb;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec != decoder_ || !decoderRunning_) {
            return;
        }

        OH_AVCodecBufferAttr attr{};
        if (buffer != nullptr && OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK) {
            auto it = ptsEnqueueNs_.find(attr.pts);
            if (it != ptsEnqueueNs_.end()) {
                double ms = static_cast<double>(NowMonotonicNs() - it->second) / 1e6;
                ptsEnqueueNs_.erase(it);
                if (ms >= 0.0 && ms < 500.0) {
                    double prev = smoothedDecodeMs_.load(std::memory_order_relaxed);
                    double next = prev < 0.0 ? ms : (prev * 0.8 + ms * 0.2);
                    smoothedDecodeMs_.store(next, std::memory_order_relaxed);
                }
            }
        }

        int32_t ret = OH_VideoDecoder_RenderOutputBuffer(decoder_, index);
        if (ret != AV_ERR_OK) {
            OH_LOG_WARN(LOG_APP, "OH_VideoDecoder_RenderOutputBuffer failed: %{public}d", ret);
            return;
        }

        renderedFrames_.fetch_add(1, std::memory_order_relaxed);
        if (!firstFrameNotified_) {
            firstFrameNotified_ = true;
            firstCb = onFirstFrame_;
        }
    }

    if (firstCb) {
        firstCb();
    }
}

} // namespace xboxpad
