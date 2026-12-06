# Xboxpad · HarmonyOS NEXT 原生客户端（PC / 平板 / 手机）

- **应用名称**：`Xboxpad`
- **包名（Bundle Name）**：`com.xbox.pad`
- **支持设备形态**：鸿蒙 PC (`2in1`)、鸿蒙平板 (`tablet`)、鸿蒙手机 (`phone`)
- **最低系统要求**：HarmonyOS 5.0.0 (API 12+)
- **核心架构**：`ArkTS (ArkUI)` + `C++ N-API (AVCodec 硬解 / OHAudio FAST Opus)` + 共享 `RustCore` WebRTC 加速内核

---

## 核心特性

1. **三端原生响应式适配**：
   - **鸿蒙 PC (`2in1`)**：左侧完整导航栏、多列卡片网格、原生键鼠模拟手柄 / 原生 Xbox 键鼠直通、点击画面自动隐藏鼠标（`Esc` 释放并呼出快捷栏）、游玩时自动隐藏顶部悬浮条。
   - **鸿蒙平板 (`tablet`)**：自适应紧凑侧边栏、3 列云游戏海报墙、支持分屏与悬浮窗、实体手柄 + 触控虚拟手柄随时切换。
   - **鸿蒙手机 (`phone`)**：底部悬浮导航、横屏沉浸式串流、多点触控虚拟手柄与线性马达震动反馈。
2. **原生硬件解码、GPU 双向光流硬件插帧与超分增强**：
   - 复用本仓库优化过的 `RustCore`（零漂移 TWCC、RFC 3550 精准 RR、RTT 感知智能 NACK、Linux/OHOS `DSCP AF41 + SO_PRIORITY=5` Wi-Fi WMM AC_VI 优先级、内置/自建 STUN+TURN 穿透）。
   - 视频管线优先显式绑定 `AVCodecKit` 硬件 H.264 解码器（`OH_AVCodec_GetCapabilityByCategory(..., HARDWARE)` + `OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY` 低延迟模式），经 `OH_NativeImage` 零拷贝直入 OpenGL ES 3.0 `GL_TEXTURE_EXTERNAL_OES` 纹理，零 CPU 内存拷贝。
   - **GPU 双向光流硬件插帧引擎（`gpu_renderer.cpp`）**：由 `OH_NativeVSync` + ArkTS `displaySync` 锁定 90/120/144Hz 高刷驱动，采用单调前向连续相位 PLL + 4 级金字塔双向光流（`±96px @ 1080p` 搜索）+ 前后向遮挡一致性校验 + 静态 HUD 防抖锁定 + 场景切换保护。
   - **画质增强**：支持华为 **XEngine GPU 空间超分**（动态探测 `libxengine.so` `XEG_spatial_upscale`，麒麟硬件自动生效）、**AMD FidelityFX CAS 自适应锐化**、**Auto-HDR 电影感调色** 与 **8-bit 暗场去色带 (Debanding)**。
   - 音频管线采用 `OH_AudioCodec`（`audio/opus`）+ `OHAudio` `AUDIOSTREAM_USAGE_GAME` + `AUDIOSTREAM_LATENCY_MODE_FAST`。
3. **华为账号登录 & 多端登录信息同步**：
   - 集成 `@kit.AccountKit`（`HuaweiIDProvider`）一键登录华为账号（`client_id` / `app_id` 已在 `entry/src/main/module.json5` 配置为 `6917623654722862730`）。
   - 集成 `@kit.AssetStoreKit`（`SyncType.THIS_DEVICE | SyncType.TRUSTED_ACCOUNT`）将微软 Xbox OAuth 登录凭证、自定义 STUN/TURN 加速节点、画质与收藏列表端到端加密同步到同一华为账号下的鸿蒙 PC / 平板 / 手机。
   - 额外支持 `XBPAD1:...` 跨设备同步码手动导入导出。

---

## 本地编译与运行步骤

### 1. 环境准备
- 安装 **DevEco Studio 5.0+**（自带 HarmonyOS NEXT API 12+ SDK / Native NDK / `hvigorw` / `ohpm`）
- 安装 Rust（`rustup`）

### 2. 编译 RustCore 鸿蒙静态库（`arm64-v8a` + `x86_64`）
在仓库根目录运行：

```bash
chmod +x scripts/build-rust-ohos.sh
./scripts/build-rust-ohos.sh
```

> 若需注入内置中继加速节点，可在运行前导出 `XBOXPAD_BUILTIN_ICE_NODES` / `XBOXPAD_BUILTIN_TURN_USER` / `XBOXPAD_BUILTIN_TURN_PASS`。
> 若 DevEco Studio 未安装在默认路径，可指定 `OHOS_NDK_HOME=/path/to/openharmony/native`。

产物会自动拷贝到：
- `HarmonyOS/entry/src/main/cpp/libs/arm64-v8a/libxboxpad_nano.a`
- `HarmonyOS/entry/src/main/cpp/libs/x86_64/libxboxpad_nano.a`

### 3. AppGallery Connect 与签名配置（华为账号登录必需）
1. 本地 `agconnect-services.json` 已放置于：
   - `HarmonyOS/AppScope/resources/rawfile/agconnect-services.json`
   - `HarmonyOS/entry/src/main/resources/rawfile/agconnect-services.json`
   （两者均已写入 `.gitignore`，不会误推到公开 GitHub 仓库。）
2. 用 DevEco Studio 打开 `HarmonyOS/` 目录，进入 **File → Project Structure → Signing Configs** 配置你在 AGC 为 `com.xbox.pad` 申请的调试/发布证书（`.p12` / `.cer` / `.p7b`），并确保在 AGC 控制台已配置对应证书的 **SHA-256 指纹** 以及开启 **Account Kit** 权限。
3. 选择目标设备（鸿蒙手机 / 平板 / PC 2in1 或模拟器）点击 **Run** 即可构建并运行。
