package dev.moooyo.tx5companion

import dev.moooyo.tx5companion.media.TitleExtractor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TitleExtractorTest {

    @Test
    fun supportsFallbackTitleForBvAndPureLiveOnly() {
        assertTrue(TitleExtractor.supportsFallbackTitle(TitleExtractor.BV_PACKAGE_NAME))
        assertTrue(TitleExtractor.supportsFallbackTitle(TitleExtractor.PURELIVE_PACKAGE_NAME))
        assertFalse(TitleExtractor.supportsFallbackTitle("com.google.android.youtube.tv"))
        assertFalse(TitleExtractor.supportsFallbackTitle(null))
    }

    @Test
    fun extractsLongestPlausibleVideoTitleAndFiltersNoise() {
        val nodes = listOf(
            "01:23",
            "01:23 / 12:45",
            "1:02:33",
            "1080P 高码率",
            "4K",
            "1.5x",
            "12.5万",
            "99+",
            "弹幕",
            "倍速播放",
            "UP",
            "【4K60FPS】Deep Dive into Modern Linux Kernel Networking",
            "BV1xx411c7mD"
        )

        val result = TitleExtractor.extractBestTitle(nodes)
        assertEquals("【4K60FPS】Deep Dive into Modern Linux Kernel Networking", result)
    }

    @Test
    fun extractsPureLiveRoomTitleAndFiltersLiveUiChrome() {
        val nodes = listOf(
            "弹幕",
            "画质",
            "静音",
            "关注",
            "已关注",
            "直播间",
            "直播中",
            "原画",
            "蓝光8M",
            "线路1",
            "1.2万",
            "1.2万人在线",
            "人气 8.5万",
            "3500人",
            "00:45:12",
            "2026 LPL 春季赛官方直播间 - BLG vs TES"
        )

        val result = TitleExtractor.extractBestTitle(nodes)
        assertEquals("2026 LPL 春季赛官方直播间 - BLG vs TES", result)
    }

    @Test
    fun normalizesWhitespaceInCandidateTitles() {
        val nodes = listOf(
            "  00:10  ",
            "  Episode 05:\n   The   Final   Chapter  "
        )

        val result = TitleExtractor.extractBestTitle(nodes)
        assertEquals("Episode 05: The Final Chapter", result)
    }

    @Test
    fun returnsNullWhenOnlyUiControlsAndNumbersExist() {
        val nodes = listOf(
            null,
            "",
            "   ",
            "HD",
            "123456",
            "00:00",
            "12:34 / 56:78",
            "2.0x",
            "720p",
            "弹幕开关",
            "直播间",
            "已关注",
            "取消静音",
            "蓝光4M",
            "1.2万",
            "1.2万人在线",
            "在线 5.4万",
            "Auto"
        )

        assertNull(TitleExtractor.extractBestTitle(nodes))
    }
}
