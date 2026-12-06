#include "gamepad_native.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <mutex>
#include <unordered_map>

#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3216
#define LOG_TAG "GamepadNative"

namespace xboxpad {
namespace {

constexpr int32_t kMaxSlots = 4;

// Mirror of GameControllerKit C enums/types so we do not require hard link-time API 21 symbols.
enum GcErrorCode : int32_t {
    GC_SUCCESS = 0,
};

enum GcDeviceStatusChangedType : int32_t {
    GC_OFFLINE = 0,
    GC_ONLINE = 1,
};

enum GcDeviceType : int32_t {
    GC_DEVICE_UNKNOWN = 0,
    GC_DEVICE_GAME_PAD = 1,
};

enum GcButtonActionType : int32_t {
    GC_BTN_DOWN = 0,
    GC_BTN_UP = 1,
};

enum GcAxisSourceType : int32_t {
    GC_AXIS_DPAD = 0,
    GC_AXIS_LEFT_THUMBSTICK = 1,
    GC_AXIS_RIGHT_THUMBSTICK = 2,
    GC_AXIS_LEFT_TRIGGER = 3,
    GC_AXIS_RIGHT_TRIGGER = 4,
};

struct OpaqueAllDeviceInfos;
struct OpaqueDeviceInfo;
struct OpaqueDeviceEvent;
struct OpaqueButtonEvent;
struct OpaqueAxisEvent;

using DeviceMonitorCb = void (*)(const OpaqueDeviceEvent*);
using ButtonMonitorCb = void (*)(const OpaqueButtonEvent*);
using AxisMonitorCb = void (*)(const OpaqueAxisEvent*);

struct GcApi {
    void* handle = nullptr;
    bool loaded = false;

    // Device enumeration & hot-plug
    GcErrorCode (*getAllDeviceInfos)(OpaqueAllDeviceInfos**) = nullptr;
    GcErrorCode (*destroyAllDeviceInfos)(OpaqueAllDeviceInfos**) = nullptr;
    GcErrorCode (*allDeviceInfosGetCount)(const OpaqueAllDeviceInfos*, int32_t*) = nullptr;
    GcErrorCode (*allDeviceInfosGetDeviceInfo)(const OpaqueAllDeviceInfos*, int32_t, OpaqueDeviceInfo**) = nullptr;
    GcErrorCode (*registerDeviceMonitor)(DeviceMonitorCb) = nullptr;
    GcErrorCode (*unregisterDeviceMonitor)(void) = nullptr;
    GcErrorCode (*deviceEventGetChangedType)(const OpaqueDeviceEvent*, GcDeviceStatusChangedType*) = nullptr;
    GcErrorCode (*deviceEventGetDeviceInfo)(const OpaqueDeviceEvent*, OpaqueDeviceInfo**) = nullptr;
    GcErrorCode (*destroyDeviceInfo)(OpaqueDeviceInfo**) = nullptr;
    GcErrorCode (*deviceInfoGetDeviceId)(const OpaqueDeviceInfo*, char**) = nullptr;
    GcErrorCode (*deviceInfoGetName)(const OpaqueDeviceInfo*, char**) = nullptr;
    GcErrorCode (*deviceInfoGetProduct)(const OpaqueDeviceInfo*, int32_t*) = nullptr;
    GcErrorCode (*deviceInfoGetVendor)(const OpaqueDeviceInfo*, int32_t*) = nullptr; // optional, API 26+
    GcErrorCode (*deviceInfoGetVersion)(const OpaqueDeviceInfo*, int32_t*) = nullptr;
    GcErrorCode (*deviceInfoGetPhysicalAddress)(const OpaqueDeviceInfo*, char**) = nullptr;
    GcErrorCode (*deviceInfoGetDeviceType)(const OpaqueDeviceInfo*, GcDeviceType*) = nullptr;

    // Button monitors
    GcErrorCode (*regBtnA)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregBtnA)(void) = nullptr;
    GcErrorCode (*regBtnB)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregBtnB)(void) = nullptr;
    GcErrorCode (*regBtnX)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregBtnX)(void) = nullptr;
    GcErrorCode (*regBtnY)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregBtnY)(void) = nullptr;
    GcErrorCode (*regBtnC)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregBtnC)(void) = nullptr;
    GcErrorCode (*regBtnNonstandard)(ButtonMonitorCb) = nullptr; // optional, API 26+
    GcErrorCode (*unregBtnNonstandard)(void) = nullptr;
    GcErrorCode (*regLeftShoulder)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregLeftShoulder)(void) = nullptr;
    GcErrorCode (*regRightShoulder)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregRightShoulder)(void) = nullptr;
    GcErrorCode (*regLeftTriggerBtn)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregLeftTriggerBtn)(void) = nullptr;
    GcErrorCode (*regRightTriggerBtn)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregRightTriggerBtn)(void) = nullptr;
    GcErrorCode (*regLeftThumbBtn)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregLeftThumbBtn)(void) = nullptr;
    GcErrorCode (*regRightThumbBtn)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregRightThumbBtn)(void) = nullptr;
    GcErrorCode (*regMenu)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregMenu)(void) = nullptr;
    GcErrorCode (*regHome)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregHome)(void) = nullptr;
    GcErrorCode (*regDpadUp)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregDpadUp)(void) = nullptr;
    GcErrorCode (*regDpadDown)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregDpadDown)(void) = nullptr;
    GcErrorCode (*regDpadLeft)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregDpadLeft)(void) = nullptr;
    GcErrorCode (*regDpadRight)(ButtonMonitorCb) = nullptr;
    GcErrorCode (*unregDpadRight)(void) = nullptr;

    // Axis monitors
    GcErrorCode (*regDpadAxis)(AxisMonitorCb) = nullptr;
    GcErrorCode (*unregDpadAxis)(void) = nullptr;
    GcErrorCode (*regLeftThumbAxis)(AxisMonitorCb) = nullptr;
    GcErrorCode (*unregLeftThumbAxis)(void) = nullptr;
    GcErrorCode (*regRightThumbAxis)(AxisMonitorCb) = nullptr;
    GcErrorCode (*unregRightThumbAxis)(void) = nullptr;
    GcErrorCode (*regLeftTriggerAxis)(AxisMonitorCb) = nullptr;
    GcErrorCode (*unregLeftTriggerAxis)(void) = nullptr;
    GcErrorCode (*regRightTriggerAxis)(AxisMonitorCb) = nullptr;
    GcErrorCode (*unregRightTriggerAxis)(void) = nullptr;

    // Event getters
    GcErrorCode (*btnEventGetDeviceId)(const OpaqueButtonEvent*, char**) = nullptr;
    GcErrorCode (*btnEventGetAction)(const OpaqueButtonEvent*, GcButtonActionType*) = nullptr;
    GcErrorCode (*btnEventGetCode)(const OpaqueButtonEvent*, int32_t*) = nullptr;

    GcErrorCode (*axisEventGetDeviceId)(const OpaqueAxisEvent*, char**) = nullptr;
    GcErrorCode (*axisEventGetSourceType)(const OpaqueAxisEvent*, GcAxisSourceType*) = nullptr;
    GcErrorCode (*axisEventGetX)(const OpaqueAxisEvent*, double*) = nullptr;
    GcErrorCode (*axisEventGetY)(const OpaqueAxisEvent*, double*) = nullptr;
    GcErrorCode (*axisEventGetZ)(const OpaqueAxisEvent*, double*) = nullptr;
    GcErrorCode (*axisEventGetRZ)(const OpaqueAxisEvent*, double*) = nullptr;
    GcErrorCode (*axisEventGetHatX)(const OpaqueAxisEvent*, double*) = nullptr;
    GcErrorCode (*axisEventGetHatY)(const OpaqueAxisEvent*, double*) = nullptr;
    GcErrorCode (*axisEventGetBrake)(const OpaqueAxisEvent*, double*) = nullptr;
    GcErrorCode (*axisEventGetGas)(const OpaqueAxisEvent*, double*) = nullptr;
};

struct SlotState {
    bool occupied = false;
    PhysicalGamepadInfo info{};
    XboxPadInputFrame frame{};
    bool hasAnalogLeftTrigger = false;
    bool hasAnalogRightTrigger = false;
    uint8_t dpadBtnMask = 0;  // bit 0: up, 1: down, 2: left, 3: right
    uint8_t dpadHatMask = 0;
};

struct EngineState {
    mutable std::mutex mutex;
    GcApi api{};
    bool initialized = false;
    bool monitorsRegistered = false;
    std::array<SlotState, kMaxSlots> slots{};
    GamepadListCallback onListChanged;
    GamepadStateCallback onStateChanged;
};

EngineState& State() {
    static EngineState s;
    return s;
}

template <typename Fn>
bool LoadSym(void* lib, const char* name, Fn& out) {
    out = reinterpret_cast<Fn>(dlsym(lib, name));
    return out != nullptr;
}

std::string ConsumeOwnedCString(char* ptr) {
    if (ptr == nullptr) {
        return "";
    }
    std::string out(ptr);
    std::free(ptr);
    return out;
}

float ClampAxis(double v) {
    if (!std::isfinite(v)) {
        return 0.0f;
    }
    if (v > 1.0) return 1.0f;
    if (v < -1.0) return -1.0f;
    return static_cast<float>(v);
}

float ClampTrigger(double v) {
    if (!std::isfinite(v)) {
        return 0.0f;
    }
    if (v < 0.0) return 0.0f;
    if (v > 1.0) return 1.0f;
    return static_cast<float>(v);
}

void ResetFrame(XboxPadInputFrame& f, uint8_t slot) {
    std::memset(&f, 0, sizeof(f));
    f.gamepad_index = slot;
}

bool LoadGameControllerLibrary(GcApi& api) {
    if (api.loaded) {
        return true;
    }
    const char* candidates[] = {
        "libohgame_controller.z.so",
        "/system/lib64/ndk/libohgame_controller.z.so",
        "/system/lib64/libohgame_controller.z.so",
    };
    for (const char* path : candidates) {
        void* h = dlopen(path, RTLD_LAZY | RTLD_LOCAL);
        if (h != nullptr) {
            api.handle = h;
            OH_LOG_INFO(LOG_APP, "Loaded GameControllerKit from %{public}s", path);
            break;
        }
    }
    if (api.handle == nullptr) {
        OH_LOG_INFO(LOG_APP, "libohgame_controller.z.so not available on this OS build; using ArkUI FocusAxis/KeyEvent fallback");
        return false;
    }

    void* h = api.handle;
    bool coreOk = true;
    coreOk &= LoadSym(h, "OH_GameDevice_GetAllDeviceInfos", api.getAllDeviceInfos);
    coreOk &= LoadSym(h, "OH_GameDevice_DestroyAllDeviceInfos", api.destroyAllDeviceInfos);
    coreOk &= LoadSym(h, "OH_GameDevice_AllDeviceInfos_GetCount", api.allDeviceInfosGetCount);
    coreOk &= LoadSym(h, "OH_GameDevice_AllDeviceInfos_GetDeviceInfo", api.allDeviceInfosGetDeviceInfo);
    coreOk &= LoadSym(h, "OH_GameDevice_RegisterDeviceMonitor", api.registerDeviceMonitor);
    coreOk &= LoadSym(h, "OH_GameDevice_UnregisterDeviceMonitor", api.unregisterDeviceMonitor);
    coreOk &= LoadSym(h, "OH_GameDevice_DeviceEvent_GetChangedType", api.deviceEventGetChangedType);
    coreOk &= LoadSym(h, "OH_GameDevice_DeviceEvent_GetDeviceInfo", api.deviceEventGetDeviceInfo);
    coreOk &= LoadSym(h, "OH_GameDevice_DestroyDeviceInfo", api.destroyDeviceInfo);
    coreOk &= LoadSym(h, "OH_GameDevice_DeviceInfo_GetDeviceId", api.deviceInfoGetDeviceId);
    coreOk &= LoadSym(h, "OH_GameDevice_DeviceInfo_GetName", api.deviceInfoGetName);
    coreOk &= LoadSym(h, "OH_GameDevice_DeviceInfo_GetProduct", api.deviceInfoGetProduct);
    coreOk &= LoadSym(h, "OH_GameDevice_DeviceInfo_GetVersion", api.deviceInfoGetVersion);
    coreOk &= LoadSym(h, "OH_GameDevice_DeviceInfo_GetPhysicalAddress", api.deviceInfoGetPhysicalAddress);
    coreOk &= LoadSym(h, "OH_GameDevice_DeviceInfo_GetDeviceType", api.deviceInfoGetDeviceType);

    // Optional API 26+ symbols
    LoadSym(h, "OH_GameDevice_DeviceInfo_GetVendor", api.deviceInfoGetVendor);
    LoadSym(h, "OH_GamePad_ButtonNonstandard_RegisterButtonInputMonitor", api.regBtnNonstandard);
    LoadSym(h, "OH_GamePad_ButtonNonstandard_UnregisterButtonInputMonitor", api.unregBtnNonstandard);

    // Button monitors
    LoadSym(h, "OH_GamePad_ButtonA_RegisterButtonInputMonitor", api.regBtnA);
    LoadSym(h, "OH_GamePad_ButtonA_UnregisterButtonInputMonitor", api.unregBtnA);
    LoadSym(h, "OH_GamePad_ButtonB_RegisterButtonInputMonitor", api.regBtnB);
    LoadSym(h, "OH_GamePad_ButtonB_UnregisterButtonInputMonitor", api.unregBtnB);
    LoadSym(h, "OH_GamePad_ButtonX_RegisterButtonInputMonitor", api.regBtnX);
    LoadSym(h, "OH_GamePad_ButtonX_UnregisterButtonInputMonitor", api.unregBtnX);
    LoadSym(h, "OH_GamePad_ButtonY_RegisterButtonInputMonitor", api.regBtnY);
    LoadSym(h, "OH_GamePad_ButtonY_UnregisterButtonInputMonitor", api.unregBtnY);
    LoadSym(h, "OH_GamePad_ButtonC_RegisterButtonInputMonitor", api.regBtnC);
    LoadSym(h, "OH_GamePad_ButtonC_UnregisterButtonInputMonitor", api.unregBtnC);
    LoadSym(h, "OH_GamePad_LeftShoulder_RegisterButtonInputMonitor", api.regLeftShoulder);
    LoadSym(h, "OH_GamePad_LeftShoulder_UnregisterButtonInputMonitor", api.unregLeftShoulder);
    LoadSym(h, "OH_GamePad_RightShoulder_RegisterButtonInputMonitor", api.regRightShoulder);
    LoadSym(h, "OH_GamePad_RightShoulder_UnregisterButtonInputMonitor", api.unregRightShoulder);
    LoadSym(h, "OH_GamePad_LeftTrigger_RegisterButtonInputMonitor", api.regLeftTriggerBtn);
    LoadSym(h, "OH_GamePad_LeftTrigger_UnregisterButtonInputMonitor", api.unregLeftTriggerBtn);
    LoadSym(h, "OH_GamePad_RightTrigger_RegisterButtonInputMonitor", api.regRightTriggerBtn);
    LoadSym(h, "OH_GamePad_RightTrigger_UnregisterButtonInputMonitor", api.unregRightTriggerBtn);
    LoadSym(h, "OH_GamePad_LeftThumbstick_RegisterButtonInputMonitor", api.regLeftThumbBtn);
    LoadSym(h, "OH_GamePad_LeftThumbstick_UnregisterButtonInputMonitor", api.unregLeftThumbBtn);
    LoadSym(h, "OH_GamePad_RightThumbstick_RegisterButtonInputMonitor", api.regRightThumbBtn);
    LoadSym(h, "OH_GamePad_RightThumbstick_UnregisterButtonInputMonitor", api.unregRightThumbBtn);
    LoadSym(h, "OH_GamePad_ButtonMenu_RegisterButtonInputMonitor", api.regMenu);
    LoadSym(h, "OH_GamePad_ButtonMenu_UnregisterButtonInputMonitor", api.unregMenu);
    LoadSym(h, "OH_GamePad_ButtonHome_RegisterButtonInputMonitor", api.regHome);
    LoadSym(h, "OH_GamePad_ButtonHome_UnregisterButtonInputMonitor", api.unregHome);
    LoadSym(h, "OH_GamePad_Dpad_UpButton_RegisterButtonInputMonitor", api.regDpadUp);
    LoadSym(h, "OH_GamePad_Dpad_UpButton_UnregisterButtonInputMonitor", api.unregDpadUp);
    LoadSym(h, "OH_GamePad_Dpad_DownButton_RegisterButtonInputMonitor", api.regDpadDown);
    LoadSym(h, "OH_GamePad_Dpad_DownButton_UnregisterButtonInputMonitor", api.unregDpadDown);
    LoadSym(h, "OH_GamePad_Dpad_LeftButton_RegisterButtonInputMonitor", api.regDpadLeft);
    LoadSym(h, "OH_GamePad_Dpad_LeftButton_UnregisterButtonInputMonitor", api.unregDpadLeft);
    LoadSym(h, "OH_GamePad_Dpad_RightButton_RegisterButtonInputMonitor", api.regDpadRight);
    LoadSym(h, "OH_GamePad_Dpad_RightButton_UnregisterButtonInputMonitor", api.unregDpadRight);

    // Axis monitors
    LoadSym(h, "OH_GamePad_Dpad_RegisterAxisInputMonitor", api.regDpadAxis);
    LoadSym(h, "OH_GamePad_Dpad_UnregisterAxisInputMonitor", api.unregDpadAxis);
    LoadSym(h, "OH_GamePad_LeftThumbstick_RegisterAxisInputMonitor", api.regLeftThumbAxis);
    LoadSym(h, "OH_GamePad_LeftThumbstick_UnregisterAxisInputMonitor", api.unregLeftThumbAxis);
    LoadSym(h, "OH_GamePad_RightThumbstick_RegisterAxisInputMonitor", api.regRightThumbAxis);
    LoadSym(h, "OH_GamePad_RightThumbstick_UnregisterAxisInputMonitor", api.unregRightThumbAxis);
    LoadSym(h, "OH_GamePad_LeftTrigger_RegisterAxisInputMonitor", api.regLeftTriggerAxis);
    LoadSym(h, "OH_GamePad_LeftTrigger_UnregisterAxisInputMonitor", api.unregLeftTriggerAxis);
    LoadSym(h, "OH_GamePad_RightTrigger_RegisterAxisInputMonitor", api.regRightTriggerAxis);
    LoadSym(h, "OH_GamePad_RightTrigger_UnregisterAxisInputMonitor", api.unregRightTriggerAxis);

    // Event getters
    coreOk &= LoadSym(h, "OH_GamePad_ButtonEvent_GetDeviceId", api.btnEventGetDeviceId);
    coreOk &= LoadSym(h, "OH_GamePad_ButtonEvent_GetButtonAction", api.btnEventGetAction);
    coreOk &= LoadSym(h, "OH_GamePad_ButtonEvent_GetButtonCode", api.btnEventGetCode);
    coreOk &= LoadSym(h, "OH_GamePad_AxisEvent_GetDeviceId", api.axisEventGetDeviceId);
    coreOk &= LoadSym(h, "OH_GamePad_AxisEvent_GetAxisSourceType", api.axisEventGetSourceType);
    coreOk &= LoadSym(h, "OH_GamePad_AxisEvent_GetXAxisValue", api.axisEventGetX);
    coreOk &= LoadSym(h, "OH_GamePad_AxisEvent_GetYAxisValue", api.axisEventGetY);
    coreOk &= LoadSym(h, "OH_GamePad_AxisEvent_GetZAxisValue", api.axisEventGetZ);
    coreOk &= LoadSym(h, "OH_GamePad_AxisEvent_GetRZAxisValue", api.axisEventGetRZ);
    coreOk &= LoadSym(h, "OH_GamePad_AxisEvent_GetHatXAxisValue", api.axisEventGetHatX);
    coreOk &= LoadSym(h, "OH_GamePad_AxisEvent_GetHatYAxisValue", api.axisEventGetHatY);
    coreOk &= LoadSym(h, "OH_GamePad_AxisEvent_GetBrakeAxisValue", api.axisEventGetBrake);
    coreOk &= LoadSym(h, "OH_GamePad_AxisEvent_GetGasAxisValue", api.axisEventGetGas);

    if (!coreOk) {
        OH_LOG_WARN(LOG_APP, "GameControllerKit missing core symbols; disabling native kit");
        dlclose(api.handle);
        api.handle = nullptr;
        return false;
    }

    api.loaded = true;
    return true;
}

PhysicalGamepadInfo ReadDeviceInfoLocked(const GcApi& api, const OpaqueDeviceInfo* dev) {
    PhysicalGamepadInfo info{};
    if (dev == nullptr) {
        return info;
    }
    char* rawId = nullptr;
    if (api.deviceInfoGetDeviceId(dev, &rawId) == GC_SUCCESS) {
        info.deviceId = ConsumeOwnedCString(rawId);
    }
    char* rawName = nullptr;
    if (api.deviceInfoGetName(dev, &rawName) == GC_SUCCESS) {
        info.name = ConsumeOwnedCString(rawName);
    }
    int32_t product = 0;
    if (api.deviceInfoGetProduct(dev, &product) == GC_SUCCESS) {
        info.product = product;
    }
    if (api.deviceInfoGetVendor != nullptr) {
        int32_t vendor = 0;
        if (api.deviceInfoGetVendor(dev, &vendor) == GC_SUCCESS) {
            info.vendor = vendor;
        }
    }
    int32_t version = 0;
    if (api.deviceInfoGetVersion(dev, &version) == GC_SUCCESS) {
        info.version = version;
    }
    char* rawPhys = nullptr;
    if (api.deviceInfoGetPhysicalAddress(dev, &rawPhys) == GC_SUCCESS) {
        info.physicalAddress = ConsumeOwnedCString(rawPhys);
    }
    GcDeviceType devType = GC_DEVICE_GAME_PAD;
    if (api.deviceInfoGetDeviceType(dev, &devType) == GC_SUCCESS) {
        info.deviceType = static_cast<int32_t>(devType);
    }
    return info;
}

std::vector<PhysicalGamepadInfo> SnapshotDevicesLocked(const EngineState& s) {
    std::vector<PhysicalGamepadInfo> out;
    for (int32_t i = 0; i < kMaxSlots; ++i) {
        if (s.slots[i].occupied) {
            out.push_back(s.slots[i].info);
        }
    }
    return out;
}

int32_t FindOrAssignSlotLocked(EngineState& s, const std::string& deviceId, const PhysicalGamepadInfo* fullInfo) {
    for (int32_t i = 0; i < kMaxSlots; ++i) {
        if (s.slots[i].occupied && s.slots[i].info.deviceId == deviceId) {
            if (fullInfo != nullptr) {
                s.slots[i].info = *fullInfo;
                s.slots[i].info.slotIndex = i;
            }
            return i;
        }
    }
    for (int32_t i = 0; i < kMaxSlots; ++i) {
        if (!s.slots[i].occupied) {
            s.slots[i].occupied = true;
            if (fullInfo != nullptr) {
                s.slots[i].info = *fullInfo;
            } else {
                s.slots[i].info = PhysicalGamepadInfo{};
                s.slots[i].info.deviceId = deviceId;
                s.slots[i].info.name = "无线/有线手柄";
                s.slots[i].info.deviceType = GC_DEVICE_GAME_PAD;
            }
            s.slots[i].info.slotIndex = i;
            s.slots[i].hasAnalogLeftTrigger = false;
            s.slots[i].hasAnalogRightTrigger = false;
            s.slots[i].dpadBtnMask = 0;
            s.slots[i].dpadHatMask = 0;
            ResetFrame(s.slots[i].frame, static_cast<uint8_t>(i));
            return i;
        }
    }
    return -1;
}

void SyncDpadBitsLocked(SlotState& slot) {
    const uint8_t merged = static_cast<uint8_t>(slot.dpadBtnMask | slot.dpadHatMask);
    slot.frame.dpad_up = (merged & 0x01) ? 1 : 0;
    slot.frame.dpad_down = (merged & 0x02) ? 1 : 0;
    slot.frame.dpad_left = (merged & 0x04) ? 1 : 0;
    slot.frame.dpad_right = (merged & 0x08) ? 1 : 0;
}

void DispatchButtonEvent(const OpaqueButtonEvent* ev, int32_t fieldTag) {
    if (ev == nullptr) {
        return;
    }
    auto& s = State();
    GamepadStateCallback stateCb;
    GamepadListCallback listCb;
    std::vector<PhysicalGamepadInfo> listSnap;
    bool listChanged = false;
    int32_t slotIdx = -1;
    XboxPadInputFrame frameCopy{};

    {
        std::lock_guard<std::mutex> lock(s.mutex);
        if (!s.api.loaded || !s.initialized) {
            return;
        }
        char* rawId = nullptr;
        std::string devId = "default";
        if (s.api.btnEventGetDeviceId(ev, &rawId) == GC_SUCCESS) {
            std::string parsed = ConsumeOwnedCString(rawId);
            if (!parsed.empty()) {
                devId = parsed;
            }
        }
        GcButtonActionType action = GC_BTN_UP;
        if (s.api.btnEventGetAction(ev, &action) != GC_SUCCESS) {
            return;
        }
        int32_t rawCode = 0;
        s.api.btnEventGetCode(ev, &rawCode);

        bool existed = false;
        for (int32_t i = 0; i < kMaxSlots; ++i) {
            if (s.slots[i].occupied && s.slots[i].info.deviceId == devId) {
                existed = true;
                slotIdx = i;
                break;
            }
        }
        if (!existed) {
            slotIdx = FindOrAssignSlotLocked(s, devId, nullptr);
            if (slotIdx >= 0) {
                listChanged = true;
                listSnap = SnapshotDevicesLocked(s);
                listCb = s.onListChanged;
            }
        }
        if (slotIdx < 0) {
            return;
        }

        SlotState& slot = s.slots[slotIdx];
        const uint8_t pressed = (action == GC_BTN_DOWN) ? 1 : 0;
        switch (fieldTag) {
            case 1: slot.frame.a = pressed; break;
            case 2: slot.frame.b = pressed; break;
            case 3: slot.frame.x = pressed; break;
            case 4: slot.frame.y = pressed; break;
            case 5: slot.frame.left_shoulder = pressed; break;
            case 6: slot.frame.right_shoulder = pressed; break;
            case 7:
                if (!slot.hasAnalogLeftTrigger) {
                    slot.frame.left_trigger = pressed ? 1.0f : 0.0f;
                }
                break;
            case 8:
                if (!slot.hasAnalogRightTrigger) {
                    slot.frame.right_trigger = pressed ? 1.0f : 0.0f;
                }
                break;
            case 9: slot.frame.left_thumb = pressed; break;
            case 10: slot.frame.right_thumb = pressed; break;
            case 11: slot.frame.menu = pressed; break;
            case 12: slot.frame.nexus = pressed; break;
            case 13: // ButtonC / View / Select
                slot.frame.view = pressed;
                break;
            case 14: // Nonstandard button: map View/Select (2311 / 314) if received here
                if (rawCode == 2311 || rawCode == 314 || rawCode == 158) {
                    slot.frame.view = pressed;
                } else {
                    return;
                }
                break;
            case 15: // Dpad Up
                if (pressed) slot.dpadBtnMask |= 0x01; else slot.dpadBtnMask &= ~0x01;
                SyncDpadBitsLocked(slot);
                break;
            case 16: // Dpad Down
                if (pressed) slot.dpadBtnMask |= 0x02; else slot.dpadBtnMask &= ~0x02;
                SyncDpadBitsLocked(slot);
                break;
            case 17: // Dpad Left
                if (pressed) slot.dpadBtnMask |= 0x04; else slot.dpadBtnMask &= ~0x04;
                SyncDpadBitsLocked(slot);
                break;
            case 18: // Dpad Right
                if (pressed) slot.dpadBtnMask |= 0x08; else slot.dpadBtnMask &= ~0x08;
                SyncDpadBitsLocked(slot);
                break;
            default:
                return;
        }
        slot.frame.gamepad_index = static_cast<uint8_t>(slotIdx);
        frameCopy = slot.frame;
        stateCb = s.onStateChanged;
    }

    if (listChanged && listCb) {
        listCb(listSnap);
    }
    if (stateCb) {
        stateCb(slotIdx, frameCopy);
    }
}

void OnBtnA(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 1); }
void OnBtnB(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 2); }
void OnBtnX(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 3); }
void OnBtnY(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 4); }
void OnLeftShoulder(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 5); }
void OnRightShoulder(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 6); }
void OnLeftTriggerBtn(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 7); }
void OnRightTriggerBtn(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 8); }
void OnLeftThumbBtn(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 9); }
void OnRightThumbBtn(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 10); }
void OnMenu(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 11); }
void OnHome(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 12); }
void OnBtnC(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 13); }
void OnBtnNonstandard(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 14); }
void OnDpadUp(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 15); }
void OnDpadDown(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 16); }
void OnDpadLeft(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 17); }
void OnDpadRight(const OpaqueButtonEvent* ev) { DispatchButtonEvent(ev, 18); }

void DispatchAxisEvent(const OpaqueAxisEvent* ev, GcAxisSourceType fallbackSource) {
    if (ev == nullptr) {
        return;
    }
    auto& s = State();
    GamepadStateCallback stateCb;
    GamepadListCallback listCb;
    std::vector<PhysicalGamepadInfo> listSnap;
    bool listChanged = false;
    int32_t slotIdx = -1;
    XboxPadInputFrame frameCopy{};

    {
        std::lock_guard<std::mutex> lock(s.mutex);
        if (!s.api.loaded || !s.initialized) {
            return;
        }
        char* rawId = nullptr;
        std::string devId = "default";
        if (s.api.axisEventGetDeviceId(ev, &rawId) == GC_SUCCESS) {
            std::string parsed = ConsumeOwnedCString(rawId);
            if (!parsed.empty()) {
                devId = parsed;
            }
        }
        GcAxisSourceType src = fallbackSource;
        s.api.axisEventGetSourceType(ev, &src);

        bool existed = false;
        for (int32_t i = 0; i < kMaxSlots; ++i) {
            if (s.slots[i].occupied && s.slots[i].info.deviceId == devId) {
                existed = true;
                slotIdx = i;
                break;
            }
        }
        if (!existed) {
            slotIdx = FindOrAssignSlotLocked(s, devId, nullptr);
            if (slotIdx >= 0) {
                listChanged = true;
                listSnap = SnapshotDevicesLocked(s);
                listCb = s.onListChanged;
            }
        }
        if (slotIdx < 0) {
            return;
        }

        SlotState& slot = s.slots[slotIdx];
        if (src == GC_AXIS_LEFT_THUMBSTICK) {
            double x = 0.0, y = 0.0;
            if (s.api.axisEventGetX(ev, &x) == GC_SUCCESS) {
                slot.frame.left_thumb_x = ClampAxis(x);
            }
            if (s.api.axisEventGetY(ev, &y) == GC_SUCCESS) {
                slot.frame.left_thumb_y = ClampAxis(y);
            }
        } else if (src == GC_AXIS_RIGHT_THUMBSTICK) {
            double z = 0.0, rz = 0.0;
            if (s.api.axisEventGetZ(ev, &z) == GC_SUCCESS) {
                slot.frame.right_thumb_x = ClampAxis(z);
            }
            if (s.api.axisEventGetRZ(ev, &rz) == GC_SUCCESS) {
                slot.frame.right_thumb_y = ClampAxis(rz);
            }
        } else if (src == GC_AXIS_LEFT_TRIGGER) {
            double brake = 0.0;
            if (s.api.axisEventGetBrake(ev, &brake) == GC_SUCCESS) {
                slot.hasAnalogLeftTrigger = true;
                slot.frame.left_trigger = ClampTrigger(brake);
            }
        } else if (src == GC_AXIS_RIGHT_TRIGGER) {
            double gas = 0.0;
            if (s.api.axisEventGetGas(ev, &gas) == GC_SUCCESS) {
                slot.hasAnalogRightTrigger = true;
                slot.frame.right_trigger = ClampTrigger(gas);
            }
        } else if (src == GC_AXIS_DPAD) {
            double hx = 0.0, hy = 0.0;
            s.api.axisEventGetHatX(ev, &hx);
            s.api.axisEventGetHatY(ev, &hy);
            uint8_t mask = 0;
            if (hy < -0.5) mask |= 0x01;
            if (hy > 0.5)  mask |= 0x02;
            if (hx < -0.5) mask |= 0x04;
            if (hx > 0.5)  mask |= 0x08;
            slot.dpadHatMask = mask;
            SyncDpadBitsLocked(slot);
        }

        slot.frame.gamepad_index = static_cast<uint8_t>(slotIdx);
        frameCopy = slot.frame;
        stateCb = s.onStateChanged;
    }

    if (listChanged && listCb) {
        listCb(listSnap);
    }
    if (stateCb) {
        stateCb(slotIdx, frameCopy);
    }
}

void OnDpadAxis(const OpaqueAxisEvent* ev) { DispatchAxisEvent(ev, GC_AXIS_DPAD); }
void OnLeftThumbAxis(const OpaqueAxisEvent* ev) { DispatchAxisEvent(ev, GC_AXIS_LEFT_THUMBSTICK); }
void OnRightThumbAxis(const OpaqueAxisEvent* ev) { DispatchAxisEvent(ev, GC_AXIS_RIGHT_THUMBSTICK); }
void OnLeftTriggerAxis(const OpaqueAxisEvent* ev) { DispatchAxisEvent(ev, GC_AXIS_LEFT_TRIGGER); }
void OnRightTriggerAxis(const OpaqueAxisEvent* ev) { DispatchAxisEvent(ev, GC_AXIS_RIGHT_TRIGGER); }

void OnDeviceMonitorEvent(const OpaqueDeviceEvent* ev) {
    if (ev == nullptr) {
        return;
    }
    auto& s = State();
    GamepadListCallback listCb;
    std::vector<PhysicalGamepadInfo> listSnap;
    GamepadStateCallback stateCb;
    int32_t clearedSlot = -1;
    XboxPadInputFrame zeroFrame{};

    {
        std::lock_guard<std::mutex> lock(s.mutex);
        if (!s.api.loaded || !s.initialized) {
            return;
        }
        GcDeviceStatusChangedType changedType = GC_OFFLINE;
        if (s.api.deviceEventGetChangedType(ev, &changedType) != GC_SUCCESS) {
            return;
        }
        OpaqueDeviceInfo* dev = nullptr;
        if (s.api.deviceEventGetDeviceInfo(ev, &dev) != GC_SUCCESS || dev == nullptr) {
            return;
        }
        PhysicalGamepadInfo info = ReadDeviceInfoLocked(s.api, dev);
        s.api.destroyDeviceInfo(&dev);

        if (info.deviceId.empty()) {
            return;
        }

        if (changedType == GC_ONLINE) {
            if (info.deviceType == GC_DEVICE_GAME_PAD) {
                int32_t slot = FindOrAssignSlotLocked(s, info.deviceId, &info);
                OH_LOG_INFO(LOG_APP, "Physical gamepad ONLINE slot=%{public}d name=%{public}s vid=0x%{public}x pid=0x%{public}x",
                    slot, info.name.c_str(), info.vendor, info.product);
            } else {
                return;
            }
        } else {
            for (int32_t i = 0; i < kMaxSlots; ++i) {
                if (s.slots[i].occupied && s.slots[i].info.deviceId == info.deviceId) {
                    OH_LOG_INFO(LOG_APP, "Physical gamepad OFFLINE slot=%{public}d name=%{public}s",
                        i, s.slots[i].info.name.c_str());
                    s.slots[i].occupied = false;
                    s.slots[i].info = PhysicalGamepadInfo{};
                    s.slots[i].hasAnalogLeftTrigger = false;
                    s.slots[i].hasAnalogRightTrigger = false;
                    s.slots[i].dpadBtnMask = 0;
                    s.slots[i].dpadHatMask = 0;
                    ResetFrame(s.slots[i].frame, static_cast<uint8_t>(i));
                    clearedSlot = i;
                    zeroFrame = s.slots[i].frame;
                    break;
                }
            }
        }
        listSnap = SnapshotDevicesLocked(s);
        listCb = s.onListChanged;
        stateCb = s.onStateChanged;
    }

    if (clearedSlot >= 0 && stateCb) {
        stateCb(clearedSlot, zeroFrame);
    }
    if (listCb) {
        listCb(listSnap);
    }
}

void RegisterAllMonitorsLocked(EngineState& s) {
    if (s.monitorsRegistered || !s.api.loaded) {
        return;
    }
    auto& a = s.api;
    if (a.registerDeviceMonitor) a.registerDeviceMonitor(&OnDeviceMonitorEvent);
    if (a.regBtnA) a.regBtnA(&OnBtnA);
    if (a.regBtnB) a.regBtnB(&OnBtnB);
    if (a.regBtnX) a.regBtnX(&OnBtnX);
    if (a.regBtnY) a.regBtnY(&OnBtnY);
    if (a.regBtnC) a.regBtnC(&OnBtnC);
    if (a.regBtnNonstandard) a.regBtnNonstandard(&OnBtnNonstandard);
    if (a.regLeftShoulder) a.regLeftShoulder(&OnLeftShoulder);
    if (a.regRightShoulder) a.regRightShoulder(&OnRightShoulder);
    if (a.regLeftTriggerBtn) a.regLeftTriggerBtn(&OnLeftTriggerBtn);
    if (a.regRightTriggerBtn) a.regRightTriggerBtn(&OnRightTriggerBtn);
    if (a.regLeftThumbBtn) a.regLeftThumbBtn(&OnLeftThumbBtn);
    if (a.regRightThumbBtn) a.regRightThumbBtn(&OnRightThumbBtn);
    if (a.regMenu) a.regMenu(&OnMenu);
    if (a.regHome) a.regHome(&OnHome);
    if (a.regDpadUp) a.regDpadUp(&OnDpadUp);
    if (a.regDpadDown) a.regDpadDown(&OnDpadDown);
    if (a.regDpadLeft) a.regDpadLeft(&OnDpadLeft);
    if (a.regDpadRight) a.regDpadRight(&OnDpadRight);
    if (a.regDpadAxis) a.regDpadAxis(&OnDpadAxis);
    if (a.regLeftThumbAxis) a.regLeftThumbAxis(&OnLeftThumbAxis);
    if (a.regRightThumbAxis) a.regRightThumbAxis(&OnRightThumbAxis);
    if (a.regLeftTriggerAxis) a.regLeftTriggerAxis(&OnLeftTriggerAxis);
    if (a.regRightTriggerAxis) a.regRightTriggerAxis(&OnRightTriggerAxis);
    s.monitorsRegistered = true;
    OH_LOG_INFO(LOG_APP, "GameControllerKit native button & axis monitors registered");
}

void UnregisterAllMonitorsLocked(EngineState& s) {
    if (!s.monitorsRegistered || !s.api.loaded) {
        return;
    }
    auto& a = s.api;
    if (a.unregisterDeviceMonitor) a.unregisterDeviceMonitor();
    if (a.unregBtnA) a.unregBtnA();
    if (a.unregBtnB) a.unregBtnB();
    if (a.unregBtnX) a.unregBtnX();
    if (a.unregBtnY) a.unregBtnY();
    if (a.unregBtnC) a.unregBtnC();
    if (a.unregBtnNonstandard) a.unregBtnNonstandard();
    if (a.unregLeftShoulder) a.unregLeftShoulder();
    if (a.unregRightShoulder) a.unregRightShoulder();
    if (a.unregLeftTriggerBtn) a.unregLeftTriggerBtn();
    if (a.unregRightTriggerBtn) a.unregRightTriggerBtn();
    if (a.unregLeftThumbBtn) a.unregLeftThumbBtn();
    if (a.unregRightThumbBtn) a.unregRightThumbBtn();
    if (a.unregMenu) a.unregMenu();
    if (a.unregHome) a.unregHome();
    if (a.unregDpadUp) a.unregDpadUp();
    if (a.unregDpadDown) a.unregDpadDown();
    if (a.unregDpadLeft) a.unregDpadLeft();
    if (a.unregDpadRight) a.unregDpadRight();
    if (a.unregDpadAxis) a.unregDpadAxis();
    if (a.unregLeftThumbAxis) a.unregLeftThumbAxis();
    if (a.unregRightThumbAxis) a.unregRightThumbAxis();
    if (a.unregLeftTriggerAxis) a.unregLeftTriggerAxis();
    if (a.unregRightTriggerAxis) a.unregRightTriggerAxis();
    s.monitorsRegistered = false;
}

void RescanDevicesLocked(EngineState& s) {
    if (!s.api.loaded) {
        return;
    }
    OpaqueAllDeviceInfos* all = nullptr;
    GcErrorCode rc = s.api.getAllDeviceInfos(&all);
    if (rc != GC_SUCCESS || all == nullptr) {
        OH_LOG_WARN(LOG_APP, "OH_GameDevice_GetAllDeviceInfos rc=%{public}d", static_cast<int32_t>(rc));
        return;
    }

    int32_t count = 0;
    s.api.allDeviceInfosGetCount(all, &count);
    std::vector<PhysicalGamepadInfo> fresh;
    for (int32_t i = 0; i < count; ++i) {
        OpaqueDeviceInfo* dev = nullptr;
        if (s.api.allDeviceInfosGetDeviceInfo(all, i, &dev) == GC_SUCCESS && dev != nullptr) {
            PhysicalGamepadInfo info = ReadDeviceInfoLocked(s.api, dev);
            s.api.destroyDeviceInfo(&dev);
            if (!info.deviceId.empty() && info.deviceType == GC_DEVICE_GAME_PAD) {
                fresh.push_back(info);
            }
        }
    }
    s.api.destroyAllDeviceInfos(&all);

    // Mark offline any slot not present in fresh
    for (int32_t slot = 0; slot < kMaxSlots; ++slot) {
        if (!s.slots[slot].occupied) {
            continue;
        }
        bool stillPresent = false;
        for (const auto& f : fresh) {
            if (f.deviceId == s.slots[slot].info.deviceId) {
                stillPresent = true;
                break;
            }
        }
        if (!stillPresent) {
            s.slots[slot].occupied = false;
            s.slots[slot].info = PhysicalGamepadInfo{};
            ResetFrame(s.slots[slot].frame, static_cast<uint8_t>(slot));
        }
    }
    // Add or update present devices
    for (const auto& f : fresh) {
        FindOrAssignSlotLocked(s, f.deviceId, &f);
    }
    OH_LOG_INFO(LOG_APP, "GameControllerKit rescan found %{public}zu physical gamepad(s)", fresh.size());
}

} // namespace

NativeGamepadEngine& NativeGamepadEngine::Instance() {
    static NativeGamepadEngine instance;
    return instance;
}

NativeGamepadEngine::~NativeGamepadEngine() {
    Shutdown();
}

bool NativeGamepadEngine::Initialize(GamepadListCallback onListChanged, GamepadStateCallback onStateChanged) {
    auto& s = State();
    std::lock_guard<std::mutex> lock(s.mutex);
    s.onListChanged = std::move(onListChanged);
    s.onStateChanged = std::move(onStateChanged);
    if (!LoadGameControllerLibrary(s.api)) {
        s.initialized = false;
        return false;
    }
    s.initialized = true;
    RegisterAllMonitorsLocked(s);
    RescanDevicesLocked(s);
    return true;
}

void NativeGamepadEngine::Shutdown() {
    auto& s = State();
    std::lock_guard<std::mutex> lock(s.mutex);
    UnregisterAllMonitorsLocked(s);
    s.initialized = false;
    s.onListChanged = nullptr;
    s.onStateChanged = nullptr;
}

bool NativeGamepadEngine::IsNativeKitAvailable() const {
    auto& s = State();
    std::lock_guard<std::mutex> lock(s.mutex);
    return s.api.loaded && s.initialized;
}

std::vector<PhysicalGamepadInfo> NativeGamepadEngine::RefreshDevices() {
    auto& s = State();
    std::lock_guard<std::mutex> lock(s.mutex);
    if (s.api.loaded && s.initialized) {
        RescanDevicesLocked(s);
    }
    return SnapshotDevicesLocked(s);
}

std::vector<PhysicalGamepadInfo> NativeGamepadEngine::GetConnectedDevices() const {
    auto& s = State();
    std::lock_guard<std::mutex> lock(s.mutex);
    return SnapshotDevicesLocked(s);
}

XboxPadInputFrame NativeGamepadEngine::GetSlotFrame(int32_t slotIndex) const {
    XboxPadInputFrame out{};
    ResetFrame(out, static_cast<uint8_t>(std::clamp(slotIndex, 0, kMaxSlots - 1)));
    auto& s = State();
    std::lock_guard<std::mutex> lock(s.mutex);
    if (slotIndex >= 0 && slotIndex < kMaxSlots && s.slots[slotIndex].occupied) {
        out = s.slots[slotIndex].frame;
    }
    return out;
}

} // namespace xboxpad
