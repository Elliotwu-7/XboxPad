#include "audio_engine.h"

#include <algorithm>
#include <chrono>
#include <cstring>

#include <android/log.h>
#include <media/NdkMediaFormat.h>

#define AUD_TAG "XboxPadAudio"
#define AUD_LOGI(...) __android_log_print(ANDROID_LOG_INFO, AUD_TAG, __VA_ARGS__)
#define AUD_LOGW(...) __android_log_print(ANDROID_LOG_WARN, AUD_TAG, __VA_ARGS__)
#define AUD_LOGE(...) __android_log_print(ANDROID_LOG_ERROR, AUD_TAG, __VA_ARGS__)

namespace xboxpad {

namespace {
constexpr size_t kMaxPendingOpusPackets = 16;
constexpr int32_t kFadeInFrames = 144; // 3 ms @ 48 kHz
} // namespace

AudioEngine::AudioEngine() = default;

AudioEngine::~AudioEngine() {
    Stop();
}

void AudioEngine::BuildOpusHead(uint8_t out[19], uint32_t sampleRate, uint16_t channels) {
    std::memset(out, 0, 19);
    std::memcpy(out, "OpusHead", 8);
    out[8] = 1; // Version 1
    out[9] = static_cast<uint8_t>(channels > 0 ? channels : 2);
    // Pre-skip = 312 samples (little-endian)
    out[10] = static_cast<uint8_t>(312 & 0xFF);
    out[11] = static_cast<uint8_t>((312 >> 8) & 0xFF);
    uint32_t sr = sampleRate > 0 ? sampleRate : 48000;
    out[12] = static_cast<uint8_t>(sr & 0xFF);
    out[13] = static_cast<uint8_t>((sr >> 8) & 0xFF);
    out[14] = static_cast<uint8_t>((sr >> 16) & 0xFF);
    out[15] = static_cast<uint8_t>((sr >> 24) & 0xFF);
}

bool AudioEngine::Start(uint32_t sampleRate, uint16_t channels) {
    Stop();

    std::lock_guard<std::mutex> lock(lifecycleMutex_);
    uint32_t sr = sampleRate > 0 ? sampleRate : 48000;
    uint16_t ch = (channels == 1 || channels == 2) ? channels : 2;
    sampleRate_ = sr;
    channels_ = ch;

    {
        std::lock_guard<std::mutex> rlock(ringMutex_);
        ringCapacity_ = std::max<size_t>(static_cast<size_t>(sr) * ch / 2, 16384);
        ringBuffer_.assign(ringCapacity_, 0);
        ringRead_ = 0;
        ringWrite_ = 0;
        ringCount_ = 0;
        priming_ = true;
        primingThresholdSamples_ = static_cast<size_t>(sr) * ch * 32 / 1000;
        targetBufferedSamples_ = static_cast<size_t>(sr) * ch * 40 / 1000;
        maxBufferedSamples_ = static_cast<size_t>(sr) * ch * 95 / 1000;
        fadeInRemainingFrames_ = kFadeInFrames;
    }

    if (!StartCodecLocked(sr, ch)) {
        return false;
    }
    if (!StartRendererLocked(sr, ch)) {
        if (codec_ != nullptr) {
            AMediaCodec_stop(codec_);
            AMediaCodec_delete(codec_);
            codec_ = nullptr;
        }
        return false;
    }

    running_.store(true, std::memory_order_release);
    decodeThread_ = std::thread(&AudioEngine::DecodeLoop, this);
    AUD_LOGI("AudioEngine started (Opus -> AAudio S16LE %uHz %uch)", sr, ch);
    return true;
}

void AudioEngine::Stop() {
    StopInternal();
}

void AudioEngine::StopInternal() {
    running_.store(false, std::memory_order_release);
    queueCv_.notify_all();

    if (decodeThread_.joinable()) {
        decodeThread_.join();
    }

    std::lock_guard<std::mutex> lock(lifecycleMutex_);
    {
        std::lock_guard<std::mutex> qlock(queueMutex_);
        pendingPackets_.clear();
    }
    if (stream_ != nullptr) {
        AAudioStream_requestStop(stream_);
        AAudioStream_close(stream_);
        stream_ = nullptr;
    }
    if (codec_ != nullptr) {
        AMediaCodec_stop(codec_);
        AMediaCodec_delete(codec_);
        codec_ = nullptr;
    }
    ClearRing();
}

void AudioEngine::SetUserMuted(bool muted) {
    userMuted_.store(muted, std::memory_order_release);
    if (IsEffectivelyMuted()) {
        ClearRing();
    }
}

void AudioEngine::SetGuardMuted(bool muted) {
    guardMuted_.store(muted, std::memory_order_release);
    if (IsEffectivelyMuted()) {
        ClearRing();
    }
}

bool AudioEngine::IsEffectivelyMuted() const {
    return userMuted_.load(std::memory_order_acquire) ||
           guardMuted_.load(std::memory_order_acquire);
}

double AudioEngine::GetBufferedMs() const {
    std::lock_guard<std::mutex> rlock(ringMutex_);
    double denom = static_cast<double>(sampleRate_) * static_cast<double>(channels_);
    if (denom <= 0.0) {
        return 0.0;
    }
    return (static_cast<double>(ringCount_) / denom) * 1000.0;
}

bool AudioEngine::StartCodecLocked(uint32_t sampleRate, uint16_t channels) {
    AMediaCodec* dec = AMediaCodec_createDecoderByType("audio/opus");
    if (dec == nullptr) {
        AUD_LOGE("AMediaCodec_createDecoderByType(audio/opus) failed");
        return false;
    }

    AMediaFormat* fmt = AMediaFormat_new();
    AMediaFormat_setString(fmt, AMEDIAFORMAT_KEY_MIME, "audio/opus");
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_SAMPLE_RATE, static_cast<int32_t>(sampleRate));
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_CHANNEL_COUNT, static_cast<int32_t>(channels));

    uint8_t opusHead[19];
    BuildOpusHead(opusHead, sampleRate, channels);
    int64_t codecDelayNs = 6500000LL;   // 312 samples @ 48 kHz
    int64_t seekPreRollNs = 80000000LL; // 80 ms

    AMediaFormat_setBuffer(fmt, "csd-0", opusHead, sizeof(opusHead));
    AMediaFormat_setBuffer(fmt, "csd-1", &codecDelayNs, sizeof(codecDelayNs));
    AMediaFormat_setBuffer(fmt, "csd-2", &seekPreRollNs, sizeof(seekPreRollNs));

    media_status_t st = AMediaCodec_configure(dec, fmt, nullptr, nullptr, 0);
    AMediaFormat_delete(fmt);
    if (st != AMEDIA_OK) {
        AUD_LOGE("AMediaCodec_configure(audio/opus) failed: %d", static_cast<int>(st));
        AMediaCodec_delete(dec);
        return false;
    }

    st = AMediaCodec_start(dec);
    if (st != AMEDIA_OK) {
        AUD_LOGE("AMediaCodec_start(audio/opus) failed: %d", static_cast<int>(st));
        AMediaCodec_delete(dec);
        return false;
    }

    codec_ = dec;
    return true;
}

bool AudioEngine::StartRendererLocked(uint32_t sampleRate, uint16_t channels) {
    auto openWithPerf = [&](aaudio_performance_mode_t perfMode) -> AAudioStream* {
        AAudioStreamBuilder* builder = nullptr;
        if (AAudio_createStreamBuilder(&builder) != AAUDIO_OK || builder == nullptr) {
            return nullptr;
        }
        AAudioStreamBuilder_setDirection(builder, AAUDIO_DIRECTION_OUTPUT);
        AAudioStreamBuilder_setSampleRate(builder, static_cast<int32_t>(sampleRate));
        AAudioStreamBuilder_setChannelCount(builder, static_cast<int32_t>(channels));
        AAudioStreamBuilder_setFormat(builder, AAUDIO_FORMAT_PCM_I16);
        AAudioStreamBuilder_setSharingMode(builder, AAUDIO_SHARING_MODE_SHARED);
        AAudioStreamBuilder_setPerformanceMode(builder, perfMode);
        AAudioStreamBuilder_setUsage(builder, AAUDIO_USAGE_GAME);
        AAudioStreamBuilder_setDataCallback(builder, &AudioEngine::OnAudioData, this);
        AAudioStreamBuilder_setErrorCallback(builder, &AudioEngine::OnAudioError, this);

        AAudioStream* stream = nullptr;
        aaudio_result_t res = AAudioStreamBuilder_openStream(builder, &stream);
        AAudioStreamBuilder_delete(builder);
        if (res != AAUDIO_OK || stream == nullptr) {
            return nullptr;
        }
        if (AAudioStream_requestStart(stream) != AAUDIO_OK) {
            AAudioStream_close(stream);
            return nullptr;
        }
        return stream;
    };

    AAudioStream* stream = openWithPerf(AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
    if (stream == nullptr) {
        AUD_LOGW("AAudio LOW_LATENCY unavailable, falling back to NONE");
        stream = openWithPerf(AAUDIO_PERFORMANCE_MODE_NONE);
    }
    if (stream == nullptr) {
        AUD_LOGE("Failed to open AAudio output stream");
        return false;
    }

    stream_ = stream;
    return true;
}

void AudioEngine::EnqueueOpusFrame(
    const uint8_t* data,
    size_t len,
    int64_t ptsUs,
    uint32_t sampleRate,
    uint16_t channels
) {
    if (data == nullptr || len == 0 || IsEffectivelyMuted()) {
        return;
    }

    uint32_t sr = sampleRate > 0 ? sampleRate : 48000;
    uint16_t ch = (channels == 1 || channels == 2) ? channels : 2;
    if (!running_.load(std::memory_order_acquire) || sr != sampleRate_ || ch != channels_) {
        if (!Start(sr, ch)) {
            return;
        }
    }

    {
        std::lock_guard<std::mutex> qlock(queueMutex_);
        while (pendingPackets_.size() >= kMaxPendingOpusPackets) {
            pendingPackets_.pop_front();
        }
        PendingOpusPacket pkt;
        pkt.data.assign(data, data + len);
        pkt.ptsUs = ptsUs;
        pendingPackets_.push_back(std::move(pkt));
    }
    queueCv_.notify_one();
}

void AudioEngine::DecodeLoop() {
    while (running_.load(std::memory_order_acquire)) {
        PendingOpusPacket pkt;
        bool hasPkt = false;
        {
            std::unique_lock<std::mutex> qlock(queueMutex_);
            queueCv_.wait_for(qlock, std::chrono::milliseconds(15), [&]() {
                return !running_.load(std::memory_order_acquire) || !pendingPackets_.empty();
            });
            if (!running_.load(std::memory_order_acquire)) {
                break;
            }
            if (!pendingPackets_.empty()) {
                pkt = std::move(pendingPackets_.front());
                pendingPackets_.pop_front();
                hasPkt = true;
            }
        }

        AMediaCodec* dec = codec_;
        if (dec == nullptr || !running_.load(std::memory_order_acquire)) {
            break;
        }

        if (hasPkt) {
            ssize_t inIdx = AMediaCodec_dequeueInputBuffer(dec, 5000);
            if (inIdx >= 0) {
                size_t cap = 0;
                uint8_t* dst = AMediaCodec_getInputBuffer(dec, static_cast<size_t>(inIdx), &cap);
                if (dst != nullptr && cap >= pkt.data.size()) {
                    std::memcpy(dst, pkt.data.data(), pkt.data.size());
                    AMediaCodec_queueInputBuffer(
                        dec,
                        static_cast<size_t>(inIdx),
                        0,
                        pkt.data.size(),
                        pkt.ptsUs,
                        0
                    );
                } else {
                    AMediaCodec_queueInputBuffer(dec, static_cast<size_t>(inIdx), 0, 0, pkt.ptsUs, 0);
                }
            }
        }

        // Drain all ready PCM output buffers
        for (int iter = 0; iter < 4 && running_.load(std::memory_order_acquire); ++iter) {
            AMediaCodecBufferInfo info{};
            ssize_t outIdx = AMediaCodec_dequeueOutputBuffer(dec, &info, 2000);
            if (outIdx >= 0) {
                size_t outSize = 0;
                uint8_t* outBuf = AMediaCodec_getOutputBuffer(dec, static_cast<size_t>(outIdx), &outSize);
                if (outBuf != nullptr && info.size > 0) {
                    size_t sampleCount = static_cast<size_t>(info.size) / sizeof(int16_t);
                    PushPcmToRing(reinterpret_cast<const int16_t*>(outBuf + info.offset), sampleCount);
                }
                AMediaCodec_releaseOutputBuffer(dec, static_cast<size_t>(outIdx), false);
            } else {
                break;
            }
        }
    }
}

void AudioEngine::PushPcmToRing(const int16_t* samples, size_t sampleCount) {
    if (samples == nullptr || sampleCount == 0 || IsEffectivelyMuted()) {
        return;
    }

    std::lock_guard<std::mutex> lock(ringMutex_);
    if (ringCapacity_ == 0) {
        return;
    }

    if (ringCount_ + sampleCount > maxBufferedSamples_ && ringCount_ > targetBufferedSamples_) {
        size_t drop = std::min(ringCount_ - targetBufferedSamples_, ringCount_);
        drop -= (drop % channels_);
        ringRead_ = (ringRead_ + drop) % ringCapacity_;
        ringCount_ -= drop;
    }

    size_t writable = std::min(sampleCount, ringCapacity_ - ringCount_);
    for (size_t i = 0; i < writable; ++i) {
        ringBuffer_[ringWrite_] = samples[i];
        ringWrite_ = (ringWrite_ + 1) % ringCapacity_;
    }
    ringCount_ += writable;
}

size_t AudioEngine::PopPcmFromRing(int16_t* outSamples, size_t sampleCount) {
    std::lock_guard<std::mutex> lock(ringMutex_);
    if (ringCapacity_ == 0 || IsEffectivelyMuted()) {
        return 0;
    }

    if (priming_) {
        if (ringCount_ < primingThresholdSamples_) {
            return 0;
        }
        priming_ = false;
        fadeInRemainingFrames_ = kFadeInFrames;
    }

    size_t toRead = std::min(sampleCount, ringCount_);
    toRead -= (toRead % channels_);
    for (size_t i = 0; i < toRead; ++i) {
        int16_t s = ringBuffer_[ringRead_];
        ringRead_ = (ringRead_ + 1) % ringCapacity_;
        if (fadeInRemainingFrames_ > 0) {
            int32_t frameIdx = static_cast<int32_t>(i / channels_);
            int32_t progress = kFadeInFrames - fadeInRemainingFrames_ + frameIdx;
            if (progress < kFadeInFrames) {
                float gain = static_cast<float>(progress) / static_cast<float>(kFadeInFrames);
                s = static_cast<int16_t>(static_cast<float>(s) * gain);
            }
        }
        outSamples[i] = s;
    }
    ringCount_ -= toRead;

    if (fadeInRemainingFrames_ > 0) {
        int32_t consumedFrames = static_cast<int32_t>(toRead / channels_);
        fadeInRemainingFrames_ = std::max(0, fadeInRemainingFrames_ - consumedFrames);
    }

    if (toRead < sampleCount) {
        priming_ = true;
    }
    return toRead;
}

void AudioEngine::ClearRing() {
    std::lock_guard<std::mutex> lock(ringMutex_);
    ringRead_ = 0;
    ringWrite_ = 0;
    ringCount_ = 0;
    priming_ = true;
    fadeInRemainingFrames_ = kFadeInFrames;
}

aaudio_data_callback_result_t AudioEngine::OnAudioData(
    AAudioStream* stream,
    void* userData,
    void* audioData,
    int32_t numFrames
) {
    (void)stream;
    if (audioData == nullptr || numFrames <= 0) {
        return AAUDIO_CALLBACK_RESULT_CONTINUE;
    }
    auto* self = reinterpret_cast<AudioEngine*>(userData);
    if (self == nullptr) {
        return AAUDIO_CALLBACK_RESULT_STOP;
    }
    auto* out = reinterpret_cast<int16_t*>(audioData);
    size_t requestedSamples = static_cast<size_t>(numFrames) * self->channels_;
    size_t got = self->PopPcmFromRing(out, requestedSamples);
    if (got < requestedSamples) {
        std::memset(out + got, 0, (requestedSamples - got) * sizeof(int16_t));
    }
    return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

void AudioEngine::OnAudioError(AAudioStream* stream, void* userData, aaudio_result_t error) {
    (void)stream;
    (void)userData;
    AUD_LOGE("AAudioStream error: %d (%s)", error, AAudio_convertResultToText(error));
}

} // namespace xboxpad
