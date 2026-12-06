#include "ClientAudioPlayer.h"
#include "AudioPlayoutPolicy.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>

namespace osmium
{
    namespace
    {
        constexpr int kDefaultSampleRate = 48000;
        constexpr int kDefaultChannels = 2;
        constexpr int kDefaultFrameSamples = 960;
        constexpr int kFadeInSamples = 240;

        inline int32_t SeqDiff(uint32_t a, uint32_t b)
        {
            return static_cast<int32_t>(a - b);
        }
    }

    ClientAudioPlayer::~ClientAudioPlayer()
    {
        Shutdown();
    }

    bool ClientAudioPlayer::Initialize()
    {
        std::lock_guard<std::mutex> lock(m_LifecycleMutex);
        if (m_Initialized.load(std::memory_order_acquire))
        {
            return true;
        }

        if (!SDL_WasInit(SDL_INIT_AUDIO))
        {
            if (!SDL_InitSubSystem(SDL_INIT_AUDIO))
            {
                OSM_LOG_WARN("SDL_InitSubSystem(AUDIO) failed: %s", SDL_GetError());
                return false;
            }
        }

        int err = OPUS_OK;
        m_Opus = opus_decoder_create(kDefaultSampleRate, kDefaultChannels, &err);
        if (!m_Opus || err != OPUS_OK)
        {
            OSM_LOG_ERROR("opus_decoder_create failed: %d", err);
            return false;
        }

        SDL_AudioSpec spec{};
        spec.format = SDL_AUDIO_F32;
        spec.channels = kDefaultChannels;
        spec.freq = kDefaultSampleRate;
        m_AudioStream = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, nullptr, nullptr);
        if (!m_AudioStream)
        {
            OSM_LOG_WARN("SDL_OpenAudioDeviceStream failed: %s", SDL_GetError());
            opus_decoder_destroy(m_Opus);
            m_Opus = nullptr;
            return false;
        }

        SDL_ResumeAudioStreamDevice(m_AudioStream);
        SDL_SetAudioStreamFrequencyRatio(m_AudioStream, 1.0f);
        SDL_AudioSpec deviceSpec{};
        int deviceFrames = 0;
        if (SDL_GetAudioDeviceFormat(SDL_GetAudioStreamDevice(m_AudioStream), &deviceSpec, &deviceFrames) &&
            deviceSpec.freq > 0 && deviceFrames > 0)
        {
            m_DeviceLatencyUs = std::clamp<int64_t>(deviceFrames * 1'000'000LL / deviceSpec.freq, 4'000, 100'000);
        }
        m_SampleRate = kDefaultSampleRate;
        m_Channels = kDefaultChannels;
        m_PendingClear.store(false, std::memory_order_relaxed);
        m_PcmBuf.resize(5760 * 2);

        {
            std::lock_guard<std::mutex> ql(m_QueueMutex);
            m_JitterMap.clear();
            m_HasExpectedSeq = false;
            m_ExpectedSeq = 0;
            m_Priming = true;
            m_FirstArrivalUs = 0;
            m_LastFramePopUs = 0;
            m_ConsecutivePlc = 0;
            m_EmptyBridgePlc = 0;
            m_NeedFadeIn = true;
            m_HasLastArrival = false;
            m_LastCaptureUs = 0;
            m_JitterUs = 6000.0;
            m_PeakExcursionUs = 10000.0;
            m_AdaptiveMinQueuedUs.store(36000, std::memory_order_relaxed);
            m_StatsExpected = 0;
            m_StatsLost = 0;
            m_StatsWindowStartMs = NowMillis();
        }
        {
            std::lock_guard<std::mutex> sl(m_SyncMutex);
            m_HasClockOffset = false;
            m_ClockOffsetUs = 0;
            m_BestClockRttUs = UINT32_MAX;
            m_LastBestRttResetUs = 0;
            m_HasVideoOffset = false;
            m_VideoPresentOffsetUs = 0;
            m_VideoPipelineUs = 25000;
            m_LastVideoRenderUs = 0;
            m_CurrentFreqRatio = 1.0f;
        }

        m_StopFlag.store(false, std::memory_order_release);
        m_Initialized.store(true, std::memory_order_release);
        m_WorkerThread = std::thread(&ClientAudioPlayer::WorkerLoop, this);
        return true;
    }

    void ClientAudioPlayer::Shutdown()
    {
        std::lock_guard<std::mutex> lock(m_LifecycleMutex);
        m_Initialized.store(false, std::memory_order_release);
        m_StopFlag.store(true, std::memory_order_release);
        m_QueueCv.notify_all();

        if (m_WorkerThread.joinable())
        {
            m_WorkerThread.join();
        }

        {
            std::lock_guard<std::mutex> ql(m_QueueMutex);
            m_JitterMap.clear();
        }

        if (m_AudioStream)
        {
            SDL_DestroyAudioStream(m_AudioStream);
            m_AudioStream = nullptr;
        }
        if (m_Opus)
        {
            opus_decoder_destroy(m_Opus);
            m_Opus = nullptr;
        }
    }

    void ClientAudioPlayer::ApplyOutputGain(float* samples, int count)
    {
        const float gain = m_OutputGain.load(std::memory_order_relaxed);
        if (gain >= 0.999f) return;
        for (int i = 0; i < count; ++i)
        {
            samples[i] *= gain;
        }
    }

    void ClientAudioPlayer::SetOutputVolume(float gain)
    {
        if (!std::isfinite(gain)) gain = 1.0f;
        m_OutputGain.store(std::clamp(gain, 0.0f, 1.0f), std::memory_order_relaxed);
    }

    void ClientAudioPlayer::SetMuted(bool muted)
    {
        m_Muted.store(muted, std::memory_order_release);
        if (muted)
        {
            m_PendingClear.store(true, std::memory_order_release);
            {
                std::lock_guard<std::mutex> ql(m_QueueMutex);
                m_JitterMap.clear();
                m_HasExpectedSeq = false;
                m_Priming = true;
                m_NeedFadeIn = true;
            }
            m_QueueCv.notify_one();
        }
    }

    void ClientAudioPlayer::NotifyVideoFrameRendered(uint64_t hostCaptureTimeUs, uint64_t clientRenderTimeUs)
    {
        if (hostCaptureTimeUs == 0 || clientRenderTimeUs == 0) return;
        const int64_t sampleOffset = static_cast<int64_t>(clientRenderTimeUs) - static_cast<int64_t>(hostCaptureTimeUs);

        std::lock_guard<std::mutex> sl(m_SyncMutex);
        m_VideoPresentOffsetUs = audio::TrackVideoOffset(m_VideoPresentOffsetUs, sampleOffset, m_HasVideoOffset);
        m_HasVideoOffset = true;
        m_LastVideoRenderUs = clientRenderTimeUs;
        if (m_HasClockOffset)
        {
            const int64_t pipe = m_VideoPresentOffsetUs - m_ClockOffsetUs;
            if (pipe >= 4000LL && pipe <= 300000LL)
            {
                m_VideoPipelineUs = static_cast<int64_t>(
                    static_cast<double>(m_VideoPipelineUs) * 0.90 + static_cast<double>(pipe) * 0.10);
            }
        }
    }

    void ClientAudioPlayer::RecordClockOffset(int64_t clockOffsetUs, uint32_t rttUs)
    {
        const uint64_t nowUs = NowMicros();
        std::lock_guard<std::mutex> sl(m_SyncMutex);

        if (!m_HasClockOffset || nowUs - m_LastBestRttResetUs > 15000000ULL)
        {
            m_BestClockRttUs = rttUs;
            m_LastBestRttResetUs = nowUs;
            if (!m_HasClockOffset || std::llabs(clockOffsetUs - m_ClockOffsetUs) > 500000LL)
            {
                m_ClockOffsetUs = clockOffsetUs;
                m_HasClockOffset = true;
            }
            else
            {
                m_ClockOffsetUs = static_cast<int64_t>(
                    static_cast<double>(m_ClockOffsetUs) * 0.75 + static_cast<double>(clockOffsetUs) * 0.25);
            }
            return;
        }

        if (rttUs <= m_BestClockRttUs + 3000U)
        {
            if (rttUs < m_BestClockRttUs) m_BestClockRttUs = rttUs;
            m_ClockOffsetUs = static_cast<int64_t>(
                static_cast<double>(m_ClockOffsetUs) * 0.85 + static_cast<double>(clockOffsetUs) * 0.15);
        }
    }

    void ClientAudioPlayer::GetAudioTelemetry(uint16_t& outLossPermille, uint16_t& outJitterMs,
                                              uint16_t& outBufferMs) const
    {
        outLossPermille = m_TelemetryLossPermille.load(std::memory_order_relaxed);
        outJitterMs = m_TelemetryJitterMs.load(std::memory_order_relaxed);
        outBufferMs = m_TelemetryBufferMs.load(std::memory_order_relaxed);
    }

    void ClientAudioPlayer::PushOpusFrame(
        const uint8_t* data,
        int len,
        int sampleRate,
        int channels,
        int sampleCount,
        uint32_t sequence,
        uint64_t captureTimeUs,
        uint8_t flags,
        const uint8_t* redundantData,
        int redundantLen)
    {
        if (!m_Initialized.load(std::memory_order_acquire) || !data || len <= 0 || len > 4096) return;
        if (m_Muted.load(std::memory_order_acquire)) return;

        const uint64_t nowUs = NowMicros();
        {
            std::lock_guard<std::mutex> sl(m_SyncMutex);
            if (audio::Expired(captureTimeUs, nowUs, m_LastVideoRenderUs, m_VideoPresentOffsetUs,
                m_AdaptiveMinQueuedUs.load(std::memory_order_relaxed))) return;
        }
        const int sr = sampleRate > 0 ? sampleRate : kDefaultSampleRate;
        const int ch = (channels == 1 || channels == 2) ? channels : kDefaultChannels;
        const int sc = sampleCount > 0 ? sampleCount : kDefaultFrameSamples;

        {
            std::lock_guard<std::mutex> ql(m_QueueMutex);
            const bool isStreamStart = (flags & proto::kAudioFlagStreamStart) != 0;
            if (m_HasExpectedSeq && SeqDiff(sequence, m_ExpectedSeq) < 0 &&
                (!isStreamStart || captureTimeUs <= m_LastCaptureUs)) return;
            if (m_JitterMap.find(sequence) != m_JitterMap.end()) return;
            if (m_HasLastArrival && captureTimeUs > m_LastCaptureUs && (flags & proto::kAudioFlagStreamStart) == 0)
            {
                const int64_t dArrival = static_cast<int64_t>(nowUs - m_LastArrivalUs);
                const int64_t dCapture = static_cast<int64_t>(captureTimeUs - m_LastCaptureUs);
                if (dCapture > 0 && dCapture < 250000LL)
                {
                    const int64_t lateUs = dArrival - dCapture;
                    const double err = std::fabs(static_cast<double>(lateUs));
                    m_JitterUs += (std::min(err, 150000.0) - m_JitterUs) / 16.0;
                    if (lateUs > 0)
                    {
                        const double clampedLate = std::min(static_cast<double>(lateUs), 90000.0);
                        if (clampedLate > m_PeakExcursionUs)
                        {
                            m_PeakExcursionUs = m_PeakExcursionUs * 0.35 + clampedLate * 0.65;
                        }
                        else
                        {
                            m_PeakExcursionUs *= 0.985;
                        }
                    }
                    else
                    {
                        m_PeakExcursionUs *= 0.985;
                    }
                    m_AdaptiveMinQueuedUs.store(
                        static_cast<int64_t>(ComputeMinSafeQueuedMsLocked()) * 1000LL,
                        std::memory_order_relaxed);
                    m_TelemetryJitterMs.store(
                        static_cast<uint16_t>(std::clamp(m_JitterUs / 1000.0, 0.0, 500.0)),
                        std::memory_order_relaxed);
                }
            }
            if (captureTimeUs > m_LastCaptureUs)
            {
                m_HasLastArrival = true;
                m_LastArrivalUs = nowUs;
                m_LastCaptureUs = captureTimeUs;
            }

            if (isStreamStart)
            {
                m_JitterMap.clear();
                m_ExpectedSeq = sequence;
                m_HasExpectedSeq = true;
                m_Priming = true;
                m_FirstArrivalUs = nowUs;
                m_PendingClear.store(true, std::memory_order_release);
            }
            else if (!m_HasExpectedSeq)
            {
                m_ExpectedSeq = sequence;
                m_HasExpectedSeq = true;
                m_Priming = true;
                m_FirstArrivalUs = nowUs;
            }


            if (redundantData && redundantLen > 0 && redundantLen <= 4096 && sequence > 1 && !isStreamStart)
            {
                const uint32_t prevSeq = sequence - 1;
                if (SeqDiff(prevSeq, m_ExpectedSeq) >= 0 && m_JitterMap.find(prevSeq) == m_JitterMap.end())
                {
                    JitterSlot prevSlot;
                    prevSlot.sequence = prevSeq;
                    const auto durationUs = audio::FrameDurationUs(sc, sr);
                    prevSlot.captureTimeUs = captureTimeUs > durationUs ? captureTimeUs - durationUs : captureTimeUs;
                    prevSlot.arrivalUs = nowUs;
                    prevSlot.sampleRate = sr;
                    prevSlot.channels = ch;
                    prevSlot.sampleCount = sc;
                    prevSlot.flags = 0;
                    prevSlot.data.assign(redundantData, redundantData + redundantLen);
                    m_JitterMap.emplace(prevSeq, std::move(prevSlot));
                }
            }


            if (SeqDiff(sequence, m_ExpectedSeq) >= 0 && m_JitterMap.find(sequence) == m_JitterMap.end())
            {
                JitterSlot slot;
                slot.sequence = sequence;
                slot.captureTimeUs = captureTimeUs;
                slot.arrivalUs = nowUs;
                slot.sampleRate = sr;
                slot.channels = ch;
                slot.sampleCount = sc;
                slot.flags = flags;
                slot.data.assign(data, data + len);
                m_JitterMap.emplace(sequence, std::move(slot));
            }


            if (audio::TrimBacklog(m_JitterMap, m_LastCaptureUs, ComputeMinSafeQueuedMsLocked(), m_ExpectedSeq))
            {
                m_PendingClear.store(true, std::memory_order_release);
            }
        }
        m_QueueCv.notify_one();
    }

    void ClientAudioPlayer::ApplyFadeIn(float* pcm, int sampleCount, int channels)
    {
        const int ramp = std::min(sampleCount, kFadeInSamples);
        for (int i = 0; i < ramp; ++i)
        {
            const float g = static_cast<float>(i) / static_cast<float>(ramp);
            for (int c = 0; c < channels; ++c)
            {
                pcm[i * channels + c] *= g;
            }
        }
    }

    void ClientAudioPlayer::ApplySoftLimiter(float* pcm, int totalFloats)
    {
        for (int i = 0; i < totalFloats; ++i)
        {
            const float x = pcm[i];
            const float ax = std::fabs(x);
            if (ax > 0.94f)
            {
                const float ex = ax - 0.94f;
                const float y = 0.94f + 0.055f * std::tanh(ex / 0.055f);
                pcm[i] = (x < 0.0f) ? -y : y;
            }
        }
    }

    int ClientAudioPlayer::ComputeMinSafeQueuedMsLocked() const
    {
        return audio::TargetBufferMs(m_JitterUs, m_PeakExcursionUs);
    }

    int ClientAudioPlayer::ComputeTargetPrimeMsLocked() const
    {
        return ComputeMinSafeQueuedMsLocked();
    }

    int ClientAudioPlayer::ComputeMaxFeedQueuedMsLocked() const
    {
        return ComputeMinSafeQueuedMsLocked() + 20;
    }

    int ClientAudioPlayer::QueuedAudioMs(int bytes) const
    {
        return static_cast<int>(std::max(0, bytes) * 1'000LL / (m_SampleRate * m_Channels * sizeof(float)));
    }

    void ClientAudioPlayer::UpdateAvSyncRatio(uint64_t audioCaptureTimeUs, int queuedBytes)
    {
        if (!m_AudioStream) return;
        const auto nowUs = NowMicros();
        const int64_t bufferedUs = QueuedAudioMs(queuedBytes) * 1000LL;
        int64_t targetOffsetUs = 0;
        bool haveSyncRef = false;
        {
            std::lock_guard<std::mutex> sl(m_SyncMutex);
            if (audioCaptureTimeUs && m_HasVideoOffset && nowUs - m_LastVideoRenderUs < 2'500'000)
            {
                targetOffsetUs = m_VideoPresentOffsetUs;
                haveSyncRef = true;
            }
            else if (audioCaptureTimeUs && m_HasClockOffset && m_HasVideoOffset)
            {
                targetOffsetUs = m_ClockOffsetUs + m_VideoPipelineUs;
                haveSyncRef = true;
            }
        }
        const int64_t mismatchUs = static_cast<int64_t>(nowUs) + bufferedUs + m_DeviceLatencyUs -
            static_cast<int64_t>(audioCaptureTimeUs) - targetOffsetUs;
        const auto targetUs = m_AdaptiveMinQueuedUs.load(std::memory_order_relaxed);
        const float rate = static_cast<float>(audio::PlaybackRate(bufferedUs, targetUs, haveSyncRef, mismatchUs));
        const float smoothed = m_CurrentFreqRatio + (rate - m_CurrentFreqRatio) * 0.20f;
        if (std::fabs(smoothed - m_CurrentFreqRatio) >= 0.0004f)
        {
            m_CurrentFreqRatio = smoothed;
            SDL_SetAudioStreamFrequencyRatio(m_AudioStream, m_CurrentFreqRatio);
        }
    }

    void ClientAudioPlayer::DecodeAndQueueSlot(const JitterSlot& slot)
    {
        if (!m_AudioStream || !m_Opus || slot.data.empty() || m_Muted.load(std::memory_order_acquire)) return;

        if (slot.sampleRate != m_SampleRate || slot.channels != m_Channels)
        {
            opus_decoder_destroy(m_Opus);
            int err = OPUS_OK;
            m_Opus = opus_decoder_create(slot.sampleRate, slot.channels, &err);
            if (!m_Opus || err != OPUS_OK)
            {
                m_Opus = nullptr;
                return;
            }
            m_SampleRate = slot.sampleRate;
            m_Channels = slot.channels;
            SDL_AudioSpec srcSpec{SDL_AUDIO_F32, slot.channels, slot.sampleRate};
            SDL_AudioSpec dstSpec{SDL_AUDIO_F32, kDefaultChannels, kDefaultSampleRate};
            SDL_SetAudioStreamFormat(m_AudioStream, &srcSpec, &dstSpec);
        }

        const int maxSamples = std::max(slot.sampleCount, 1920);
        if (static_cast<int>(m_PcmBuf.size()) < maxSamples * m_Channels)
        {
            m_PcmBuf.resize(static_cast<size_t>(maxSamples) * m_Channels);
        }

        int queued = SDL_GetAudioStreamQueued(m_AudioStream);
        const auto nowUs = NowMicros();
        const auto targetUs = m_AdaptiveMinQueuedUs.load(std::memory_order_relaxed);
        const auto bufferedUs = QueuedAudioMs(queued) * 1000ULL;
        bool discard = false;
        bool trim = false;
        {
            std::lock_guard<std::mutex> sl(m_SyncMutex);
            discard = audio::Expired(slot.captureTimeUs, nowUs, m_LastVideoRenderUs, m_VideoPresentOffsetUs, targetUs);
            trim = !discard && bufferedUs > 20'000 &&
                audio::Expired(slot.captureTimeUs, nowUs + bufferedUs, m_LastVideoRenderUs, m_VideoPresentOffsetUs, targetUs);
        }
        if (trim || bufferedUs > static_cast<uint64_t>(audio::BacklogWindowMs(static_cast<int>(targetUs / 1000))) * 1000)
        {
            SDL_ClearAudioStream(m_AudioStream);
            m_NeedFadeIn = true;
            queued = 0;
        }

        UpdateAvSyncRatio(slot.captureTimeUs, queued);

        int decoded = opus_decode_float(
            m_Opus,
            slot.data.data(),
            static_cast<int>(slot.data.size()),
            m_PcmBuf.data(),
            maxSamples,
            0);
        if (decoded <= 0 || m_Muted.load(std::memory_order_acquire)) return;
        if (discard)
        {
            m_NeedFadeIn = true;
            return;
        }

        if (m_NeedFadeIn || (slot.flags & proto::kAudioFlagStreamStart) != 0)
        {
            ApplyFadeIn(m_PcmBuf.data(), decoded, m_Channels);
            m_NeedFadeIn = false;
        }
        ApplySoftLimiter(m_PcmBuf.data(), decoded * m_Channels);
        ApplyOutputGain(m_PcmBuf.data(), decoded * m_Channels);

        SDL_PutAudioStreamData(
            m_AudioStream,
            m_PcmBuf.data(),
            decoded * m_Channels * static_cast<int>(sizeof(float)));

        m_ConsecutivePlc = 0;
        const int newQueued = queued + decoded * m_Channels * static_cast<int>(sizeof(float));
        m_TelemetryBufferMs.store(
            static_cast<uint16_t>(std::clamp(QueuedAudioMs(newQueued), 0, 500)),
            std::memory_order_relaxed);
    }

    void ClientAudioPlayer::ConcealMissingFrame()
    {
        if (!m_AudioStream || !m_Opus || m_Muted.load(std::memory_order_acquire)) return;
        if (m_ConsecutivePlc >= 3)
        {
            m_NeedFadeIn = true;
            return;
        }

        const int plcSamples = m_SampleRate / 50;
        if (static_cast<int>(m_PcmBuf.size()) < plcSamples * m_Channels)
        {
            m_PcmBuf.resize(static_cast<size_t>(plcSamples) * m_Channels);
        }


        int decoded = opus_decode_float(m_Opus, nullptr, 0, m_PcmBuf.data(), plcSamples, 0);
        if (decoded > 0)
        {
            if (m_ConsecutivePlc >= 1)
            {
                const float startGain = (m_ConsecutivePlc == 1) ? 0.85f : 0.45f;
                const float endGain = (m_ConsecutivePlc == 1) ? 0.45f : 0.0f;
                for (int i = 0; i < decoded; ++i)
                {
                    const float g = startGain + (endGain - startGain) * (static_cast<float>(i) / static_cast<float>(
                        decoded));
                    for (int c = 0; c < m_Channels; ++c)
                    {
                        m_PcmBuf[i * m_Channels + c] *= g;
                    }
                }
            }
            ApplySoftLimiter(m_PcmBuf.data(), decoded * m_Channels);
            ApplyOutputGain(m_PcmBuf.data(), decoded * m_Channels);
            SDL_PutAudioStreamData(
                m_AudioStream,
                m_PcmBuf.data(),
                decoded * m_Channels * static_cast<int>(sizeof(float)));
        }
        m_ConsecutivePlc++;
    }

    void ClientAudioPlayer::WorkerLoop()
    {
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_ABOVE_NORMAL);

        while (!m_StopFlag.load(std::memory_order_acquire))
        {
            if (m_PendingClear.exchange(false, std::memory_order_acq_rel))
            {
                if (m_AudioStream)
                {
                    SDL_ClearAudioStream(m_AudioStream);
                    SDL_SetAudioStreamFrequencyRatio(m_AudioStream, 1.0f);
                }
                m_CurrentFreqRatio = 1.0f;
                m_NeedFadeIn = true;
                m_ConsecutivePlc = 0;
                if (m_Opus) opus_decoder_ctl(m_Opus, OPUS_RESET_STATE);
            }

            JitterSlot toDecode;
            bool doDecode = false;
            bool doPlc = false;

            {
                std::unique_lock<std::mutex> ql(m_QueueMutex);
                auto canProcessNowLocked = [this]() -> bool
                {
                    if (m_StopFlag.load(std::memory_order_acquire) ||
                        m_PendingClear.load(std::memory_order_acquire))
                    {
                        return true;
                    }
                    if (!m_HasExpectedSeq)
                    {
                        return !m_JitterMap.empty();
                    }
                    if (m_Priming)
                    {
                        const int targetPrimeMs = ComputeTargetPrimeMsLocked();
                        const int neededFrames = std::clamp((targetPrimeMs + 19) / 20, 2, 6);
                        return static_cast<int>(m_JitterMap.size()) >= neededFrames;
                    }
                    if (m_JitterMap.find(m_ExpectedSeq) != m_JitterMap.end())
                    {
                        const int qBytes = m_AudioStream ? SDL_GetAudioStreamQueued(m_AudioStream) : 0;
                        return QueuedAudioMs(qBytes) < ComputeMaxFeedQueuedMsLocked();
                    }
                    if (!m_JitterMap.empty())
                    {
                        const int32_t gap = SeqDiff(m_JitterMap.begin()->first, m_ExpectedSeq);
                        if (gap <= 0 || gap > 6) return true;
                    }
                    return false;
                };

                if (m_JitterMap.empty() && !m_HasExpectedSeq)
                {
                    m_QueueCv.wait_for(ql, std::chrono::milliseconds(15), canProcessNowLocked);
                }
                else
                {
                    m_QueueCv.wait_for(ql, std::chrono::milliseconds(5), canProcessNowLocked);
                }

                if (m_StopFlag.load(std::memory_order_acquire)) break;
                if (m_PendingClear.load(std::memory_order_acquire) || m_Muted.load(std::memory_order_acquire))
                {
                    continue;
                }

                const uint64_t nowUs = NowMicros();
                const uint64_t nowMs = nowUs / 1000ULL;
                const int sdlQueuedBytes = m_AudioStream ? SDL_GetAudioStreamQueued(m_AudioStream) : 0;
                const int sdlQueuedMs = QueuedAudioMs(sdlQueuedBytes);
                m_TelemetryBufferMs.store(
                    static_cast<uint16_t>(std::clamp(sdlQueuedMs + static_cast<int>(m_JitterMap.size()) * 20, 0, 500)),
                    std::memory_order_relaxed);


                if (nowMs - m_StatsWindowStartMs >= 1000ULL)
                {
                    if (m_StatsExpected > 0)
                    {
                        uint32_t permille = (m_StatsLost * 1000U) / m_StatsExpected;
                        m_TelemetryLossPermille.store(
                            static_cast<uint16_t>(std::min<uint32_t>(permille, 1000U)),
                            std::memory_order_relaxed);
                    }
                    else
                    {
                        m_TelemetryLossPermille.store(0, std::memory_order_relaxed);
                    }
                    m_StatsExpected = 0;
                    m_StatsLost = 0;
                    m_StatsWindowStartMs = nowMs;
                }

                if (!m_HasExpectedSeq)
                {
                    continue;
                }

                const int targetPrimeMs = ComputeTargetPrimeMsLocked();
                const int neededFrames = std::clamp((targetPrimeMs + 19) / 20, 2, 6);
                const int maxFeedQueuedMs = ComputeMaxFeedQueuedMsLocked();

                if (m_Priming)
                {
                    if (static_cast<int>(m_JitterMap.size()) >= neededFrames ||
                        (!m_JitterMap.empty() && (nowUs - m_FirstArrivalUs) >= static_cast<uint64_t>(targetPrimeMs) *
                            1000ULL))
                    {
                        m_Priming = false;
                        m_EmptyBridgePlc = 0;
                        if (!m_JitterMap.empty())
                        {
                            m_ExpectedSeq = m_JitterMap.begin()->first;
                        }
                    }
                    else
                    {
                        continue;
                    }
                }

                auto exactIt = m_JitterMap.find(m_ExpectedSeq);
                if (exactIt != m_JitterMap.end())
                {
                    if (sdlQueuedMs < maxFeedQueuedMs)
                    {
                        toDecode = std::move(exactIt->second);
                        m_JitterMap.erase(exactIt);
                        m_ExpectedSeq++;
                        m_LastFramePopUs = nowUs;
                        m_EmptyBridgePlc = 0;
                        m_StatsExpected++;
                        doDecode = true;
                        if ((toDecode.flags & proto::kAudioFlagSilenceEnd) != 0)
                        {
                            m_HasExpectedSeq = false;
                            m_Priming = true;
                        }
                    }
                }
                else if (!m_JitterMap.empty())
                {
                    const uint32_t oldestSeq = m_JitterMap.begin()->first;
                    const int32_t gap = SeqDiff(oldestSeq, m_ExpectedSeq);
                    if (gap <= 0)
                    {
                        m_JitterMap.erase(m_JitterMap.begin());
                    }
                    else if (gap > 6)
                    {
                        m_StatsExpected += static_cast<uint32_t>(std::min<int32_t>(gap, 25));
                        m_StatsLost += static_cast<uint32_t>(std::min<int32_t>(gap, 25));
                        m_ExpectedSeq = oldestSeq;
                        m_EmptyBridgePlc = 0;
                        m_NeedFadeIn = true;
                    }
                    else
                    {
                        const uint64_t waitUs = nowUs - m_LastFramePopUs;
                        const uint64_t gapBudgetUs = static_cast<uint64_t>(
                            std::clamp(m_JitterUs * 2.5 + 12000.0, 26000.0, 55000.0));
                        if (sdlQueuedMs < 20 || waitUs >= gapBudgetUs)
                        {
                            m_ExpectedSeq++;
                            m_LastFramePopUs = nowUs;
                            m_StatsExpected++;
                            m_StatsLost++;
                            doPlc = true;
                        }
                    }
                }
                else
                {
                    if (m_LastFramePopUs > 0 && (nowUs - m_LastFramePopUs) > 350000ULL)
                    {
                        m_HasExpectedSeq = false;
                        m_Priming = true;
                        m_ConsecutivePlc = 0;
                        m_EmptyBridgePlc = 0;
                        m_NeedFadeIn = true;
                    }
                    else if (sdlQueuedMs < 14 &&
                        m_EmptyBridgePlc < 3 &&
                        m_LastFramePopUs > 0 &&
                        (nowUs - m_LastFramePopUs) >= audio::kFrameUs)
                    {
                        m_EmptyBridgePlc++;
                        m_ExpectedSeq++;
                        m_StatsExpected++;
                        m_StatsLost++;
                        m_LastFramePopUs = nowUs;
                        doPlc = true;
                    }
                }
            }

            if (doDecode)
            {
                DecodeAndQueueSlot(toDecode);
            }
            else if (doPlc)
            {
                ConcealMissingFrame();
            }
        }
    }
}
