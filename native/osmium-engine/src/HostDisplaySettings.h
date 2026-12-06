#pragma once

#include <windows.h>
#include <algorithm>
#include <array>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace osmium::displaysettings
{
    enum class Setting : int32_t { Scale = 1, RefreshRate = 2, Hdr = 3 };

    struct HdrState
    {
        bool known = false;
        bool supported = false;
        bool enabled = false;
        bool active = false;
        bool useHdrState = false;
    };

    inline HdrState ReadHdr(const DISPLAYCONFIG_PATH_TARGET_INFO& target)
    {
        DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO_2 hdr{};
        hdr.header = {DISPLAYCONFIG_DEVICE_INFO_GET_ADVANCED_COLOR_INFO_2, sizeof(hdr), target.adapterId, target.id};
        if (DisplayConfigGetDeviceInfo(&hdr.header) == ERROR_SUCCESS)
            return {true, hdr.highDynamicRangeSupported && !hdr.advancedColorLimitedByPolicy,
                    hdr.highDynamicRangeUserEnabled != 0,
                    hdr.activeColorMode == DISPLAYCONFIG_ADVANCED_COLOR_MODE_HDR, true};

        DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO legacy{};
        legacy.header = {DISPLAYCONFIG_DEVICE_INFO_GET_ADVANCED_COLOR_INFO, sizeof(legacy), target.adapterId, target.id};
        if (DisplayConfigGetDeviceInfo(&legacy.header) == ERROR_SUCCESS)
        {
            const bool active = legacy.advancedColorEnabled && !legacy.wideColorEnforced;
            return {true, legacy.advancedColorSupported && !legacy.wideColorEnforced && !legacy.advancedColorForceDisabled,
                    active, active, false};
        }
        return {};
    }

    struct Settings
    {
        uint32_t token = 0;
        int scale = 0;
        int scaleOrigin = 0;
        std::vector<int> scales;
        int refreshRate = 0;
        std::vector<int> refreshRates;
        HdrState hdr;
        std::wstring gdiName;
        DISPLAYCONFIG_PATH_INFO path{};
        DEVMODEW mode{};
    };

    inline std::optional<DISPLAYCONFIG_PATH_INFO> FindDisplayPath(const wchar_t* gdiName)
    {
        for (int attempt = 0; attempt < 3; ++attempt)
        {
            UINT32 pathCount = 0, modeCount = 0;
            if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &pathCount, &modeCount) != ERROR_SUCCESS ||
                pathCount == 0) return std::nullopt;
            std::vector<DISPLAYCONFIG_PATH_INFO> paths(pathCount);
            std::vector<DISPLAYCONFIG_MODE_INFO> modes(modeCount);
            const LONG result = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &pathCount, paths.data(),
                                                    &modeCount, modes.data(), nullptr);
            if (result == ERROR_INSUFFICIENT_BUFFER) continue;
            if (result != ERROR_SUCCESS) return std::nullopt;
            std::optional<DISPLAYCONFIG_PATH_INFO> found;
            for (UINT32 i = 0; i < pathCount; ++i)
            {
                const auto& path = paths[i];
                DISPLAYCONFIG_SOURCE_DEVICE_NAME source{};
                source.header = {DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME, sizeof(source),
                                 path.sourceInfo.adapterId, path.sourceInfo.id};
                if (DisplayConfigGetDeviceInfo(&source.header) == ERROR_SUCCESS &&
                    _wcsicmp(source.viewGdiDeviceName, gdiName) == 0)
                {
                    if (found) return std::nullopt;
                    found = path;
                }
            }
            return found;
        }
        return std::nullopt;
    }

    // Windows per-monitor scaling uses offsets relative to the recommended value.
    // These requests are version-dependent. An unsupported query leaves the setting unavailable.
    constexpr auto getDpiScale = static_cast<DISPLAYCONFIG_DEVICE_INFO_TYPE>(-3);
    constexpr auto setDpiScale = static_cast<DISPLAYCONFIG_DEVICE_INFO_TYPE>(-4);
    constexpr std::array scaleSteps{100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500};

    inline Settings Read(const std::wstring& gdiName)
    {
        Settings settings;
        const auto path = FindDisplayPath(gdiName.c_str());
        if (!path) return settings;
        settings.gdiName = gdiName;
        settings.path = *path;
        const auto& adapter = path->targetInfo.adapterId;
        const UINT32 targetId = path->targetInfo.id;
        DISPLAYCONFIG_TARGET_DEVICE_NAME target{};
        target.header = {DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME, sizeof(target), adapter, targetId};
        DisplayConfigGetDeviceInfo(&target.header);
        uint32_t token = 2166136261U;
        for (wchar_t ch : gdiName) token = (token ^ ch) * 16777619U;
        for (wchar_t ch : std::wstring_view(target.monitorDevicePath)) token = (token ^ ch) * 16777619U;
        settings.token = ((token ^ uint32_t(adapter.LowPart) ^ uint32_t(adapter.HighPart) ^ targetId) * 16777619U) | 1U;

        struct { DISPLAYCONFIG_DEVICE_INFO_HEADER header; int minimum, current, maximum; } dpi{};
        dpi.header = {getDpiScale, sizeof(dpi), path->sourceInfo.adapterId, path->sourceInfo.id};
        const int steps = static_cast<int>(scaleSteps.size());
        if (DisplayConfigGetDeviceInfo(&dpi.header) == ERROR_SUCCESS &&
            dpi.minimum <= 0 && dpi.minimum > -steps && dpi.maximum >= 0 &&
            dpi.current >= dpi.minimum && dpi.current <= dpi.maximum && dpi.current < dpi.minimum + steps)
        {
            settings.scaleOrigin = -dpi.minimum;
            settings.scale = scaleSteps[settings.scaleOrigin + dpi.current];
            const int end = std::min(dpi.maximum, dpi.minimum + steps - 1);
            settings.scales.assign(scaleSteps.begin(), scaleSteps.begin() + settings.scaleOrigin + end + 1);
        }

        settings.mode.dmSize = sizeof(DEVMODEW);
        if (EnumDisplaySettingsExW(gdiName.c_str(), ENUM_CURRENT_SETTINGS, &settings.mode, 0))
        {
            settings.refreshRate = static_cast<int>(settings.mode.dmDisplayFrequency);
            for (DWORD i = 0; i < 1024; ++i)
            {
                DEVMODEW candidate{};
                candidate.dmSize = sizeof(candidate);
                if (!EnumDisplaySettingsExW(gdiName.c_str(), i, &candidate, 0)) break;
                if (candidate.dmPelsWidth == settings.mode.dmPelsWidth &&
                    candidate.dmPelsHeight == settings.mode.dmPelsHeight &&
                    candidate.dmDisplayOrientation == settings.mode.dmDisplayOrientation &&
                    candidate.dmBitsPerPel == settings.mode.dmBitsPerPel &&
                    candidate.dmDisplayFlags == settings.mode.dmDisplayFlags &&
                    candidate.dmDisplayFrequency > 1 && candidate.dmDisplayFrequency <= 1000)
                    settings.refreshRates.push_back(static_cast<int>(candidate.dmDisplayFrequency));
            }
            auto& rates = settings.refreshRates;
            std::sort(rates.begin(), rates.end());
            rates.erase(std::unique(rates.begin(), rates.end()), rates.end());
            if (rates.size() > 24) rates.resize(24);
        }

        settings.hdr = ReadHdr(path->targetInfo);
        return settings;
    }

    inline bool Apply(const Settings& settings, Setting setting, int value)
    {
        if (setting == Setting::Scale)
        {
            const auto it = std::find(settings.scales.begin(), settings.scales.end(), value);
            if (it == settings.scales.end()) return false;
            if (settings.scale == value) return true;
            struct { DISPLAYCONFIG_DEVICE_INFO_HEADER header; int relative; } dpi{};
            dpi.header = {setDpiScale, sizeof(dpi), settings.path.sourceInfo.adapterId, settings.path.sourceInfo.id};
            dpi.relative = static_cast<int>(it - settings.scales.begin()) - settings.scaleOrigin;
            return DisplayConfigSetDeviceInfo(&dpi.header) == ERROR_SUCCESS;
        }
        if (setting == Setting::RefreshRate)
        {
            const auto& rates = settings.refreshRates;
            if (!std::binary_search(rates.begin(), rates.end(), value)) return false;
            if (settings.refreshRate == value) return true;
            DEVMODEW mode = settings.mode;
            mode.dmFields &= DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL | DM_DISPLAYORIENTATION | DM_DISPLAYFLAGS;
            mode.dmFields |= DM_DISPLAYFREQUENCY;
            mode.dmDisplayFrequency = static_cast<DWORD>(value);
            const auto* device = settings.gdiName.c_str();
            return ChangeDisplaySettingsExW(device, &mode, nullptr, CDS_TEST, nullptr) == DISP_CHANGE_SUCCESSFUL &&
                   ChangeDisplaySettingsExW(device, &mode, nullptr, CDS_UPDATEREGISTRY, nullptr) == DISP_CHANGE_SUCCESSFUL;
        }
        if (setting != Setting::Hdr || !settings.hdr.supported || (value != 0 && value != 1)) return false;
        if (settings.hdr.enabled == (value != 0)) return true;
        const auto& target = settings.path.targetInfo;
        if (settings.hdr.useHdrState)
        {
            DISPLAYCONFIG_SET_HDR_STATE hdr{};
            hdr.header = {DISPLAYCONFIG_DEVICE_INFO_SET_HDR_STATE, sizeof(hdr), target.adapterId, target.id};
            hdr.enableHdr = value != 0;
            return DisplayConfigSetDeviceInfo(&hdr.header) == ERROR_SUCCESS;
        }
        DISPLAYCONFIG_SET_ADVANCED_COLOR_STATE hdr{};
        hdr.header = {DISPLAYCONFIG_DEVICE_INFO_SET_ADVANCED_COLOR_STATE, sizeof(hdr), target.adapterId, target.id};
        hdr.enableAdvancedColor = value != 0;
        return DisplayConfigSetDeviceInfo(&hdr.header) == ERROR_SUCCESS;
    }
}
