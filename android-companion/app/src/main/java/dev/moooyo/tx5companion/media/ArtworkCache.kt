package dev.moooyo.tx5companion.media

import android.graphics.Bitmap
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import kotlin.math.roundToInt

class ArtworkCache(private val maxEntries: Int = 4) {

    private val lock = Any()
    private val entries = LinkedHashMap<String, ByteArray>(maxEntries + 1, 0.75f, true)
    private var latestHash: String? = null

    fun putBitmap(bitmap: Bitmap): String {
        val jpegBytes = encodeJpeg(bitmap)
        val hash = sha256ShortHex(jpegBytes)
        synchronized(lock) {
            entries[hash] = jpegBytes
            latestHash = hash
            while (entries.size > maxEntries) {
                val eldestKey = entries.entries.iterator().next().key
                entries.remove(eldestKey)
            }
        }
        return hash
    }

    fun get(hash: String?): ByteArray? {
        synchronized(lock) {
            if (!hash.isNullOrBlank()) {
                entries[hash]?.let { return it }
            }
            val current = latestHash ?: return null
            return entries[current]
        }
    }

    fun clearLatest() {
        synchronized(lock) {
            latestHash = null
        }
    }

    private fun encodeJpeg(source: Bitmap): ByteArray {
        val maxDim = maxOf(source.width, source.height)
        val bitmapToEncode = if (maxDim > MAX_DIMENSION_PX && maxDim > 0) {
            val scale = MAX_DIMENSION_PX.toFloat() / maxDim.toFloat()
            val targetW = (source.width * scale).roundToInt().coerceAtLeast(1)
            val targetH = (source.height * scale).roundToInt().coerceAtLeast(1)
            Bitmap.createScaledBitmap(source, targetW, targetH, true)
        } else {
            source
        }

        val out = ByteArrayOutputStream()
        bitmapToEncode.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, out)
        if (bitmapToEncode !== source) {
            bitmapToEncode.recycle()
        }
        return out.toByteArray()
    }

    private fun sha256ShortHex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val sb = StringBuilder(16)
        for (i in 0 until 8) {
            val b = digest[i].toInt()
            sb.append(HEX_CHARS[(b shr 4) and 0x0F])
            sb.append(HEX_CHARS[b and 0x0F])
        }
        return sb.toString()
    }

    companion object {
        private const val MAX_DIMENSION_PX = 512
        private const val JPEG_QUALITY = 85
        private val HEX_CHARS = "0123456789abcdef".toCharArray()
    }
}
