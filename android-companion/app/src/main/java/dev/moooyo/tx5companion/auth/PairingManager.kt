package dev.moooyo.tx5companion.auth

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.security.SecureRandom
import java.util.Locale
import java.util.UUID

interface TokenStore {
    fun loadTokens(): Set<String>
    fun saveTokens(tokens: Set<String>)
}

class SharedPreferencesTokenStore(context: Context) : TokenStore {
    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    override fun loadTokens(): Set<String> {
        return prefs.getStringSet(KEY_TOKENS, emptySet())?.toSet() ?: emptySet()
    }

    override fun saveTokens(tokens: Set<String>) {
        prefs.edit().putStringSet(KEY_TOKENS, tokens.toSet()).apply()
    }

    companion object {
        const val PREFS_NAME = "tx5_companion_auth"
        private const val KEY_TOKENS = "bearer_tokens"
    }
}

data class ActiveChallenge(
    val challengeId: String,
    val code: String,
    val clientName: String,
    val expiresAtMs: Long
)

data class PairStartResult(
    val challengeId: String,
    val code: String,
    val expiresInSec: Int
)

class PairingManager(
    private val tokenStore: TokenStore,
    private val deviceNameProvider: () -> String,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val onCodeGenerated: ((ActiveChallenge) -> Unit)? = null
) {
    private val lock = Any()
    private val random = SecureRandom()
    private val tokens: MutableSet<String> = tokenStore.loadTokens().toMutableSet()
    private var currentChallenge: ActiveChallenge? = null

    private val _activeChallenge = MutableStateFlow<ActiveChallenge?>(null)
    val activeChallenge: StateFlow<ActiveChallenge?> = _activeChallenge.asStateFlow()

    val deviceName: String
        get() = deviceNameProvider().ifBlank { "TX5" }

    fun startPairing(clientName: String): PairStartResult {
        val now = clockMs()
        val challenge = ActiveChallenge(
            challengeId = UUID.randomUUID().toString(),
            code = String.format(Locale.US, "%06d", random.nextInt(1_000_000)),
            clientName = clientName.ifBlank { "Remote Client" },
            expiresAtMs = now + CHALLENGE_TTL_MS
        )
        synchronized(lock) {
            currentChallenge = challenge
            _activeChallenge.value = challenge
        }
        onCodeGenerated?.invoke(challenge)
        return PairStartResult(
            challengeId = challenge.challengeId,
            code = challenge.code,
            expiresInSec = CHALLENGE_TTL_SEC
        )
    }

    fun ensureQrChallenge(ttlMs: Long = QR_CHALLENGE_TTL_MS): ActiveChallenge {
        val now = clockMs()
        synchronized(lock) {
            val existing = currentChallenge
            if (existing != null && now < existing.expiresAtMs) {
                return existing
            }
            val challenge = ActiveChallenge(
                challengeId = UUID.randomUUID().toString(),
                code = String.format(Locale.US, "%06d", random.nextInt(1_000_000)),
                clientName = QR_CLIENT_NAME,
                expiresAtMs = now + ttlMs
            )
            currentChallenge = challenge
            _activeChallenge.value = challenge
            return challenge
        }
    }

    fun confirmPairing(challengeId: String, code: String): String? {
        val now = clockMs()
        synchronized(lock) {
            val challenge = currentChallenge ?: return null
            if (now > challenge.expiresAtMs) {
                currentChallenge = null
                _activeChallenge.value = null
                return null
            }
            if (challenge.challengeId != challengeId || challenge.code != code.trim()) {
                return null
            }
            currentChallenge = null
            _activeChallenge.value = null

            val token = generateHexToken()
            tokens.add(token)
            tokenStore.saveTokens(tokens)
            return token
        }
    }

    fun isValidToken(token: String?): Boolean {
        if (token.isNullOrBlank()) return false
        synchronized(lock) {
            return tokens.contains(token)
        }
    }

    fun clearExpiredChallenge() {
        val now = clockMs()
        synchronized(lock) {
            val challenge = currentChallenge
            if (challenge != null && now > challenge.expiresAtMs) {
                currentChallenge = null
                _activeChallenge.value = null
            }
        }
    }

    private fun generateHexToken(): String {
        val bytes = ByteArray(32)
        random.nextBytes(bytes)
        val sb = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            sb.append(HEX_CHARS[(b.toInt() shr 4) and 0x0F])
            sb.append(HEX_CHARS[b.toInt() and 0x0F])
        }
        return sb.toString()
    }

    companion object {
        const val CHALLENGE_TTL_SEC = 60
        const val CHALLENGE_TTL_MS = CHALLENGE_TTL_SEC * 1000L
        const val QR_CHALLENGE_TTL_MS = 5 * 60_000L
        const val QR_CLIENT_NAME = "QR Pairing"
        private val HEX_CHARS = "0123456789abcdef".toCharArray()
    }
}
