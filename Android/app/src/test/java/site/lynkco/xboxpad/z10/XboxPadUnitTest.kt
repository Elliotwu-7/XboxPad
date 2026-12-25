package site.lynkco.xboxpad.z10

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import site.lynkco.xboxpad.z10.input.GamepadController
import site.lynkco.xboxpad.z10.model.AuthTokenUtils
import site.lynkco.xboxpad.z10.model.GamepadInputState
import site.lynkco.xboxpad.z10.model.OAuthUserToken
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
              {"index":1,"location":"中国 · 北京","rttMs":18,"reachable":true,"isBuiltIn":false,"transport":"UDP"},
              {"index":2,"location":"美国","rttMs":-1,"reachable":false,"isBuiltIn":false,"transport":""}
            ]
        """.trimIndent()
        val parsed = StreamSessionManager.parseRelayProbeJson(json)
        assertEquals(2, parsed.size)
        assertEquals("中国 · 北京", parsed[0].location)
        assertEquals(18L, parsed[0].rttMs)
        assertTrue(parsed[0].reachable)
        assertEquals("UDP", parsed[0].transport)
        assertFalse(parsed[1].reachable)
    }

    @Test
    fun xboxConsoleDisplayHelpers() {
        val sx = XboxConsole("FD001234", "LivingRoom", "XboxSeriesX", "ConnectedStandby")
        assertEquals("Xbox Series X", sx.friendlyConsoleType())
        assertTrue(sx.isStandby())
        assertEquals("待机可唤醒", sx.powerDisplayText())
    }
}
