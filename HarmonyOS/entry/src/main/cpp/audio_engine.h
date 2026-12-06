#ifndef XBOXPAD_OHOS_AUDIO_ENGINE_H
#define XBOXPAD_OHOS_AUDIO_ENGINE_H

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <mutex>
#include <vector>

#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avbuffer_info.h>
#include <multimedia/player_framework/native_avcodec_audiocodec.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <ohaudio/native_audiorenderer.h>
#include <ohaudio/native_audiostreambuilder.h>

namespace xboxpad {

/// Low-latency HarmonyOS NEXT Opus decoder (OH_AudioCodec) + OHAudio fast-path PCM renderer.
class AudioEngine {
public:
    AudioEngine();
    ~AudioEngine();

    AudioEngine(const AudioEngine&) = delete;
    AudioEngine& operator=(const AudioEngine&) = delete;

    bool Start(uint32_t sampleRate = 48000, uint16_t channels = 2);
    void Stop();
    void SetMuted(bool muted);

    /// Push a raw Opus packet straight from RustCore's WebRTC audio callback.
    void EnqueueOpusFrame(const uint8_t* data, size_t len, int64_t ptsUs, uint32_t sampleRate, uint16_t channels);

    /// Current buffered PCM duration in milliseconds.
    double GetBufferedMs() const;

private:
    struct PendingOpusPacket {
        std::vector<uint8_t> data;
        int64_t ptsUs = 0;
    };

    struct AvailableInput {
        uint32_t index = 0;
        OH_AVBuffer* buffer = nullptr;
    };

    bool StartCodecLocked(uint32_t sampleRate, uint16_t channels);
    bool StartRendererLocked(uint32_t sampleRate, uint16_t channels);
    void StopLocked();
    void DrainInputLocked();
    void PushPcmToRing(const int16_t* samples, size_t sampleCount);
    size_t PopPcmFromRing(int16_t* outSamples, size_t sampleCount);
    void ClearRing();

    static void BuildOpusHead(uint8_t out[19], uint32_t sampleRate, uint16_t channels);

    static void OnCodecError(OH_AVCodec* codec, int32_t errorCode, void* userData);
    static void OnCodecStreamChanged(OH_AVCodec* codec, OH_AVFormat* format, void* userData);
    static void OnCodecNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData);
    static void OnCodecNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData);

    static int32_t OnRendererWriteData(OH_AudioRenderer* renderer, void* userData, void* buffer, int32_t length);
    static int32_t OnRendererError(OH_AudioRenderer* renderer, void* userData, OH_AudioStream_Result error);

    void HandleNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer);
    void HandleNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer);
    int32_t HandleRendererWriteData(void* buffer, int32_t length);

    std::mutex codecMutex_;
    OH_AVCodec* audioDecoder_ = nullptr;
    OH_AudioRenderer* audioRenderer_ = nullptr;
    bool running_ = false;
    uint32_t sampleRate_ = 48000;
    uint16_t channels_ = 2;

    std::deque<PendingOpusPacket> pendingPackets_;
    std::deque<AvailableInput> availableInputs_;

    std::atomic<bool> muted_{false};

    // Lightweight mutex guarding S16LE interleaved ring buffer (500ms capacity)
    mutable std::mutex ringMutex_;
    std::vector<int16_t> ringBuffer_;
    size_t ringCapacity_ = 0;
    size_t ringRead_ = 0;
    size_t ringWrite_ = 0;
    size_t ringCount_ = 0;
    bool priming_ = true;
    size_t primingThresholdSamples_ = 0;
    size_t maxBufferedSamples_ = 0;
    size_t targetBufferedSamples_ = 0;
    int32_t fadeInRemainingFrames_ = 0;
};

} // namespace xboxpad

#endif // XBOXPAD_OHOS_AUDIO_ENGINE_H
