#ifndef XBOXPAD_OHOS_GPU_RENDERER_H
#define XBOXPAD_OHOS_GPU_RENDERER_H

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <mutex>
#include <string>
#include <thread>

#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <native_image/native_image.h>
#include <native_vsync/native_vsync.h>
#include <native_window/external_window.h>

namespace xboxpad {

struct VideoEnhancementConfig {
    bool hardwareDecodePreferred = true;
    bool frameInterpolationEnabled = true;
    int32_t targetFrameRate = 120;      // 60 / 90 / 120 / 144
    int32_t sharpeningLevel = 1;        // 0=off, 1=light, 2=medium, 3=strong
    int32_t hdrToneMode = 0;            // 0=off, 1=natural, 2=vivid, 3=cinema
    bool xengineUpscalingEnabled = true;
    bool debandingEnabled = true;
    int32_t aspectMode = 0;             // 0=fit, 1=stretch, 2=fill
};

struct HardwareCapabilities {
    bool hwDecoderAvailable = false;
    bool hwLowLatencySupported = false;
    std::string hwDecoderName;
    std::string gpuVendor;
    std::string gpuRenderer;
    std::string gpuVersion;
    bool gles3Available = false;
    bool floatFlowSupported = false;
    bool xengineSpatialAvailable = false;
    bool hmsFrameGenAvailable = false;
    bool vpeDetailEnhancerAvailable = false;
    bool nativeVSyncAvailable = true;
    double detectedDisplayHz = 60.0;
};

struct GpuRenderTelemetry {
    double displayFps = 0.0;
    double displayHz = 60.0;
    bool interpolationActive = false;
    bool xengineActive = false;
    uint64_t presentedFrames = 0;
    uint64_t interpolatedFrames = 0;
    std::string accelBackend;
};

struct HardwareSelfTestReport {
    bool allPassed = false;
    bool eglGles3Ok = false;
    bool shadersOk = false;
    bool nativeImageOk = false;
    bool videoDecoderOk = false;
    bool opticalFlowOk = false;
    bool hudLockOk = false;
    bool nativeVSyncOk = false;
    bool audioEngineOk = false;
    bool hwDecoderUsed = false;
    bool floatFlowUsed = false;
    std::string decoderName;
    std::string gpuRenderer;
    int32_t decodedFrames = 0;
    double decodeMs = -1.0;
    double gpuFlowMs = -1.0;
    double frame0BarCenterX = -1.0;
    double frame1BarCenterX = -1.0;
    double interpBarCenterX = -1.0;
    double interpMidpointLuma = 0.0;
    double interpGhostEdgeLuma = 0.0;
    double staticHudLuma = 0.0;
    double measuredVSyncHz = 0.0;
    std::string detail;
};

/// Zero-copy HarmonyOS EGL + OpenGL ES 3.0 + OH_NativeImage + OH_NativeVSync video pipeline.
///
/// Architecture:
/// 1. OH_VideoDecoder renders hardware-decoded H.264 frames directly into `OH_NativeImage`
///    (zero-copy DMA-BUF -> `GL_TEXTURE_EXTERNAL_OES`).
/// 2. Dedicated GPU thread ingests frames into a 4-slot full-resolution RGBA texture ring.
/// 3. `OH_NativeVSync` drives a monotonic forward continuous-phase PLL across `[anchorPrev -> anchorNext]`.
/// 4. 4-pass GLES 3.0 Bidirectional Pyramid Optical Flow synthesizes crisp fractional-phase frames
///    with Forward-Backward occlusion consistency, static HUD lock, and scene-cut guard.
/// 5. Final present pass applies AMD FidelityFX CAS adaptive sharpening, 8-bit rotated-ring debanding,
///    Auto-HDR filmic tone mapping, and optional Huawei XEngine (`libxengine.so`) GPU spatial upscaling.
class GpuVideoRenderer {
public:
    GpuVideoRenderer();
    ~GpuVideoRenderer();

    GpuVideoRenderer(const GpuVideoRenderer&) = delete;
    GpuVideoRenderer& operator=(const GpuVideoRenderer&) = delete;

    /// Probe hardware codec, GPU/GLES3, XEngine, HMS Frame Generation, and VPE capabilities safely.
    static HardwareCapabilities ProbeHardwareCapabilities();

    /// Run a full live hardware + GPU pipeline self-test (OH_VideoDecoder H.264 -> OH_NativeImage ->
    /// GLES3 7-shader Bidirectional Optical-Flow midpoint + HUD lock + CAS/Deband/HDR + OH_NativeVSync).
    static HardwareSelfTestReport RunHardwareSelfTest();

    /// Start dedicated EGL/GLES3 render thread attached to the XComponent display window.
    /// Returns true if GPU pipeline initialized and `GetDecoderInputWindow()` is ready.
    bool AttachDisplayWindow(OHNativeWindow* displayWindow, int32_t videoWidth, int32_t videoHeight);

    /// Stop render thread and release all GPU, NativeImage, and NativeVSync resources.
    /// Caller MUST destroy/stop OH_VideoDecoder BEFORE calling DetachDisplayWindow().
    void DetachDisplayWindow();

    /// Returns the OHNativeWindow owned by OH_NativeImage to hand to OH_VideoDecoder_SetSurface().
    OHNativeWindow* GetDecoderInputWindow() const;

    /// Notify renderer of decoded stream resolution changes.
    void UpdateVideoSize(int32_t width, int32_t height);

    /// Reset frame queue & PLL anchors when starting a new stream or after reconnect.
    void ResetStreamState();

    /// Live-update enhancement parameters (interpolation, sharpening, HDR, XEngine, debanding, aspect).
    void UpdateEnhancementConfig(const VideoEnhancementConfig& config);

    /// Read current enhancement configuration.
    VideoEnhancementConfig GetEnhancementConfig() const;

    /// Read live rendering & interpolation telemetry.
    GpuRenderTelemetry GetTelemetry() const;

    bool IsRunning() const;

private:
    struct FrameSlot {
        GLuint texture = 0;
        GLuint fbo = 0;
        int32_t width = 0;
        int32_t height = 0;
    };

    struct QueuedFrame {
        int slotIndex = -1;
        double arrivedSec = 0.0;
    };

    struct XEngineFuncs {
        void* handle = nullptr;
        const GLubyte* (*getString)(GLenum name) = nullptr;
        void (*setParam)(GLenum pname, GLvoid* param) = nullptr;
        void (*render)(GLuint inputTexture) = nullptr;
        bool spatialSupported = false;
    };

    static void OnNativeImageFrameAvailable(void* context);
    static void OnNativeVSyncCallback(long long timestampNs, void* data);

    void RenderThreadMain(OHNativeWindow* displayWindow, int32_t initialVideoW, int32_t initialVideoH);
    bool InitEglAndShaders(OHNativeWindow* displayWindow);
    void ShutdownEglAndResources();
    void LoadXEngineFunctions();

    bool EnsureFramePool(int32_t width, int32_t height);
    bool EnsureOpticalFlowTargets(int32_t width, int32_t height);
    bool EnsureXEngineTarget(int32_t width, int32_t height);
    void DestroyFramePool();
    void DestroyOpticalFlowTargets();
    void DestroyXEngineTarget();

    void IngestPendingDecoderFrames();
    void StepPllAndPresent(double nowSec, bool isVSyncTick);
    void RunOpticalFlow(int prevSlot, int currSlot, uint64_t pairSerial);
    void RenderPresentPass(
        int currSlot,
        int prevSlot,
        bool interpolated,
        float phase,
        const VideoEnhancementConfig& cfg,
        int32_t surfaceW,
        int32_t surfaceH
    );

    GLuint CompileProgram(const char* vsSrc, const char* fsSrc, const char* label);
    void RequestNextVSync();

    // Sync & lifecycle
    mutable std::mutex stateMutex_;
    std::condition_variable wakeCv_;
    std::thread renderThread_;
    std::atomic<bool> running_{false};
    std::atomic<bool> stopRequested_{false};
    bool initDone_ = false;
    bool initSuccess_ = false;

    std::atomic<bool> frameAvailableFlag_{false};
    std::atomic<bool> vsyncTickFlag_{false};
    std::atomic<int64_t> lastVSyncTimestampNs_{0};
    std::atomic<bool> resetRequested_{false};
    std::atomic<bool> redrawRequested_{false};

    int32_t videoWidth_ = 1920;
    int32_t videoHeight_ = 1080;
    VideoEnhancementConfig config_{};

    // EGL / NativeImage / NativeVSync (owned strictly by render thread except decoderInputWindow_ read)
    EGLDisplay eglDisplay_ = EGL_NO_DISPLAY;
    EGLContext eglContext_ = EGL_NO_CONTEXT;
    EGLSurface eglSurface_ = EGL_NO_SURFACE;
    EGLConfig eglConfig_ = nullptr;

    GLuint oesTexture_ = 0;
    OH_NativeImage* nativeImage_ = nullptr;
    OHNativeWindow* decoderInputWindow_ = nullptr;
    OH_NativeVSync* nativeVSync_ = nullptr;
    bool vsyncRequested_ = false;

    // Shaders & VAO
    GLuint quadVao_ = 0;
    GLuint quadVbo_ = 0;
    GLuint progOesBlit_ = 0;
    GLuint progDownsample_ = 0;
    GLuint progCoarseFlow_ = 0;
    GLuint progFineFlow_ = 0;
    GLuint progSmoothFlow_ = 0;
    GLuint progPresentReal_ = 0;
    GLuint progPresentInterp_ = 0;
    bool oesProgIsEs2_ = false;

    // Frame pool (4 slots: anchorPrev, anchorNext, plus up to 2 queued/incoming slots)
    static constexpr int kFramePoolSize = 4;
    FrameSlot framePool_[kFramePoolSize]{};
    int32_t poolWidth_ = 0;
    int32_t poolHeight_ = 0;
    int nextWriteSlot_ = 0;

    // Optical flow pyramid & motion vector textures
    bool useFloatFlow_ = false;
    int32_t flowSrcWidth_ = 0;
    int32_t flowSrcHeight_ = 0;
    int32_t l1Width_ = 0;
    int32_t l1Height_ = 0;
    int32_t l2Width_ = 0;
    int32_t l2Height_ = 0;
    int32_t fineWidth_ = 0;
    int32_t fineHeight_ = 0;

    GLuint texPrevL1_ = 0, fboPrevL1_ = 0;
    GLuint texCurrL1_ = 0, fboCurrL1_ = 0;
    GLuint texPrevL2_ = 0, fboPrevL2_ = 0;
    GLuint texCurrL2_ = 0, fboCurrL2_ = 0;
    GLuint texCoarseFwd_ = 0, fboCoarseFwd_ = 0;
    GLuint texCoarseBwd_ = 0, fboCoarseBwd_ = 0;
    GLuint texFineFlow_ = 0, fboFineFlow_ = 0;
    GLuint texSmoothFlow_ = 0, fboSmoothFlow_ = 0;
    uint64_t cachedFlowPairSerial_ = 0;

    // Optional Huawei XEngine spatial upscaling intermediate target
    XEngineFuncs xengine_{};
    GLuint xegInputTex_ = 0;
    GLuint xegInputFbo_ = 0;
    int32_t xegWidth_ = 0;
    int32_t xegHeight_ = 0;

    // Monotonic Continuous-Phase PLL state (render thread only)
    std::deque<QueuedFrame> pacedQueue_;
    int anchorPrevSlot_ = -1;
    int anchorNextSlot_ = -1;
    double anchorNextArrivedSec_ = 0.0;
    uint64_t anchorPairSerial_ = 0;
    bool lastRenderedWasAnchorNext_ = true;
    double interpPhaseAccum_ = 1.0;
    double sourceFrameIntervalSec_ = 1.0 / 60.0;
    double lastFrameArrivalSec_ = 0.0;
    double lastRealDisplaySec_ = 0.0;
    double lastDisplayTickSec_ = 0.0;
    double smoothedDisplayHz_ = 60.0;
    double lastInterpRenderSec_ = 0.0;

    // Telemetry
    double fpsWindowStartSec_ = 0.0;
    int fpsWindowFrames_ = 0;
    std::atomic<double> measuredDisplayFps_{0.0};
    std::atomic<double> measuredDisplayHz_{60.0};
    std::atomic<bool> interpolationActive_{false};
    std::atomic<bool> xengineActive_{false};
    std::atomic<uint64_t> presentedFrames_{0};
    std::atomic<uint64_t> interpolatedFrames_{0};
    std::string accelBackendLocked_ = "GLES3 GPU";
};

} // namespace xboxpad

#endif // XBOXPAD_OHOS_GPU_RENDERER_H
