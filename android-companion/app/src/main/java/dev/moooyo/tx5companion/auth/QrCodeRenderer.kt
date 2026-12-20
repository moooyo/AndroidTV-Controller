package dev.moooyo.tx5companion.auth

import android.graphics.Bitmap
import android.graphics.Color
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import java.net.URLEncoder
import java.nio.charset.StandardCharsets

object QrCodeRenderer {

    const val DEFAULT_SIZE_PX = 420
    const val DEFAULT_QUIET_ZONE = 2

    fun buildPairingUri(
        host: String,
        port: Int,
        name: String,
        challengeId: String,
        code: String
    ): String {
        return "orchardremote://pair" +
            "?host=${encodeQueryParam(host)}" +
            "&port=$port" +
            "&name=${encodeQueryParam(name)}" +
            "&challengeId=${encodeQueryParam(challengeId)}" +
            "&code=${encodeQueryParam(code)}"
    }

    fun render(
        content: String,
        sizePx: Int = DEFAULT_SIZE_PX,
        quietZone: Int = DEFAULT_QUIET_ZONE
    ): Bitmap {
        val hints = mapOf(
            EncodeHintType.CHARACTER_SET to StandardCharsets.UTF_8.name(),
            EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M,
            EncodeHintType.MARGIN to quietZone
        )
        val matrix = QRCodeWriter().encode(
            content,
            BarcodeFormat.QR_CODE,
            sizePx,
            sizePx,
            hints
        )
        val width = matrix.width
        val height = matrix.height
        val pixels = IntArray(width * height)
        for (y in 0 until height) {
            val rowOffset = y * width
            for (x in 0 until width) {
                pixels[rowOffset + x] = if (matrix.get(x, y)) Color.BLACK else Color.WHITE
            }
        }
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        bitmap.setPixels(pixels, 0, width, 0, 0, width, height)
        return bitmap
    }

    private fun encodeQueryParam(value: String): String {
        return URLEncoder.encode(value, StandardCharsets.UTF_8.name()).replace("+", "%20")
    }
}
