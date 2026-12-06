#pragma once

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

#include "xboxpad_nano.h"

namespace xboxpad {

struct PhysicalGamepadInfo {
    int32_t slotIndex = 0;         // 0..3 (P1..P4)
    std::string deviceId;
    std::string name;
    int32_t vendor = 0;
    int32_t product = 0;
    int32_t version = 0;
    std::string physicalAddress;
    int32_t deviceType = 1;        // 1 = GAME_PAD
};

using GamepadListCallback = std::function<void(const std::vector<PhysicalGamepadInfo>&)>;
using GamepadStateCallback = std::function<void(int32_t slotIndex, const XboxPadInputFrame& frame)>;

/**
 * Runtime-loaded HarmonyOS GameControllerKit (libohgame_controller.z.so, API 21+)
 * physical Bluetooth / USB gamepad engine.
 *
 * Uses dlopen/dlsym so compatibleSdkVersion 5.0.0(12) builds and runs cleanly on
 * HarmonyOS 5.0 (gracefully reporting unavailable so ArkUI FocusAxis/KeyEvent fallback
 * takes over) while unlocking zero-latency native hardware sticks, triggers, buttons,
 * and hot-plug detection on HarmonyOS 6.0 / 7.0+ (API 21..26+).
 */
class NativeGamepadEngine {
public:
    static NativeGamepadEngine& Instance();

    bool Initialize(GamepadListCallback onListChanged, GamepadStateCallback onStateChanged);
    void Shutdown();

    bool IsNativeKitAvailable() const;
    std::vector<PhysicalGamepadInfo> RefreshDevices();
    std::vector<PhysicalGamepadInfo> GetConnectedDevices() const;
    XboxPadInputFrame GetSlotFrame(int32_t slotIndex) const;

private:
    NativeGamepadEngine() = default;
    ~NativeGamepadEngine();
    NativeGamepadEngine(const NativeGamepadEngine&) = delete;
    NativeGamepadEngine& operator=(const NativeGamepadEngine&) = delete;
};

} // namespace xboxpad
