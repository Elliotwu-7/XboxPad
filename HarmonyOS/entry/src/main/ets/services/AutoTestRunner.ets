import { displaySync } from '@kit.ArkGraphics2D';
import { hilog } from '@kit.PerformanceAnalysisKit';
import xboxpadNative, { NativeHardwareSelfTestReport } from 'libxboxpad_ohos.so';
import { DeviceHelper } from '../common/DeviceHelper';
import { AppSettings, VideoAspectMode, VideoHdrToneMode, VideoSharpeningLevel } from '../model/XboxModels';
import { AppStore } from '../store/AppStore';
import { StreamSessionManager } from './StreamSessionManager';

const LOG_DOMAIN: number = 0x3219;
const LOG_TAG: string = 'XboxPadAutoTest';

interface SingleTestResult {
  name: string;
  passed: boolean;
  detail: string;
}

/**
 * In-app end-to-end automated test suite triggered exclusively via:
 *   hdc shell aa start -a EntryAbility -b com.xbox.pad --pb autotest true
 *
 * Exercises every critical subsystem on the live device/emulator:
 * - Form factor & adaptive breakpoint layout
 * - Hardware capability probing (AVCodec, GPU, GLES3, FP16, XEngine, DisplayHz)
 * - Real H.264 Annex-B decode -> OH_NativeImage zero-copy OES -> GLES3 7-shader
 *   Bidirectional Optical-Flow midpoint synthesis & static HUD lock + CAS/Deband/HDR
 * - OH_NativeVSync + ArkTS DisplaySync 120Hz high-refresh rate lock
 * - OH_AudioCodec Opus + OHAudio FAST game stream lifecycle
 * - Live video enhancement hot-toggle & SecureSyncStore persistence
 * - Cross-device encrypted sync code roundtrip (XBPAD1:...)
 * - Live Microsoft OAuth2 Device Code HTTPS endpoint verification
 */
export class AutoTestRunner {
  private static running: boolean = false;

  static async runAll(): Promise<void> {
    if (AutoTestRunner.running) {
      return;
    }
    AutoTestRunner.running = true;

    const results: Array<SingleTestResult> = [];
    const record = (name: string, passed: boolean, detail: string) => {
      results.push({ name, passed, detail });
      hilog.warn(
        LOG_DOMAIN,
        LOG_TAG,
        '[AUTOTEST] %{public}s %{public}s | %{public}s',
        passed ? 'PASS' : 'FAIL',
        name,
        detail
      );
    };

    const form = DeviceHelper.getFormFactor();
    const formLabel = DeviceHelper.getFormFactorLabel();
    hilog.warn(LOG_DOMAIN, LOG_TAG, '[AUTOTEST_START] form=%{public}s label=%{public}s', form, formLabel);

    const store = AppStore.getInstance();

    // T1: Device form factor & responsive breakpoint mapping
    try {
      const bpSm = DeviceHelper.computeBreakpoint(390);
      const bpMd = DeviceHelper.computeBreakpoint(720);
      const bpLg = DeviceHelper.computeBreakpoint(1280);
      const ok = (form === '2in1' || form === 'tablet' || form === 'phone') &&
        bpSm === 'sm' && bpMd === 'md' && bpLg === 'lg';
      record('T1_DeviceFormFactor', ok, `form=${form}(${formLabel}) bp=${bpSm}/${bpMd}/${bpLg}`);
    } catch (e) {
      record('T1_DeviceFormFactor', false, String(e));
    }

    // T2: Hardware capability probe (AVCodec + EGL/GLES3 + GPU + XEngine + DisplayHz)
    try {
      const caps = StreamSessionManager.getHardwareCapabilities();
      const ok = caps.gles3Available &&
        caps.gpuRenderer.length > 0 &&
        caps.hwDecoderName.length > 0 &&
        caps.displayRefreshHz >= 30;
      record(
        'T2_HardwareProbe',
        ok,
        `vdec=${caps.hwDecoderName}(hw=${caps.hwDecoderAvailable},ll=${caps.hwLowLatencySupported}) ` +
        `gpu=${caps.gpuRenderer} fp16=${caps.floatFlowSupported} xeg=${caps.xengineSpatialAvailable} ` +
        `fg=${caps.hmsFrameGenAvailable} dispHz=${caps.displayRefreshHz}`
      );
    } catch (e) {
      record('T2_HardwareProbe', false, String(e));
    }

    // T3 + T4 + T6: Native C++ Real Pipeline Self-Test
    let nativeReport: NativeHardwareSelfTestReport | null = null;
    try {
      nativeReport = xboxpadNative.runHardwareSelfTest();
      const t3Ok = nativeReport.eglGles3Ok &&
        nativeReport.shadersOk &&
        nativeReport.nativeImageOk &&
        nativeReport.videoDecoderOk &&
        nativeReport.decodedFrames >= 2;
      record(
        'T3_NativeVideoDecodeZeroCopy',
        t3Ok,
        `vdec=${nativeReport.decoderName}(hw=${nativeReport.hwDecoderUsed}) frames=${nativeReport.decodedFrames} ` +
        `decodeMs=${nativeReport.decodeMs.toFixed(2)} bar0=${nativeReport.frame0BarCenterX.toFixed(1)} ` +
        `bar1=${nativeReport.frame1BarCenterX.toFixed(1)} shaders=${nativeReport.shadersOk} ` +
        `nativeImage=${nativeReport.nativeImageOk}`
      );

      const t4Ok = nativeReport.opticalFlowOk && nativeReport.hudLockOk;
      record(
        'T4_GpuOpticalFlowInterp',
        t4Ok,
        `fp16=${nativeReport.floatFlowUsed} gpuFlowMs=${nativeReport.gpuFlowMs.toFixed(2)} ` +
        `midX=${nativeReport.interpBarCenterX.toFixed(1)}(target=256.0) ` +
        `midLuma=${nativeReport.interpMidpointLuma.toFixed(0)} ghostLuma=${nativeReport.interpGhostEdgeLuma.toFixed(0)} ` +
        `hudLuma=${nativeReport.staticHudLuma.toFixed(0)} hudLock=${nativeReport.hudLockOk}`
      );

      record(
        'T6_AudioOpusFastEngine',
        nativeReport.audioEngineOk,
        `OH_AudioCodec(Opus)+OHAudio(GAME/FAST) lifecycle ok=${nativeReport.audioEngineOk}`
      );
    } catch (e) {
      record('T3_NativeVideoDecodeZeroCopy', false, String(e));
      record('T4_GpuOpticalFlowInterp', false, String(e));
      record('T6_AudioOpusFastEngine', false, String(e));
    }

    // T5: Native VSync + ArkTS DisplaySync 120Hz High-Refresh Request
    try {
      const dsTicks = await AutoTestRunner.testArkTsDisplaySync();
      const nativeVsyncOk = nativeReport ? nativeReport.nativeVSyncOk : false;
      const vsyncHz = nativeReport ? nativeReport.measuredVSyncHz : 0;
      const ok = nativeVsyncOk && dsTicks >= 2;
      record(
        'T5_VSyncAndDisplaySync',
        ok,
        `nativeVSync=${nativeVsyncOk}(${vsyncHz.toFixed(1)}Hz) arkDisplaySyncTicks=${dsTicks}`
      );
    } catch (e) {
      record('T5_VSyncAndDisplaySync', false, String(e));
    }

    // T7: Live video enhancement hot-toggle + Preferences persistence roundtrip
    try {
      const backup = store.settings.clone();
      const modes: Array<number> = [
        VideoSharpeningLevel.OFF,
        VideoSharpeningLevel.LIGHT,
        VideoSharpeningLevel.MEDIUM,
        VideoSharpeningLevel.STRONG
      ];
      const hdrModes: Array<number> = [
        VideoHdrToneMode.OFF,
        VideoHdrToneMode.NATURAL,
        VideoHdrToneMode.VIVID,
        VideoHdrToneMode.CINEMA
      ];
      const aspects: Array<string> = [VideoAspectMode.FIT, VideoAspectMode.STRETCH, VideoAspectMode.FILL];
      for (let i = 0; i < 4; i++) {
        const s = backup.clone();
        s.sharpeningLevel = modes[i];
        s.hdrToneMode = hdrModes[i];
        s.frameInterpolationEnabled = (i % 2 === 0);
        s.debandingEnabled = (i % 2 === 1);
        s.aspectMode = aspects[i % aspects.length];
        s.targetFrameRate = i === 3 ? 144 : 120;
        store.streamManager.applyVideoEnhancement(s);
      }
      // Verify Preferences save & load roundtrip
      const probeSet = backup.clone();
      probeSet.targetFrameRate = 144;
      probeSet.sharpeningLevel = VideoSharpeningLevel.STRONG;
      probeSet.hdrToneMode = VideoHdrToneMode.CINEMA;
      store.store.saveSettings(probeSet);
      const reloaded = store.store.loadSettings();
      const persistOk = reloaded.targetFrameRate === 144 &&
        reloaded.sharpeningLevel === VideoSharpeningLevel.STRONG &&
        reloaded.hdrToneMode === VideoHdrToneMode.CINEMA;
      // Restore original settings cleanly
      store.store.saveSettings(backup);
      store.streamManager.applyVideoEnhancement(backup);
      record('T7_EnhancementHotToggleAndPersist', persistOk, `hotToggle4x=true persistRoundtrip=${persistOk}`);
    } catch (e) {
      record('T7_EnhancementHotToggleAndPersist', false, String(e));
    }

    // T8: Cross-device encrypted sync code roundtrip (XBPAD1:...)
    try {
      const sample = new AppSettings();
      sample.customIceUrl = 'turn:relay.example.test:3478';
      sample.resolution = 1081;
      sample.latencyProfileMs = 80;
      const code = store.store.exportPortableSyncCode('union-test-001', null, 'AutoTestPlayer', sample);
      const parsed = store.store.importPortableSyncCode(code);
      const ok = code.startsWith('XBPAD1:') &&
        parsed !== null &&
        parsed.gamertag === 'AutoTestPlayer' &&
        parsed.customIceUrl === 'turn:relay.example.test:3478' &&
        parsed.resolution === 1081;
      record('T8_CrossDeviceSyncCode', ok, `codeLen=${code.length} gamertag=${parsed ? parsed.gamertag : 'null'}`);
    } catch (e) {
      record('T8_CrossDeviceSyncCode', false, String(e));
    }

    // T9: Live Microsoft OAuth2 Device Code HTTPS check
    try {
      const dc = await store.xboxAuthService.requestDeviceCode();
      const ok = dc.userCode.length >= 6 && dc.verificationUri.startsWith('https://');
      record('T9_MicrosoftOAuthHttps', ok, `userCode=${dc.userCode} uri=${dc.verificationUri}`);
    } catch (e) {
      record('T9_MicrosoftOAuthHttps', false, String(e));
    }

    let passedCount = 0;
    let failedCount = 0;
    for (let i = 0; i < results.length; i++) {
      if (results[i].passed) {
        passedCount += 1;
      } else {
        failedCount += 1;
      }
    }

    hilog.warn(
      LOG_DOMAIN,
      LOG_TAG,
      '[AUTOTEST_SUMMARY] form=%{public}s passed=%{public}d failed=%{public}d total=%{public}d ' +
      'decodeMs=%{public}s gpuFlowMs=%{public}s barMid=%{public}s hudLuma=%{public}s vsyncHz=%{public}s',
      form,
      passedCount,
      failedCount,
      results.length,
      nativeReport ? nativeReport.decodeMs.toFixed(2) : '-1',
      nativeReport ? nativeReport.gpuFlowMs.toFixed(2) : '-1',
      nativeReport ? nativeReport.interpBarCenterX.toFixed(1) : '-1',
      nativeReport ? nativeReport.staticHudLuma.toFixed(0) : '0',
      nativeReport ? nativeReport.measuredVSyncHz.toFixed(1) : '0'
    );

    AutoTestRunner.running = false;
  }

  private static testArkTsDisplaySync(): Promise<number> {
    return new Promise<number>((resolve) => {
      let ticks = 0;
      let finished = false;
      let sync: displaySync.DisplaySync | null = null;
      const done = () => {
        if (finished) {
          return;
        }
        finished = true;
        if (sync) {
          try {
            sync.stop();
          } catch (_) {
            // Ignore
          }
          sync = null;
        }
        resolve(ticks);
      };

      try {
        sync = displaySync.create();
        const range: ExpectedFrameRateRange = { expected: 120, min: 60, max: 120 };
        sync.setExpectedFrameRateRange(range);
        sync.on('frame', () => {
          ticks += 1;
          if (ticks >= 4) {
            done();
          }
        });
        sync.start();
        setTimeout(() => {
          done();
        }, 450);
      } catch (_) {
        done();
      }
    });
  }
}
