package site.lynkco.xboxpad.z10

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import site.lynkco.xboxpad.z10.input.GamepadController
import site.lynkco.xboxpad.z10.model.AppSettings
import site.lynkco.xboxpad.z10.model.AuthTokenUtils
import site.lynkco.xboxpad.z10.model.GamepadInputState
import site.lynkco.xboxpad.z10.model.OAuthUserToken
import site.lynkco.xboxpad.z10.model.StreamResolution
import site.lynkco.xboxpad.z10.model.StreamingRegion
import site.lynkco.xboxpad.z10.model.StreamingTokenBundle
import site.lynkco.xboxpad.z10.model.XboxConsole
import site.lynkco.xboxpad.z10.model.XstsTokenData
import site.lynkco.xboxpad.z10.services.DrivingRestrictionGuard
import site.lynkco.xboxpad.z10.services.StreamSessionManager

class XboxPadUnitTest {

    @Test
    fun authTokenUtilsValidatesTokensAndResolvesRegions() {
        val now = 1_700_000_000_000L
        val validOAuth = OAuthUserToken("acc", "ref", "scope", now + 120_000L)
        val expiringOAuth = OAuthUserToken("acc", "ref", "scope", now + 30_000L)
        assertTrue(AuthTokenUtils.isOAuthTokenValid(validOAuth, now))
        assertFalse(AuthTokenUtils.isOAuthTokenValid(expiringOAuth, now))

        val xsts = XstsTokenData("tok123", "uhs999", "xid42", now + 300_000L)
        assertTrue(AuthTokenUtils.isXstsTokenValid(xsts, now))
        assertEquals("XBL3.0 x=uhs999;tok123", AuthTokenUtils.formatXblAuthHeader(xsts))

        val bundle = StreamingTokenBundle(
            gsToken = "gs-abc",
            market = "JP",
            durationInSeconds = 14400,
            createdAtMs = now,
            regions = listOf(
                StreamingRegion("JapanEast", "https://jpe.core.gssv-play-prod.xboxlive.com", false),
                StreamingRegion("KoreaCentral", "https://krc.core.gssv-play-prod.xboxlive.com", true)
            ),
            offering = "xgpuweb",
            resolvedRegionIP = "133.130.100.1"
        )
        assertTrue(AuthTokenUtils.isStreamingBundleValid(bundle, now))
        assertEquals(
            "https://jpe.core.gssv-play-prod.xboxlive.com",
            AuthTokenUtils.resolveStreamingBaseUri(bundle, "JapanEast")
        )
        assertEquals(
            "https://krc.core.gssv-play-prod.xboxlive.com",
            AuthTokenUtils.resolveStreamingBaseUri(bundle, "")
        )
    }

    @Test
    fun gamepadMergeHandlesSwitchSwapComboNexusAndDeadzone() {
        val raw = GamepadInputState(
            gamepadIndex = 0,
            a = true,
            x = true,
            view = true,
            menu = true,
            leftThumbX = 0.03f,
            leftThumbY = -0.85f,
            rightTrigger = 0.7f
        )
        val virtual = GamepadInputState(gamepadIndex = 0, leftThumbX = 0.5f)
        val out = GamepadController.mergeRawAndVirtual(
            raw = raw,
            virtual = virtual,
            swapNintendo = true,
            comboNexus = true,
            deadzone = 0.06f
        )
        // A/B and X/Y swapped
        assertFalse(out.a)
        assertTrue(out.b)
        assertFalse(out.x)
        assertTrue(out.y)
        // View + Menu triggered Nexus and cleared View/Menu conflict
        assertTrue(out.nexus)
        assertFalse(out.view)
        assertFalse(out.menu)
        // Virtual stick stronger than raw deadzone value; raw Y preserved
        assertEquals(0.5f, out.leftThumbX, 0.001f)
        assertEquals(-0.85f, out.leftThumbY, 0.001f)
        assertEquals(0.7f, out.rightTrigger, 0.001f)
    }

    @Test
    fun drivingRestrictionGuardMatchesZ10FourStates() {
        assertFalse(DrivingRestrictionGuard.isRestrictedState(0))
        assertFalse(DrivingRestrictionGuard.isRestrictedState(1))
        assertTrue(DrivingRestrictionGuard.isRestrictedState(2))
        assertTrue(DrivingRestrictionGuard.isRestrictedState(3))
    }

    @Test
    fun relayProbeJsonParserExtractsSafeDisplayFields() {
        val json = """
            [
              {"index":1,"location":"中国 · 广州主节点","rttMs":18,"reachable":true,"isBuiltIn":true,"transport":"UDP"},
              {"index":2,"location":"自建节点 #2","rttMs":-1,"reachable":false,"isBuiltIn":false,"transport":""}
            ]
        """.trimIndent()
        val parsed = StreamSessionManager.parseRelayProbeJson(json)
        assertEquals(2, parsed.size)
        assertEquals("中国 · 广州主节点", parsed[0].location)
        assertEquals(18L, parsed[0].rttMs)
        assertTrue(parsed[0].reachable)
        assertTrue(parsed[0].isBuiltIn)
        assertEquals("UDP", parsed[0].transport)
        assertEquals("内置加速", StreamSessionManager.relayNodeBadgeLabel(parsed[0].isBuiltIn))
        assertFalse(parsed[1].reachable)
        assertFalse(parsed[1].isBuiltIn)
        assertEquals("自定义", StreamSessionManager.relayNodeBadgeLabel(parsed[1].isBuiltIn))
    }

    @Test
    fun relayProbeTargetArgPrioritizesCustomThenBuiltInThenFallback() {
        assertEquals(
            "stun:custom.example:3478",
            StreamSessionManager.resolveProbeTargetArg("  stun:custom.example:3478 ", true, true)
        )
        assertEquals(
            "",
            StreamSessionManager.resolveProbeTargetArg("", useBuiltInRelay = true, hasBuiltInIce = true)
        )
        assertEquals(
            StreamSessionManager.PUBLIC_STUN_FALLBACK,
            StreamSessionManager.resolveProbeTargetArg("", useBuiltInRelay = false, hasBuiltInIce = true)
        )
        assertEquals(
            StreamSessionManager.PUBLIC_STUN_FALLBACK,
            StreamSessionManager.resolveProbeTargetArg("", useBuiltInRelay = true, hasBuiltInIce = false)
        )
    }

    @Test
    fun xboxConsoleDisplayHelpers() {
        val sx = XboxConsole("FD001234", "LivingRoom", "XboxSeriesX", "ConnectedStandby")
        assertEquals("Xbox Series X", sx.friendlyConsoleType())
        assertTrue(sx.isStandby())
        assertEquals("待机可唤醒", sx.powerDisplayText())
    }

    @Test
    fun xboxBleMissingKlMapsBackAndScanCodesToViewAndNexus() {
        // Xbox Series X|S BLE (045e:0b13) & Elite 2 BLE fall back to Generic.kl on E371:
        // View sends KEYCODE_BACK / scanCode=158 (or BTN_SELECT 314)
        assertEquals(
            GamepadController.MappedGamepadButton.VIEW,
            GamepadController.resolveMappedButton(
                keyCode = KeyEvent.KEYCODE_BACK,
                scanCode = GamepadController.SCAN_CODE_BACK,
                fromGamepad = true
            )
        )
        assertEquals(
            GamepadController.MappedGamepadButton.VIEW,
            GamepadController.resolveMappedButton(
                keyCode = KeyEvent.KEYCODE_UNKNOWN,
                scanCode = GamepadController.SCAN_CODE_BTN_SELECT,
                fromGamepad = true
            )
        )
        // Non-gamepad keyboard Back must NOT be swallowed
        assertNull(
            GamepadController.resolveMappedButton(
                keyCode = KeyEvent.KEYCODE_BACK,
                scanCode = GamepadController.SCAN_CODE_BACK,
                fromGamepad = false
            )
        )
        // Xbox Guide / Nexus sends scanCode=172 (KEY_HOMEPAGE) or 316 (BTN_MODE) or KEYCODE_BUTTON_MODE
        assertEquals(
            GamepadController.MappedGamepadButton.NEXUS,
            GamepadController.resolveMappedButton(
                keyCode = KeyEvent.KEYCODE_UNKNOWN,
                scanCode = GamepadController.SCAN_CODE_HOMEPAGE,
                fromGamepad = true
            )
        )
        assertEquals(
            GamepadController.MappedGamepadButton.NEXUS,
            GamepadController.resolveMappedButton(
                keyCode = KeyEvent.KEYCODE_UNKNOWN,
                scanCode = GamepadController.SCAN_CODE_BTN_MODE,
                fromGamepad = true
            )
        )
        assertEquals(
            GamepadController.MappedGamepadButton.NEXUS,
            GamepadController.resolveMappedButton(
                keyCode = KeyEvent.KEYCODE_BUTTON_MODE,
                scanCode = 0,
                fromGamepad = true
            )
        )
    }

    @Test
    fun xboxBleAndSmallFlatAxesEnforceMinimumDeadzoneFloor() {
        assertTrue(GamepadController.isXboxBleMissingKlDevice(0x045E, 0x0B13))
        assertTrue(GamepadController.isXboxBleMissingKlDevice(0x045E, 0x0B05))
        assertTrue(GamepadController.isXboxBleMissingKlDevice(0x045E, 0x0B22))
        assertFalse(GamepadController.isXboxBleMissingKlDevice(0x045E, 0x0B12))

        // Xbox Series BLE 045e:0b13 with tiny flat=128/32768 (0.0039) must clamp 11% drift to 0
        val tinyFlat = 128f / 32768f
        assertEquals(
            0.125f,
            GamepadController.computeEffectiveAxisDeadzone(0x045E, 0x0B13, tinyFlat, 0.06f),
            0.0001f
        )
        assertEquals(
            0f,
            GamepadController.normalizeCenteredAxisValue(0.11f, 0x045E, 0x0B13, tinyFlat, 0.06f),
            0.0001f
        )
        assertEquals(
            -0.35f,
            GamepadController.normalizeCenteredAxisValue(-0.35f, 0x045E, 0x0B13, tinyFlat, 0.06f),
            0.0001f
        )

        // Any third-party joystick with range.flat < 0.08f also gets the 0.125f floor
        assertEquals(
            0.125f,
            GamepadController.computeEffectiveAxisDeadzone(0x1234, 0x5678, 0.02f, 0.06f),
            0.0001f
        )
        // Properly calibrated joystick with range.flat >= 0.08f keeps max(userDeadzone, flat)
        assertEquals(
            0.09f,
            GamepadController.computeEffectiveAxisDeadzone(0x1234, 0x5678, 0.09f, 0.06f),
            0.0001f
        )
    }

    @Test
    fun goldenDefaultsAndLiveBitrateCycleMatchV104Spec() {
        val defaults = AppSettings()
        assertEquals(StreamResolution.P1080, defaults.resolution)
        assertEquals(12, defaults.maxBitrateMbps)
        assertEquals(140, defaults.maxVideoDelayMs)

        // Live bitrate cycle: 10 -> 12 -> 16 -> 24 -> 10
        assertEquals(12, StreamSessionManager.nextLiveBitrateMbps(10))
        assertEquals(16, StreamSessionManager.nextLiveBitrateMbps(12))
        assertEquals(24, StreamSessionManager.nextLiveBitrateMbps(16))
        assertEquals(10, StreamSessionManager.nextLiveBitrateMbps(24))
        // Custom arbitrary values advance smoothly into the 4-tier cycle
        assertEquals(10, StreamSessionManager.nextLiveBitrateMbps(8))
        assertEquals(16, StreamSessionManager.nextLiveBitrateMbps(14))
        assertEquals(24, StreamSessionManager.nextLiveBitrateMbps(20))
        assertEquals(10, StreamSessionManager.nextLiveBitrateMbps(32))

        // Fixed-width button labels and toasts
        assertEquals("稳帧 10M", StreamSessionManager.liveBitrateButtonLabel(10))
        assertEquals("均衡 12M", StreamSessionManager.liveBitrateButtonLabel(12))
        assertEquals("高清 16M", StreamSessionManager.liveBitrateButtonLabel(16))
        assertEquals("极清 24M", StreamSessionManager.liveBitrateButtonLabel(24))
        assertEquals("码率 18M", StreamSessionManager.liveBitrateButtonLabel(18))
        assertEquals(
            "已实时切换至 10 Mbps（稳帧，不断流）",
            StreamSessionManager.liveBitrateToastText(10)
        )
    }

    @Test
    fun renderedFpsComputesTrueOutputRateAndExposesPptStalls() {
        // First sample has no baseline
        assertEquals(-1.0, StreamSessionManager.computeRenderedFps(-1L, 0L, 60L, 1_000_000_000L), 0.001)
        // Smooth 60 FPS playback
        assertEquals(
            60.0,
            StreamSessionManager.computeRenderedFps(120L, 1_000_000_000L, 180L, 2_000_000_000L),
            0.01
        )
        // PPT stall (only 2 rendered frames in 1s despite 60 network packets)
        assertEquals(
            2.0,
            StreamSessionManager.computeRenderedFps(180L, 2_000_000_000L, 182L, 3_000_000_000L),
            0.01
        )
        // Decoder reset / frame counter drop returns -1 instead of negative FPS
        assertEquals(
            -1.0,
            StreamSessionManager.computeRenderedFps(500L, 3_000_000_000L, 10L, 4_000_000_000L),
            0.001
        )
    }
}
