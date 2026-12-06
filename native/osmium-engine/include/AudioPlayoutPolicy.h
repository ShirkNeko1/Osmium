#pragma once

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>

namespace osmium::audio
{
    constexpr uint64_t kFrameUs = 20'000;

    inline uint64_t FrameDurationUs(uint32_t samples, uint32_t rate)
    {
        return rate && samples ? std::clamp(samples * 1'000'000ULL / rate, 2'500ULL, 120'000ULL) : kFrameUs;
    }

    inline int TargetBufferMs(double jitterUs, double lateBurstUs)
    {
        return static_cast<int>(std::clamp(std::ceil(std::max(jitterUs * 0.003 + 20.0,
            lateBurstUs * 0.00075 + 22.0)), 24.0, 90.0));
    }

    inline int BacklogWindowMs(int targetBufferMs)
    {
        return targetBufferMs + 60;
    }

    inline bool Expired(uint64_t captureUs, uint64_t nowUs, uint64_t videoRenderUs,
        int64_t videoOffsetUs, int64_t targetBufferUs)
    {
        if (!captureUs || !videoRenderUs || nowUs < videoRenderUs || nowUs - videoRenderUs > 500'000) return false;
        const auto latenessUs = static_cast<int64_t>(nowUs) - static_cast<int64_t>(captureUs) - videoOffsetUs;
        return latenessUs > std::max<int64_t>(95'000, targetBufferUs + 38'000);
    }

    template<typename Queue>
    bool TrimBacklog(Queue& queue, uint64_t newestUs, int targetBufferMs, uint32_t& expected)
    {
        const uint64_t windowUs = static_cast<uint64_t>(BacklogWindowMs(targetBufferMs)) * 1000;
        const auto slotLimit = std::max<std::size_t>(6, (windowUs + kFrameUs - 1) / kFrameUs);
        bool trimmed = false;
        while (queue.size() > 1)
        {
            const auto oldest = queue.begin();
            const uint64_t captureUs = oldest->second.captureTimeUs;
            if (queue.size() <= slotLimit && (!captureUs || newestUs <= captureUs || newestUs - captureUs <= windowUs))
                break;
            queue.erase(oldest);
            trimmed = true;
        }
        if (trimmed) expected = queue.begin()->first;
        return trimmed;
    }

    inline double PlaybackRate(int64_t bufferedUs, int64_t targetBufferUs, bool synchronized, int64_t avErrorUs)
    {
        const int64_t reserveUs = std::max<int64_t>(20'000, targetBufferUs - 12'000);
        if (bufferedUs < reserveUs)
            return std::clamp(1.0 - (reserveUs - bufferedUs) / 1'600'000.0, 0.982, 1.0);

        const int64_t excessUs = bufferedUs - targetBufferUs;
        if (!synchronized || std::abs(avErrorUs) <= 8'000 || (avErrorUs < 0 && excessUs > 22'000))
            return std::clamp(1.0 + excessUs / 3'000'000.0, 0.990, 1.018);
        if (avErrorUs < 0)
            return std::clamp(1.0 + (avErrorUs + 8'000) / 2'400'000.0, 0.982, 1.0);
        const auto recoverableUs = std::min(avErrorUs - 8'000, bufferedUs - reserveUs);
        return std::clamp(1.0 + recoverableUs / 1'800'000.0, 1.0, 1.028);
    }

    inline int64_t TrackVideoOffset(int64_t offsetUs, int64_t sampleUs, bool hasOffset)
    {
        if (!hasOffset || std::abs(sampleUs - offsetUs) > 400'000) return sampleUs;
        return offsetUs + (sampleUs - offsetUs) / (sampleUs < offsetUs - 20'000 ? 4 : 12);
    }
}
