#ifndef XBOXPAD_ANDROID_VIDEO_DECODER_H
#define XBOXPAD_ANDROID_VIDEO_DECODER_H

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include <android/native_window.h>
#include <media/NdkMediaCodec.h>

namespace xboxpad {

struct VideoSelfTestReport {
    bool passed = false;
    bool hwDecoderActive = false;
    std::string decoderName;
    int32_t decodedFrames = 0;
    double avgDecodeMs = -1.0;
    int32_t width = 0;
    int32_t height = 0;
    std::string detail;
};

class VideoDecoder {
public:
    using KeyframeRequestCallback = std::function<void()>;
    using FirstFrameCallback = std::function<void()>;

    VideoDecoder();
    ~VideoDecoder();

    VideoDecoder(const VideoDecoder&) = delete;
    VideoDecoder& operator=(const VideoDecoder&) = delete;

    void SetCallbacks(KeyframeRequestCallback onNeedKeyframe, FirstFrameCallback onFirstFrame);

    int32_t AttachWindow(ANativeWindow* window, int32_t width, int32_t height);
    void DetachWindow();
    void ResetForStream(int32_t width, int32_t height);
    void Stop(bool releaseWindow);

    void EnqueueAccessUnit(const uint8_t* data, size_t len, int64_t ptsUs, bool keyframe);

    double GetLatestDecodeMs() const;
    uint64_t GetRenderedFrames() const;
    bool IsHardwareDecoderActive() const;
    std::string GetActiveDecoderName() const;

    static VideoSelfTestReport RunH264SelfTest(ANativeWindow* window, int32_t durationMs);

private:
    struct PendingFrame {
        std::vector<uint8_t> data;
        int64_t ptsUs = 0;
        uint32_t flags = 0;
        bool isKeyframe = false;
    };

    static void ExtractSpsPpsAndFlags(
        const uint8_t* data,
        size_t len,
        bool& hasSpsOrPps,
        bool& hasIdr,
        bool& hasVclSlice,
        std::vector<uint8_t>& outSpsPps
    );

    bool EnsureDecoderStartedLocked();
    void StopDecoderAndThreads();
    void InputLoop();
    void OutputLoop();
    void RequestKeyframeThrottledLocked();

    mutable std::mutex stateMutex_;
    std::mutex queueMutex_;
    std::condition_variable queueCv_;
    std::mutex ptsMutex_;

    ANativeWindow* window_ = nullptr;
    AMediaCodec* codec_ = nullptr;

    int32_t width_ = 1920;
    int32_t height_ = 1080;

    std::atomic<bool> running_{false};
    std::atomic<bool> codecNeedsReset_{false};
    bool awaitingKeyframe_ = true;
    bool firstFrameNotified_ = false;
    int64_t lastKeyframeRequestNs_ = 0;
    uint64_t overflowCount_ = 0;

    std::vector<uint8_t> cachedSpsPps_;
    std::deque<PendingFrame> pendingFrames_;
    std::unordered_map<int64_t, int64_t> ptsEnqueueNs_;

    std::thread inputThread_;
    std::thread outputThread_;

    std::atomic<double> smoothedDecodeMs_{-1.0};
    std::atomic<uint64_t> renderedFrames_{0};
    std::atomic<bool> hwDecoderActive_{false};
    std::string activeDecoderName_;

    KeyframeRequestCallback onNeedKeyframe_;
    FirstFrameCallback onFirstFrame_;
};

} // namespace xboxpad

#endif // XBOXPAD_ANDROID_VIDEO_DECODER_H
