package dev.moooyo.tx5companion.media

/**
 * Best-effort heuristic to extract the video or livestream room title from accessibility text nodes
 * when a media app (e.g. BV / dev.aaa1115910.bv2, PureLive / com.mystyle.purelive.tv) does not
 * publish an Android MediaSession.
 */
object TitleExtractor {

    const val BV_PACKAGE_NAME = "dev.aaa1115910.bv2"
    const val PURELIVE_PACKAGE_NAME = "com.mystyle.purelive.tv"

    val FALLBACK_TITLE_PACKAGES: Set<String> = setOf(
        BV_PACKAGE_NAME,
        PURELIVE_PACKAGE_NAME
    )

    fun supportsFallbackTitle(packageName: String?): Boolean {
        return packageName != null && packageName in FALLBACK_TITLE_PACKAGES
    }

    private val TIMESTAMP_REGEX = Regex("""^\d{1,2}:\d{2}(:\d{2})?(\s*/\s*\d{1,2}:\d{2}(:\d{2})?)?$""")
    private val PURE_NUMBER_OR_METRIC_REGEX = Regex(
        """^[\d.,+\-%/\s]+([kKmMwW万亿次人条]|[fF][pP][sS]|[pPkKxX]|[mM][bB][pP][sS])?$"""
    )
    private val VIEWER_COUNT_REGEX = Regex(
        """^(在线|人气|热度|观看|观众|弹幕)?\s*\d[\d.,+\s]*[kKmMwW万亿]?\s*(人|在线|人在线|人气|热度|观看|人观看|观众|次播放|条弹幕|弹幕)?$"""
    )
    private val RESOLUTION_OR_SPEED_REGEX = Regex(
        """^(360|480|720|1080|2160|4[kK]|8[kK])[pP]?(\s*(60|HDR|高码率|超清|高清|流畅|杜比|臻彩).*)?$|^(\d+(\.\d+)?[xX倍])$|^(原画|蓝光|超清|高清|标清|流畅|线路|主线路|备用线路)(\s*[\d.]*[mMkKpP]?)?$"""
    )
    private val WHITESPACE_REGEX = Regex("""\s+""")

    private val IGNORED_UI_LABELS = setOf(
        "自动", "弹幕", "弹幕开关", "弹幕设置", "弹幕开", "弹幕关", "开弹幕", "关弹幕",
        "发弹幕", "倍速播放", "画面比例", "解码方式", "播放设置", "清晰度", "画质",
        "原画质", "音频编码", "视频编码", "跳过片头", "跳过片尾", "单集循环", "列表循环",
        "自动连播", "全屏播放", "退出全屏", "暂停播放", "继续播放", "缓冲中", "正在加载",
        "加载中...", "网络异常", "重试", "静音", "取消静音", "关注", "已关注", "取消关注",
        "直播间", "直播中", "未开播", "主播暂未开播", "换线路", "切换线路", "主线路",
        "备用线路", "刷新播放", "重新加载", "在线人数", "人气值",
        "Settings", "Auto", "Pause", "Play", "Next", "Previous", "Danmaku",
        "Live", "Mute", "Unmute", "Follow", "Following", "Quality", "Refresh", "Reload"
    )

    fun extractBestTitle(rawTexts: Iterable<CharSequence?>): String? {
        var best: String? = null
        for (raw in rawTexts) {
            val cleaned = normalize(raw) ?: continue
            if (!isPlausibleTitle(cleaned)) continue
            if (best == null || score(cleaned) > score(best)) {
                best = cleaned
            }
        }
        return best
    }

    internal fun isPlausibleTitle(text: String): Boolean {
        if (text.length < 3 || text.length > 160) return false
        if (text in IGNORED_UI_LABELS) return false
        if (TIMESTAMP_REGEX.matches(text)) return false
        if (PURE_NUMBER_OR_METRIC_REGEX.matches(text)) return false
        if (VIEWER_COUNT_REGEX.matches(text)) return false
        if (RESOLUTION_OR_SPEED_REGEX.matches(text)) return false
        if (!text.any { it.isLetter() || Character.isIdeographic(it.code) }) return false
        return true
    }

    private fun normalize(raw: CharSequence?): String? {
        if (raw == null) return null
        val collapsed = raw.toString().replace(WHITESPACE_REGEX, " ").trim()
        return collapsed.ifEmpty { null }
    }

    private fun score(candidate: String): Int {
        // Prefer substantial title lines; cap scoring length so long descriptions don't outrank titles
        return candidate.length.coerceAtMost(80)
    }
}
