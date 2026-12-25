#include "video_decoder.h"

#include <algorithm>
#include <chrono>
#include <cstring>

#include <android/log.h>
#include <media/NdkMediaFormat.h>

#include "selftest_h264.h"

#define VDEC_TAG "XboxPadVDec"
#define VDEC_LOGI(...) __android_log_print(ANDROID_LOG_INFO, VDEC_TAG, __VA_ARGS__)
#define VDEC_LOGW(...) __android_log_print(ANDROID_LOG_WARN, VDEC_TAG, __VA_ARGS__)
#define VDEC_LOGE(...) __android_log_print(ANDROID_LOG_ERROR, VDEC_TAG, __VA_ARGS__)

namespace xboxpad {

namespace {

constexpr size_t kMaxPendingVideoFrames = 24;
constexpr int64_t kKeyframeThrottleNs = 800LL * 1000LL * 1000LL; // 800 ms
constexpr int kMaxConsecutiveDequeueTimeouts = 30; // ~450 ms (30 * 15ms)
constexpr uint32_t kFlagKeyFrame = 1;
constexpr uint32_t kFlagCodecConfig = 2;

int64_t NowMonotonicNs() {
    auto now = std::chrono::steady_clock::now().time_since_epoch();
    return std::chrono::duration_cast<std::chrono::nanoseconds>(now).count();
}

bool IsLikelyHardwareCodec(const std::string& name) {
    if (name.empty()) {
        return false;
    }
    if (name.find("OMX.mesa.") == 0) {
        return true;
    }
    if (name.find("c2.android.") == 0 || name.find("OMX.google.") == 0) {
        return false;
    }
    return true;
}

} // namespace

VideoDecoder::VideoDecoder() = default;

VideoDecoder::~VideoDecoder() {
    Stop(true);
}

void VideoDecoder::SetCallbacks(KeyframeRequestCallback onNeedKeyframe, FirstFrameCallback onFirstFrame) {
    std::lock_guard<std::mutex> lock(stateMutex_);
    onNeedKeyframe_ = std::move(onNeedKeyframe);
    onFirstFrame_ = std::move(onFirstFrame);
}

int32_t VideoDecoder::AttachWindow(ANativeWindow* window, int32_t width, int32_t height) {
    StopDecoderAndThreads();

    std::lock_guard<std::mutex> lock(stateMutex_);
    if (window_ != nullptr) {
        ANativeWindow_release(window_);
        window_ = nullptr;
    }
    if (window == nullptr) {
        return -1;
    }

    ANativeWindow_acquire(window);
    window_ = window;
    if (width > 0) {
        width_ = width;
    }
    if (height > 0) {
        height_ = height;
    }
    awaitingKeyframe_ = true;
    firstFrameNotified_ = false;
    codecNeedsReset_.store(false, std::memory_order_release);

    VDEC_LOGI("Attached TextureView ANativeWindow %dx%d", width_, height_);
    return 0;
}

void VideoDecoder::DetachWindow() {
    Stop(true);
}

void VideoDecoder::ResetForStream(int32_t width, int32_t height) {
    StopDecoderAndThreads();

    std::lock_guard<std::mutex> lock(stateMutex_);
    if (width > 0) {
        width_ = width;
    }
    if (height > 0) {
        height_ = height;
    }
    cachedSpsPps_.clear();
    {
        std::lock_guard<std::mutex> qlock(queueMutex_);
        pendingFrames_.clear();
    }
    {
        std::lock_guard<std::mutex> plock(ptsMutex_);
        ptsEnqueueNs_.clear();
    }
    awaitingKeyframe_ = true;
    firstFrameNotified_ = false;
    lastKeyframeRequestNs_ = 0;
    overflowCount_ = 0;
    codecNeedsReset_.store(false, std::memory_order_release);
    smoothedDecodeMs_.store(-1.0, std::memory_order_relaxed);
    renderedFrames_.store(0, std::memory_order_relaxed);
}

void VideoDecoder::Stop(bool releaseWindow) {
    StopDecoderAndThreads();

    std::lock_guard<std::mutex> lock(stateMutex_);
    {
        std::lock_guard<std::mutex> qlock(queueMutex_);
        pendingFrames_.clear();
    }
    {
        std::lock_guard<std::mutex> plock(ptsMutex_);
        ptsEnqueueNs_.clear();
    }
    awaitingKeyframe_ = true;
    firstFrameNotified_ = false;
    lastKeyframeRequestNs_ = 0;
    overflowCount_ = 0;
    codecNeedsReset_.store(false, std::memory_order_release);

    if (releaseWindow && window_ != nullptr) {
        ANativeWindow_release(window_);
        window_ = nullptr;
        VDEC_LOGI("Detached and released ANativeWindow");
    }
}

double VideoDecoder::GetLatestDecodeMs() const {
    return smoothedDecodeMs_.load(std::memory_order_relaxed);
}

uint64_t VideoDecoder::GetRenderedFrames() const {
    return renderedFrames_.load(std::memory_order_relaxed);
}

bool VideoDecoder::IsHardwareDecoderActive() const {
    return hwDecoderActive_.load(std::memory_order_relaxed);
}

std::string VideoDecoder::GetActiveDecoderName() const {
    std::lock_guard<std::mutex> lock(stateMutex_);
    return activeDecoderName_;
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

    if (codecNeedsReset_.exchange(false, std::memory_order_acq_rel)) {
        StopDecoderAndThreads();
    }

    std::lock_guard<std::mutex> lock(stateMutex_);
    if (hasSpsOrPps && !spsPpsChunk.empty()) {
        cachedSpsPps_ = std::move(spsPpsChunk);
    }

    if (window_ == nullptr) {
        return;
    }

    if (!running_.load(std::memory_order_acquire)) {
        if (!EnsureDecoderStartedLocked()) {
            return;
        }
    }

    if (pureCodecConfig) {
        PendingFrame cfg;
        cfg.data.assign(data, data + len);
        cfg.ptsUs = ptsUs;
        cfg.flags = kFlagCodecConfig;
        cfg.isKeyframe = false;
        {
            std::lock_guard<std::mutex> qlock(queueMutex_);
            pendingFrames_.push_back(std::move(cfg));
        }
        queueCv_.notify_one();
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
    } else {
        frame.data.assign(data, data + len);
    }
    frame.ptsUs = ptsUs;
    frame.flags = effectiveKeyframe ? kFlagKeyFrame : 0;
    frame.isKeyframe = effectiveKeyframe;

    bool needKeyframe = false;
    bool didOverflow = false;
    size_t overflowQueueSize = 0;
    uint64_t overflowTotal = 0;
    {
        std::lock_guard<std::mutex> qlock(queueMutex_);
        if (pendingFrames_.size() >= kMaxPendingVideoFrames) {
            didOverflow = true;
            overflowQueueSize = pendingFrames_.size();
            overflowTotal = ++overflowCount_;
            pendingFrames_.clear();
            if (!effectiveKeyframe) {
                awaitingKeyframe_ = true;
                needKeyframe = true;
            }
        }
        if (!needKeyframe) {
            pendingFrames_.push_back(std::move(frame));
        }
    }

    if (didOverflow) {
        VDEC_LOGW(
            "Video pending queue overflow: size=%zu limit=%zu overflows=%llu keyframe=%d needKeyframe=%d",
            overflowQueueSize,
            kMaxPendingVideoFrames,
            static_cast<unsigned long long>(overflowTotal),
            effectiveKeyframe ? 1 : 0,
            needKeyframe ? 1 : 0
        );
    }

    if (needKeyframe) {
        RequestKeyframeThrottledLocked();
        return;
    }

    queueCv_.notify_one();
}

bool VideoDecoder::EnsureDecoderStartedLocked() {
    if (running_.load(std::memory_order_acquire) && codec_ != nullptr) {
        return true;
    }
    if (window_ == nullptr) {
        return false;
    }

    auto tryCreateAndStart = [&](const char* codecName, bool withLowLatency) -> AMediaCodec* {
        AMediaCodec* dec = codecName != nullptr
            ? AMediaCodec_createCodecByName(codecName)
            : AMediaCodec_createDecoderByType("video/avc");
        if (dec == nullptr) {
            return nullptr;
        }

        AMediaFormat* fmt = AMediaFormat_new();
        AMediaFormat_setString(fmt, AMEDIAFORMAT_KEY_MIME, "video/avc");
        AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_WIDTH, width_);
        AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_HEIGHT, height_);
        AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_FRAME_RATE, 60);
        if (withLowLatency) {
            AMediaFormat_setInt32(fmt, "low-latency", 1);
            AMediaFormat_setInt32(fmt, "priority", 0);
        }
        if (!cachedSpsPps_.empty()) {
            AMediaFormat_setBuffer(fmt, "csd-0", cachedSpsPps_.data(), cachedSpsPps_.size());
        }

        media_status_t st = AMediaCodec_configure(dec, fmt, window_, nullptr, 0);
        AMediaFormat_delete(fmt);
        if (st != AMEDIA_OK) {
            VDEC_LOGW("AMediaCodec_configure(%s, lowLatency=%d) failed: %d",
                      codecName ? codecName : "video/avc", withLowLatency ? 1 : 0, static_cast<int>(st));
            AMediaCodec_delete(dec);
            return nullptr;
        }

        st = AMediaCodec_start(dec);
        if (st != AMEDIA_OK) {
            VDEC_LOGW("AMediaCodec_start(%s) failed: %d",
                      codecName ? codecName : "video/avc", static_cast<int>(st));
            AMediaCodec_delete(dec);
            return nullptr;
        }
        return dec;
    };

    std::string chosenName;
    AMediaCodec* dec = tryCreateAndStart("OMX.mesa.video_decoder.avc", true);
    if (dec != nullptr) {
        chosenName = "OMX.mesa.video_decoder.avc";
    } else {
        dec = tryCreateAndStart("OMX.mesa.video_decoder.avc", false);
        if (dec != nullptr) {
            chosenName = "OMX.mesa.video_decoder.avc";
        }
    }

    if (dec == nullptr) {
        dec = tryCreateAndStart(nullptr, true);
        if (dec == nullptr) {
            dec = tryCreateAndStart(nullptr, false);
        }
        if (dec != nullptr) {
            char* realName = nullptr;
            if (AMediaCodec_getName(dec, &realName) == AMEDIA_OK && realName != nullptr) {
                chosenName = realName;
                AMediaCodec_releaseName(dec, realName);
            } else {
                chosenName = "video/avc";
            }
        }
    }

    if (dec == nullptr) {
        VDEC_LOGE("Failed to start any H.264 MediaCodec decoder");
        return false;
    }

    codec_ = dec;
    activeDecoderName_ = chosenName;
    hwDecoderActive_.store(IsLikelyHardwareCodec(chosenName), std::memory_order_relaxed);
    running_.store(true, std::memory_order_release);

    inputThread_ = std::thread(&VideoDecoder::InputLoop, this);
    outputThread_ = std::thread(&VideoDecoder::OutputLoop, this);

    VDEC_LOGI("AMediaCodec H.264 started: name=%s hw=%d %dx%d",
              activeDecoderName_.c_str(),
              hwDecoderActive_.load(std::memory_order_relaxed) ? 1 : 0,
              width_, height_);
    return true;
}

void VideoDecoder::StopDecoderAndThreads() {
    running_.store(false, std::memory_order_release);
    queueCv_.notify_all();

    if (inputThread_.joinable()) {
        inputThread_.join();
    }
    if (outputThread_.joinable()) {
        outputThread_.join();
    }

    std::lock_guard<std::mutex> lock(stateMutex_);
    if (codec_ != nullptr) {
        AMediaCodec_stop(codec_);
        AMediaCodec_delete(codec_);
        codec_ = nullptr;
    }
}

void VideoDecoder::InputLoop() {
    int consecutiveDequeueTimeouts = 0;
    while (running_.load(std::memory_order_acquire)) {
        PendingFrame frame;
        {
            std::unique_lock<std::mutex> qlock(queueMutex_);
            queueCv_.wait_for(qlock, std::chrono::milliseconds(15), [&]() {
                return !running_.load(std::memory_order_acquire) || !pendingFrames_.empty();
            });
            if (!running_.load(std::memory_order_acquire)) {
                break;
            }
            if (pendingFrames_.empty()) {
                continue;
            }
            frame = std::move(pendingFrames_.front());
            pendingFrames_.pop_front();
        }

        AMediaCodec* dec = codec_;
        if (dec == nullptr || !running_.load(std::memory_order_acquire)) {
            break;
        }

        ssize_t bufIdx = AMediaCodec_dequeueInputBuffer(dec, 15000);
        if (bufIdx < 0) {
            if (!running_.load(std::memory_order_acquire)) {
                break;
            }
            // Never silently drop P-frames or keyframes: push back to queue head to preserve H.264 reference chain.
            {
                std::lock_guard<std::mutex> qlock(queueMutex_);
                pendingFrames_.push_front(std::move(frame));
            }
            if (bufIdx == AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
                consecutiveDequeueTimeouts += 1;
                if (consecutiveDequeueTimeouts >= kMaxConsecutiveDequeueTimeouts) {
                    VDEC_LOGW(
                        "AMediaCodec_dequeueInputBuffer timed out %d consecutive times (~%dms), triggering codec reset",
                        consecutiveDequeueTimeouts,
                        consecutiveDequeueTimeouts * 15
                    );
                    codecNeedsReset_.store(true, std::memory_order_release);
                    break;
                }
            } else {
                VDEC_LOGW("AMediaCodec_dequeueInputBuffer error=%zd, triggering codec reset", bufIdx);
                codecNeedsReset_.store(true, std::memory_order_release);
                break;
            }
            continue;
        }

        consecutiveDequeueTimeouts = 0;

        size_t bufSize = 0;
        uint8_t* dst = AMediaCodec_getInputBuffer(dec, static_cast<size_t>(bufIdx), &bufSize);
        if (dst == nullptr || bufSize < frame.data.size()) {
            VDEC_LOGW("Input buffer too small cap=%zu need=%zu", bufSize, frame.data.size());
            AMediaCodec_queueInputBuffer(dec, static_cast<size_t>(bufIdx), 0, 0, frame.ptsUs, 0);
            continue;
        }

        std::memcpy(dst, frame.data.data(), frame.data.size());
        if ((frame.flags & kFlagCodecConfig) == 0) {
            std::lock_guard<std::mutex> plock(ptsMutex_);
            if (ptsEnqueueNs_.size() > 64) {
                ptsEnqueueNs_.clear();
            }
            ptsEnqueueNs_[frame.ptsUs] = NowMonotonicNs();
        }

        media_status_t st = AMediaCodec_queueInputBuffer(
            dec,
            static_cast<size_t>(bufIdx),
            0,
            frame.data.size(),
            frame.ptsUs,
            frame.flags
        );
        if (st != AMEDIA_OK) {
            VDEC_LOGE("AMediaCodec_queueInputBuffer failed: %d", static_cast<int>(st));
            codecNeedsReset_.store(true, std::memory_order_release);
            break;
        }
    }
}

void VideoDecoder::OutputLoop() {
    while (running_.load(std::memory_order_acquire)) {
        AMediaCodec* dec = codec_;
        if (dec == nullptr) {
            break;
        }

        AMediaCodecBufferInfo info{};
        ssize_t outIdx = AMediaCodec_dequeueOutputBuffer(dec, &info, 10000);
        if (outIdx >= 0) {
            {
                std::lock_guard<std::mutex> plock(ptsMutex_);
                auto it = ptsEnqueueNs_.find(info.presentationTimeUs);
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

            media_status_t st = AMediaCodec_releaseOutputBuffer(dec, static_cast<size_t>(outIdx), true);
            if (st != AMEDIA_OK) {
                VDEC_LOGW("AMediaCodec_releaseOutputBuffer failed: %d", static_cast<int>(st));
                continue;
            }

            renderedFrames_.fetch_add(1, std::memory_order_relaxed);

            FirstFrameCallback firstCb;
            {
                std::lock_guard<std::mutex> lock(stateMutex_);
                if (!firstFrameNotified_) {
                    firstFrameNotified_ = true;
                    firstCb = onFirstFrame_;
                }
            }
            if (firstCb) {
                firstCb();
            }
        } else if (outIdx == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
            AMediaFormat* fmt = AMediaCodec_getOutputFormat(dec);
            if (fmt != nullptr) {
                int32_t w = 0;
                int32_t h = 0;
                AMediaFormat_getInt32(fmt, AMEDIAFORMAT_KEY_WIDTH, &w);
                AMediaFormat_getInt32(fmt, AMEDIAFORMAT_KEY_HEIGHT, &h);
                VDEC_LOGI("AMediaCodec output format changed: %dx%d", w, h);
                AMediaFormat_delete(fmt);
            }
        } else if (outIdx == AMEDIACODEC_INFO_TRY_AGAIN_LATER ||
                   outIdx == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) {
            // Normal polling
        } else {
            VDEC_LOGE("AMediaCodec_dequeueOutputBuffer error: %zd", outIdx);
            codecNeedsReset_.store(true, std::memory_order_release);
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

VideoSelfTestReport VideoDecoder::RunH264SelfTest(ANativeWindow* window, int32_t durationMs) {
    VideoSelfTestReport report;
    report.width = kSelfTestWidth;
    report.height = kSelfTestHeight;

    if (window == nullptr) {
        report.detail = "Surface ANativeWindow is null";
        return report;
    }

    int32_t clampedMs = std::clamp(durationMs, 600, 6000);
    VideoDecoder tester;
    if (tester.AttachWindow(window, kSelfTestWidth, kSelfTestHeight) != 0) {
        report.detail = "AttachWindow failed";
        return report;
    }

    int32_t totalFrames = std::max(12, clampedMs / 16);
    int64_t ptsUs = 0;
    for (int32_t i = 0; i < totalFrames; ++i) {
        const uint8_t* ptr = (i % 2 == 0) ? kSelfTestH264Frame0 : kSelfTestH264Frame1;
        size_t len = (i % 2 == 0) ? sizeof(kSelfTestH264Frame0) : sizeof(kSelfTestH264Frame1);
        tester.EnqueueAccessUnit(ptr, len, ptsUs, true);
        ptsUs += 16667;
        std::this_thread::sleep_for(std::chrono::milliseconds(16));
    }

    // Allow remaining frames to drain & render
    std::this_thread::sleep_for(std::chrono::milliseconds(220));

    report.decodedFrames = static_cast<int32_t>(tester.GetRenderedFrames());
    report.decoderName = tester.GetActiveDecoderName();
    report.hwDecoderActive = tester.IsHardwareDecoderActive();
    report.avgDecodeMs = tester.GetLatestDecodeMs();
    report.passed = report.decodedFrames >= 6;
    report.detail = report.passed
        ? ("H.264 decode OK via " + report.decoderName)
        : ("H.264 decode produced too few frames (" + std::to_string(report.decodedFrames) + ")");

    VDEC_LOGI("H264SelfTest: passed=%d decoder=%s hw=%d frames=%d avgDecodeMs=%.2f",
              report.passed ? 1 : 0,
              report.decoderName.c_str(),
              report.hwDecoderActive ? 1 : 0,
              report.decodedFrames,
              report.avgDecodeMs);

    tester.Stop(true);
    return report;
}

} // namespace xboxpad
