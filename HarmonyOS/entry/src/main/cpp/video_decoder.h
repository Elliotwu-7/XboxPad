#ifndef XBOXPAD_OHOS_VIDEO_DECODER_H
#define XBOXPAD_OHOS_VIDEO_DECODER_H

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avbuffer_info.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <native_window/external_window.h>

#include "gpu_renderer.h"

namespace xboxpad {

class VideoDecoder {
public:
    using KeyframeRequestCallback = std::function<void()>;
    using FirstFrameCallback = std::function<void()>;

    VideoDecoder();
    ~VideoDecoder();

    VideoDecoder(const VideoDecoder&) = delete;
    VideoDecoder& operator=(const VideoDecoder&) = delete;

    void SetCallbacks(KeyframeRequestCallback onNeedKeyframe, FirstFrameCallback onFirstFrame);

    /// Attach an ArkTS XComponent surface ID and initialize the zero-copy GPU + hardware decode pipeline.
    int32_t AttachSurface(uint64_t surfaceId, int32_t width, int32_t height);

    /// Update viewport / target resolution hint (optional).
    void UpdateHintSize(int32_t width, int32_t height);

    /// Live-update hardware acceleration & frame interpolation settings.
    void UpdateEnhancementConfig(const VideoEnhancementConfig& config);

    /// Detach surface and release the active hardware decoder, GPU renderer, and OHNativeWindow.
    void DetachSurface();

    /// Reset decoder & GPU state for a new stream or reconnect while keeping the attached surface.
    void ResetForStream(int32_t width, int32_t height);

    /// Stop decoding and release decoder resources (keeps or clears surface per argument).
    void Stop(bool releaseSurface);

    /// Feed an Annex-B H.264 access unit directly from RustCore.
    void EnqueueAccessUnit(const uint8_t* data, size_t len, int64_t ptsUs, bool keyframe);

    /// Latest smoothed hardware decode time in milliseconds (-1 if unavailable).
    double GetLatestDecodeMs() const;

    /// Total frames successfully decoded & rendered.
    uint64_t GetRenderedFrames() const;

    /// Whether the active OH_VideoDecoder instance is hardware-accelerated.
    bool IsHardwareDecoderActive() const;

    /// Active decoder codec name (e.g. OH.Media.Codec.Decoder.Video.AVC).
    std::string GetActiveDecoderName() const;

    /// Live GPU rendering, display Hz, XEngine, and optical-flow interpolation telemetry.
    GpuRenderTelemetry GetGpuTelemetry() const;

private:
    struct PendingFrame {
        std::vector<uint8_t> data;
        int64_t ptsUs = 0;
        uint32_t flags = AVCODEC_BUFFER_FLAGS_NONE;
        bool isKeyframe = false;
    };

    struct AvailableInput {
        uint32_t index = 0;
        OH_AVBuffer* buffer = nullptr;
    };

    bool EnsureDecoderStartedLocked();
    void DestroyDecoderLocked();
    void DrainInputLocked();
    void RequestKeyframeThrottledLocked();

    static void ExtractSpsPpsAndFlags(
        const uint8_t* data,
        size_t len,
        bool& hasSpsOrPps,
        bool& hasIdr,
        bool& hasVclSlice,
        std::vector<uint8_t>& outSpsPps
    );

    static void OnCodecError(OH_AVCodec* codec, int32_t errorCode, void* userData);
    static void OnCodecStreamChanged(OH_AVCodec* codec, OH_AVFormat* format, void* userData);
    static void OnCodecNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData);
    static void OnCodecNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData);

    void HandleCodecError(OH_AVCodec* codec, int32_t errorCode);
    void HandleStreamChanged(OH_AVCodec* codec, OH_AVFormat* format);
    void HandleNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer);
    void HandleNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer);

    mutable std::mutex mutex_;
    OHNativeWindow* displayWindow_ = nullptr;
    uint64_t surfaceId_ = 0;
    OH_AVCodec* decoder_ = nullptr;
    bool decoderRunning_ = false;
    bool awaitingKeyframe_ = true;
    bool firstFrameNotified_ = false;
    bool codecNeedsReset_ = false;
    bool gpuPipelineAttached_ = false;

    int32_t width_ = 1920;
    int32_t height_ = 1080;

    VideoEnhancementConfig enhancementConfig_{};
    GpuVideoRenderer gpuRenderer_;

    std::atomic<bool> activeIsHardware_{false};
    std::string activeDecoderName_;

    std::vector<uint8_t> cachedSpsPps_;
    bool spsPpsInjected_ = false;
    std::deque<PendingFrame> pendingFrames_;
    std::deque<AvailableInput> availableInputs_;
    std::unordered_map<int64_t, int64_t> ptsEnqueueNs_;

    int64_t lastKeyframeRequestNs_ = 0;
    std::atomic<double> smoothedDecodeMs_{-1.0};
    std::atomic<uint64_t> renderedFrames_{0};

    KeyframeRequestCallback onNeedKeyframe_;
    FirstFrameCallback onFirstFrame_;
};

} // namespace xboxpad

#endif // XBOXPAD_OHOS_VIDEO_DECODER_H
