#ifndef XBOXPAD_ANDROID_AUDIO_ENGINE_H
#define XBOXPAD_ANDROID_AUDIO_ENGINE_H

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <mutex>
#include <thread>
#include <vector>

#include <aaudio/AAudio.h>
#include <media/NdkMediaCodec.h>

namespace xboxpad {

class AudioEngine {
public:
    AudioEngine();
    ~AudioEngine();

    AudioEngine(const AudioEngine&) = delete;
    AudioEngine& operator=(const AudioEngine&) = delete;

    bool Start(uint32_t sampleRate, uint16_t channels);
    void Stop();

    void EnqueueOpusFrame(
        const uint8_t* data,
        size_t len,
        int64_t ptsUs,
        uint32_t sampleRate,
        uint16_t channels
    );

    void SetUserMuted(bool muted);
    void SetGuardMuted(bool muted);
    bool IsEffectivelyMuted() const;
    double GetBufferedMs() const;

private:
    struct PendingOpusPacket {
        std::vector<uint8_t> data;
        int64_t ptsUs = 0;
    };

    static void BuildOpusHead(uint8_t out[19], uint32_t sampleRate, uint16_t channels);
    static aaudio_data_callback_result_t OnAudioData(
        AAudioStream* stream,
        void* userData,
        void* audioData,
        int32_t numFrames
    );
    static void OnAudioError(AAudioStream* stream, void* userData, aaudio_result_t error);

    bool StartCodecLocked(uint32_t sampleRate, uint16_t channels);
    bool StartRendererLocked(uint32_t sampleRate, uint16_t channels);
    void StopInternal();
    void DecodeLoop();
    void PushPcmToRing(const int16_t* samples, size_t sampleCount);
    size_t PopPcmFromRing(int16_t* outSamples, size_t sampleCount);
    void ClearRing();

    std::mutex lifecycleMutex_;
    std::mutex queueMutex_;
    std::condition_variable queueCv_;
    mutable std::mutex ringMutex_;

    AMediaCodec* codec_ = nullptr;
    AAudioStream* stream_ = nullptr;
    std::thread decodeThread_;

    std::atomic<bool> running_{false};
    std::atomic<bool> userMuted_{false};
    std::atomic<bool> guardMuted_{false};

    uint32_t sampleRate_ = 48000;
    uint16_t channels_ = 2;

    std::deque<PendingOpusPacket> pendingPackets_;

    std::vector<int16_t> ringBuffer_;
    size_t ringCapacity_ = 0;
    size_t ringRead_ = 0;
    size_t ringWrite_ = 0;
    size_t ringCount_ = 0;
    bool priming_ = true;
    size_t primingThresholdSamples_ = 0;
    size_t targetBufferedSamples_ = 0;
    size_t maxBufferedSamples_ = 0;
    int32_t fadeInRemainingFrames_ = 0;
};

} // namespace xboxpad

#endif // XBOXPAD_ANDROID_AUDIO_ENGINE_H
