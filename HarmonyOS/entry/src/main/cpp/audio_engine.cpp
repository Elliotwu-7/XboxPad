#include "audio_engine.h"

#include <algorithm>
#include <cstring>

#include <hilog/log.h>
#include <multimedia/player_framework/native_avformat.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3211
#define LOG_TAG "XboxPadAudio"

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
    // RFC 7845 Opus Identification Header (19 bytes)
    std::memset(out, 0, 19);
    std::memcpy(out, "OpusHead", 8);
    out[8] = 1;                                    // Version = 1
    out[9] = static_cast<uint8_t>(channels > 0 ? channels : 2);
    // Pre-skip = 312 samples (little-endian)
    out[10] = static_cast<uint8_t>(312 & 0xFF);
    out[11] = static_cast<uint8_t>((312 >> 8) & 0xFF);
    // Input sample rate (little-endian)
    uint32_t sr = sampleRate > 0 ? sampleRate : 48000;
    out[12] = static_cast<uint8_t>(sr & 0xFF);
    out[13] = static_cast<uint8_t>((sr >> 8) & 0xFF);
    out[14] = static_cast<uint8_t>((sr >> 16) & 0xFF);
    out[15] = static_cast<uint8_t>((sr >> 24) & 0xFF);
    // Output gain = 0 (out[16..17]), channel mapping family = 0 (out[18])
}

bool AudioEngine::Start(uint32_t sampleRate, uint16_t channels) {
    std::lock_guard<std::mutex> lock(codecMutex_);
    StopLocked();

    uint32_t sr = sampleRate > 0 ? sampleRate : 48000;
    uint16_t ch = (channels == 1 || channels == 2) ? channels : 2;
    sampleRate_ = sr;
    channels_ = ch;

    {
        std::lock_guard<std::mutex> rlock(ringMutex_);
        // 500ms ring capacity in int16 samples
        ringCapacity_ = std::max<size_t>(static_cast<size_t>(sr) * ch / 2, 16384);
        ringBuffer_.assign(ringCapacity_, 0);
        ringRead_ = 0;
        ringWrite_ = 0;
        ringCount_ = 0;
        priming_ = true;
        primingThresholdSamples_ = static_cast<size_t>(sr) * ch * 32 / 1000; // 32ms cushion
        targetBufferedSamples_ = static_cast<size_t>(sr) * ch * 40 / 1000;   // 40ms steady target
        maxBufferedSamples_ = static_cast<size_t>(sr) * ch * 95 / 1000;      // 95ms low-latency ceiling
        fadeInRemainingFrames_ = kFadeInFrames;
    }

    if (!StartCodecLocked(sr, ch)) {
        StopLocked();
        return false;
    }
    if (!StartRendererLocked(sr, ch)) {
        StopLocked();
        return false;
    }

    running_ = true;
    OH_LOG_INFO(LOG_APP, "AudioEngine started (Opus -> OHAudio S16LE %{public}uHz %{public}uch)", sr, ch);
    return true;
}

void AudioEngine::Stop() {
    std::lock_guard<std::mutex> lock(codecMutex_);
    StopLocked();
}

void AudioEngine::SetMuted(bool muted) {
    muted_.store(muted, std::memory_order_release);
    if (muted) {
        ClearRing();
    }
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
    OH_AVCodec* codec = OH_AudioCodec_CreateByMime(OH_AVCODEC_MIMETYPE_AUDIO_OPUS, false);
    if (codec == nullptr) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioCodec_CreateByMime(audio/opus) failed");
        return false;
    }

    OH_AVCodecCallback cb{};
    cb.onError = &AudioEngine::OnCodecError;
    cb.onStreamChanged = &AudioEngine::OnCodecStreamChanged;
    cb.onNeedInputBuffer = &AudioEngine::OnCodecNeedInputBuffer;
    cb.onNewOutputBuffer = &AudioEngine::OnCodecNewOutputBuffer;

    int32_t ret = OH_AudioCodec_RegisterCallback(codec, cb, this);
    if (ret != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioCodec_RegisterCallback failed: %{public}d", ret);
        OH_AudioCodec_Destroy(codec);
        return false;
    }

    OH_AVFormat* format = OH_AVFormat_Create();
    if (format == nullptr) {
        OH_AudioCodec_Destroy(codec);
        return false;
    }

    uint8_t opusHead[19];
    BuildOpusHead(opusHead, sampleRate, channels);

    OH_AVFormat_SetIntValue(format, OH_MD_KEY_AUD_SAMPLE_RATE, static_cast<int32_t>(sampleRate));
    OH_AVFormat_SetIntValue(format, OH_MD_KEY_AUD_CHANNEL_COUNT, static_cast<int32_t>(channels));
    OH_AVFormat_SetIntValue(format, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, OH_BitsPerSample::SAMPLE_S16LE);
    OH_AVFormat_SetBuffer(format, OH_MD_KEY_CODEC_CONFIG, opusHead, sizeof(opusHead));

    ret = OH_AudioCodec_Configure(codec, format);
    OH_AVFormat_Destroy(format);
    if (ret != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioCodec_Configure(opus) failed: %{public}d", ret);
        OH_AudioCodec_Destroy(codec);
        return false;
    }

    ret = OH_AudioCodec_Prepare(codec);
    if (ret != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioCodec_Prepare failed: %{public}d", ret);
        OH_AudioCodec_Destroy(codec);
        return false;
    }

    ret = OH_AudioCodec_Start(codec);
    if (ret != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioCodec_Start failed: %{public}d", ret);
        OH_AudioCodec_Destroy(codec);
        return false;
    }

    audioDecoder_ = codec;
    return true;
}

bool AudioEngine::StartRendererLocked(uint32_t sampleRate, uint16_t channels) {
    auto createWithLatency = [&](OH_AudioStream_LatencyMode latencyMode) -> OH_AudioRenderer* {
        OH_AudioStreamBuilder* builder = nullptr;
        if (OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_RENDERER) != AUDIOSTREAM_SUCCESS ||
            builder == nullptr) {
            return nullptr;
        }
        OH_AudioStreamBuilder_SetSamplingRate(builder, static_cast<int32_t>(sampleRate));
        OH_AudioStreamBuilder_SetChannelCount(builder, static_cast<int32_t>(channels));
        OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_S16LE);
        OH_AudioStreamBuilder_SetEncodingType(builder, AUDIOSTREAM_ENCODING_TYPE_RAW);
        OH_AudioStreamBuilder_SetRendererInfo(builder, AUDIOSTREAM_USAGE_GAME);
        OH_AudioStreamBuilder_SetLatencyMode(builder, latencyMode);

        OH_AudioRenderer_Callbacks callbacks{};
        std::memset(&callbacks, 0, sizeof(callbacks));
        callbacks.OH_AudioRenderer_OnWriteData = &AudioEngine::OnRendererWriteData;
        callbacks.OH_AudioRenderer_OnError = &AudioEngine::OnRendererError;
        OH_AudioStreamBuilder_SetRendererCallback(builder, callbacks, this);

        OH_AudioRenderer* renderer = nullptr;
        OH_AudioStream_Result res = OH_AudioStreamBuilder_GenerateRenderer(builder, &renderer);
        OH_AudioStreamBuilder_Destroy(builder);
        if (res != AUDIOSTREAM_SUCCESS || renderer == nullptr) {
            return nullptr;
        }
        if (OH_AudioRenderer_Start(renderer) != AUDIOSTREAM_SUCCESS) {
            OH_AudioRenderer_Release(renderer);
            return nullptr;
        }
        return renderer;
    };

    // Prefer FAST low-latency hardware audio path, fall back cleanly to NORMAL if busy.
    OH_AudioRenderer* renderer = createWithLatency(AUDIOSTREAM_LATENCY_MODE_FAST);
    if (renderer == nullptr) {
        OH_LOG_WARN(LOG_APP, "OHAudio FAST path unavailable, falling back to NORMAL latency mode");
        renderer = createWithLatency(AUDIOSTREAM_LATENCY_MODE_NORMAL);
    }
    if (renderer == nullptr) {
        OH_LOG_ERROR(LOG_APP, "Failed to initialize OHAudio renderer");
        return false;
    }

    audioRenderer_ = renderer;
    return true;
}

void AudioEngine::StopLocked() {
    running_ = false;
    pendingPackets_.clear();
    availableInputs_.clear();

    if (audioRenderer_ != nullptr) {
        OH_AudioRenderer_Stop(audioRenderer_);
        OH_AudioRenderer_Release(audioRenderer_);
        audioRenderer_ = nullptr;
    }

    if (audioDecoder_ != nullptr) {
        OH_AVCodec* dec = audioDecoder_;
        audioDecoder_ = nullptr;
        OH_AudioCodec_Stop(dec);
        OH_AudioCodec_Destroy(dec);
    }

    ClearRing();
}

void AudioEngine::EnqueueOpusFrame(
    const uint8_t* data,
    size_t len,
    int64_t ptsUs,
    uint32_t sampleRate,
    uint16_t channels
) {
    if (data == nullptr || len == 0) {
        return;
    }
    if (muted_.load(std::memory_order_acquire)) {
        return;
    }

    std::lock_guard<std::mutex> lock(codecMutex_);
    uint32_t sr = sampleRate > 0 ? sampleRate : 48000;
    uint16_t ch = (channels == 1 || channels == 2) ? channels : 2;
    if (!running_ || audioDecoder_ == nullptr || sr != sampleRate_ || ch != channels_) {
        StopLocked();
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
        if (!StartCodecLocked(sr, ch) || !StartRendererLocked(sr, ch)) {
            StopLocked();
            return;
        }
        running_ = true;
    }

    while (pendingPackets_.size() >= kMaxPendingOpusPackets) {
        pendingPackets_.pop_front();
    }

    PendingOpusPacket pkt;
    pkt.data.assign(data, data + len);
    pkt.ptsUs = ptsUs;
    pendingPackets_.push_back(std::move(pkt));
    DrainInputLocked();
}

void AudioEngine::DrainInputLocked() {
    if (!running_ || audioDecoder_ == nullptr) {
        return;
    }

    while (!availableInputs_.empty() && !pendingPackets_.empty()) {
        AvailableInput slot = availableInputs_.front();
        PendingOpusPacket pkt = std::move(pendingPackets_.front());
        availableInputs_.pop_front();
        pendingPackets_.pop_front();

        if (slot.buffer == nullptr) {
            continue;
        }

        uint8_t* dst = OH_AVBuffer_GetAddr(slot.buffer);
        int32_t capacity = OH_AVBuffer_GetCapacity(slot.buffer);
        if (dst == nullptr || capacity <= 0 || static_cast<size_t>(capacity) < pkt.data.size()) {
            availableInputs_.push_front(slot);
            continue;
        }

        std::memcpy(dst, pkt.data.data(), pkt.data.size());

        OH_AVCodecBufferAttr attr{};
        attr.offset = 0;
        attr.size = static_cast<int32_t>(pkt.data.size());
        attr.pts = pkt.ptsUs;
        attr.flags = AVCODEC_BUFFER_FLAGS_NONE;

        if (OH_AVBuffer_SetBufferAttr(slot.buffer, &attr) != AV_ERR_OK) {
            availableInputs_.push_front(slot);
            continue;
        }

        if (OH_AudioCodec_PushInputBuffer(audioDecoder_, slot.index) != AV_ERR_OK) {
            OH_LOG_WARN(LOG_APP, "OH_AudioCodec_PushInputBuffer failed");
            break;
        }
    }
}

void AudioEngine::PushPcmToRing(const int16_t* samples, size_t sampleCount) {
    if (samples == nullptr || sampleCount == 0 || muted_.load(std::memory_order_acquire)) {
        return;
    }

    std::lock_guard<std::mutex> lock(ringMutex_);
    if (ringCapacity_ == 0) {
        return;
    }

    // If audio lags past low-latency ceiling, trim excess oldest samples to stay lip-synced.
    if (ringCount_ + sampleCount > maxBufferedSamples_ && ringCount_ > targetBufferedSamples_) {
        size_t drop = std::min(ringCount_ - targetBufferedSamples_, ringCount_);
        // Keep channel alignment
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
    if (ringCapacity_ == 0 || muted_.load(std::memory_order_acquire)) {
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

void AudioEngine::OnCodecError(OH_AVCodec* codec, int32_t errorCode, void* userData) {
    (void)codec;
    (void)userData;
    OH_LOG_ERROR(LOG_APP, "OH_AudioCodec(opus) error: %{public}d", errorCode);
}

void AudioEngine::OnCodecStreamChanged(OH_AVCodec* codec, OH_AVFormat* format, void* userData) {
    (void)codec;
    (void)format;
    (void)userData;
}

void AudioEngine::OnCodecNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData) {
    if (userData != nullptr) {
        reinterpret_cast<AudioEngine*>(userData)->HandleNeedInputBuffer(codec, index, buffer);
    }
}

void AudioEngine::OnCodecNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData) {
    if (userData != nullptr) {
        reinterpret_cast<AudioEngine*>(userData)->HandleNewOutputBuffer(codec, index, buffer);
    }
}

int32_t AudioEngine::OnRendererWriteData(OH_AudioRenderer* renderer, void* userData, void* buffer, int32_t length) {
    (void)renderer;
    if (userData != nullptr) {
        return reinterpret_cast<AudioEngine*>(userData)->HandleRendererWriteData(buffer, length);
    }
    if (buffer != nullptr && length > 0) {
        std::memset(buffer, 0, static_cast<size_t>(length));
    }
    return 0;
}

int32_t AudioEngine::OnRendererError(OH_AudioRenderer* renderer, void* userData, OH_AudioStream_Result error) {
    (void)renderer;
    (void)userData;
    OH_LOG_ERROR(LOG_APP, "OHAudioRenderer error: %{public}d", static_cast<int32_t>(error));
    return 0;
}

void AudioEngine::HandleNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer) {
    std::lock_guard<std::mutex> lock(codecMutex_);
    if (codec != audioDecoder_ || !running_) {
        return;
    }
    availableInputs_.push_back({index, buffer});
    DrainInputLocked();
}

void AudioEngine::HandleNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer) {
    if (buffer != nullptr) {
        OH_AVCodecBufferAttr attr{};
        if (OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK && attr.size > 0) {
            uint8_t* addr = OH_AVBuffer_GetAddr(buffer);
            if (addr != nullptr) {
                size_t sampleCount = static_cast<size_t>(attr.size) / sizeof(int16_t);
                PushPcmToRing(reinterpret_cast<const int16_t*>(addr + attr.offset), sampleCount);
            }
        }
    }

    std::lock_guard<std::mutex> lock(codecMutex_);
    if (codec == audioDecoder_ && audioDecoder_ != nullptr) {
        OH_AudioCodec_FreeOutputBuffer(audioDecoder_, index);
    }
}

int32_t AudioEngine::HandleRendererWriteData(void* buffer, int32_t length) {
    if (buffer == nullptr || length <= 0) {
        return 0;
    }
    auto* out = reinterpret_cast<int16_t*>(buffer);
    size_t requestedSamples = static_cast<size_t>(length) / sizeof(int16_t);
    size_t got = PopPcmFromRing(out, requestedSamples);
    if (got < requestedSamples) {
        std::memset(out + got, 0, (requestedSamples - got) * sizeof(int16_t));
    }
    return 0;
}

} // namespace xboxpad
