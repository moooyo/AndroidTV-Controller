package dev.moooyo.tx5companion

import dev.moooyo.tx5companion.apps.AppDockManager
import dev.moooyo.tx5companion.auth.ActiveChallenge
import dev.moooyo.tx5companion.auth.PairingManager
import dev.moooyo.tx5companion.auth.QrCodeRenderer
import dev.moooyo.tx5companion.auth.TokenStore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PairingManagerTest {

    private class InMemoryTokenStore(initial: Set<String> = emptySet()) : TokenStore {
        private var stored: Set<String> = initial.toSet()
        override fun loadTokens(): Set<String> = stored
        override fun saveTokens(tokens: Set<String>) {
            stored = tokens.toSet()
        }
    }

    @Test
    fun startAndConfirmPairingIssuesPersistedBearerToken() {
        var now = 1_000_000L
        var displayedChallenge: ActiveChallenge? = null
        val store = InMemoryTokenStore()
        val manager = PairingManager(
            tokenStore = store,
            deviceNameProvider = { "TX5" },
            clockMs = { now },
            onCodeGenerated = { displayedChallenge = it }
        )

        val start = manager.startPairing("Orchard Remote")
        assertEquals(60, start.expiresInSec)
        assertTrue(start.code.matches(Regex("""^\d{6}$""")))
        assertNotNull(displayedChallenge)
        assertEquals(start.code, displayedChallenge?.code)
        assertEquals(start.challengeId, manager.activeChallenge.value?.challengeId)

        now += 15_000L
        val token = manager.confirmPairing(start.challengeId, start.code)
        assertNotNull(token)
        assertEquals(64, token!!.length)
        assertTrue(token.matches(Regex("""^[0-9a-f]{64}$""")))
        assertTrue(manager.isValidToken(token))
        assertNull(manager.activeChallenge.value)

        // Challenge is single-use
        assertNull(manager.confirmPairing(start.challengeId, start.code))

        // Reloading from store preserves issued token
        val reloaded = PairingManager(
            tokenStore = store,
            deviceNameProvider = { "TX5" },
            clockMs = { now }
        )
        assertTrue(reloaded.isValidToken(token))
        assertFalse(reloaded.isValidToken("invalid-token"))
        assertFalse(reloaded.isValidToken(null))
        assertFalse(reloaded.isValidToken(""))
    }

    @Test
    fun rejectWrongCodeAndWrongChallengeId() {
        val store = InMemoryTokenStore()
        val manager = PairingManager(
            tokenStore = store,
            deviceNameProvider = { "TX5" },
            clockMs = { 5_000L }
        )

        val start = manager.startPairing("iPhone")
        val wrongCode = if (start.code == "000000") "000001" else "000000"

        assertNull(manager.confirmPairing(start.challengeId, wrongCode))
        assertNull(manager.confirmPairing("wrong-challenge-id", start.code))

        // Valid attempt still succeeds before expiry
        assertNotNull(manager.confirmPairing(start.challengeId, start.code))
    }

    @Test
    fun rejectExpiredChallengeAfter60Seconds() {
        var now = 10_000L
        val store = InMemoryTokenStore()
        val manager = PairingManager(
            tokenStore = store,
            deviceNameProvider = { "TX5" },
            clockMs = { now }
        )

        val start = manager.startPairing("iPhone")
        now += PairingManager.CHALLENGE_TTL_MS + 1L

        assertNull(manager.confirmPairing(start.challengeId, start.code))
        assertNull(manager.activeChallenge.value)
    }

    @Test
    fun ensureQrChallengeCreatesSilentFiveMinuteChallengeAndRefreshesOnExpiry() {
        var now = 100_000L
        var toastCount = 0
        val store = InMemoryTokenStore()
        val manager = PairingManager(
            tokenStore = store,
            deviceNameProvider = { "TX5" },
            clockMs = { now },
            onCodeGenerated = { toastCount++ }
        )

        val first = manager.ensureQrChallenge()
        assertEquals(0, toastCount)
        assertTrue(first.code.matches(Regex("""^\d{6}$""")))
        assertEquals(now + PairingManager.QR_CHALLENGE_TTL_MS, first.expiresAtMs)
        assertEquals(first, manager.activeChallenge.value)

        // Calling again before expiry returns the same challenge silently
        now += 60_000L
        val same = manager.ensureQrChallenge()
        assertEquals(first, same)
        assertEquals(0, toastCount)

        // Advancing past expiry generates a fresh challenge silently
        now = first.expiresAtMs + 1L
        val refreshed = manager.ensureQrChallenge()
        assertNotEquals(first.challengeId, refreshed.challengeId)
        assertEquals(now + PairingManager.QR_CHALLENGE_TTL_MS, refreshed.expiresAtMs)
        assertEquals(0, toastCount)

        // Confirming with the QR challenge issues a valid token
        val token = manager.confirmPairing(refreshed.challengeId, refreshed.code)
        assertNotNull(token)
        assertTrue(manager.isValidToken(token))
        assertNull(manager.activeChallenge.value)
    }

    @Test
    fun ensureQrChallengePreservesActiveRemoteStartPairingChallenge() {
        var now = 50_000L
        var toastCount = 0
        val store = InMemoryTokenStore()
        val manager = PairingManager(
            tokenStore = store,
            deviceNameProvider = { "TX5" },
            clockMs = { now },
            onCodeGenerated = { toastCount++ }
        )

        val start = manager.startPairing("iPhone")
        assertEquals(1, toastCount)

        now += 10_000L
        val ensured = manager.ensureQrChallenge()
        assertEquals(start.challengeId, ensured.challengeId)
        assertEquals(start.code, ensured.code)
        assertEquals("iPhone", ensured.clientName)
        assertEquals(1, toastCount)
    }

    @Test
    fun qrPairingUriFormatsAndEncodesParameters() {
        val uri = QrCodeRenderer.buildPairingUri(
            host = "192.168.1.100",
            port = 8766,
            name = "TX5 Pro",
            challengeId = "chal-123",
            code = "042619"
        )
        assertEquals(
            "orchardremote://pair?host=192.168.1.100&port=8766&name=TX5%20Pro&challengeId=chal-123&code=042619",
            uri
        )
    }

    @Test
    fun excludedLauncherPackagesAreFilteredFromAppDock() {
        assertTrue("app.orchard.tv" in AppDockManager.EXCLUDED_LAUNCHER_PACKAGES)
        assertTrue("com.google.android.tvlauncher" in AppDockManager.EXCLUDED_LAUNCHER_PACKAGES)
        assertTrue("com.android.tv.launcher" in AppDockManager.EXCLUDED_LAUNCHER_PACKAGES)
        assertTrue("com.google.android.apps.tv.launcherx" in AppDockManager.EXCLUDED_LAUNCHER_PACKAGES)
    }
}
