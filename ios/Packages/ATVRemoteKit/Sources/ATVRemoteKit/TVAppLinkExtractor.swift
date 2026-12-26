import Foundation

/// Extracted and normalized URL ready to launch on Android TV via Remote v2 `AppLinkFeature` (field 90).
public struct ExtractedTVAppLink: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case youtube
        case bilibili
        case bilibiliLive
        case huya
        case douyu
        case douyin
        case kuaishou
        case cc
        case pureLive
        case plezy
        case web
    }

    public enum TargetTVApp: Sendable, Equatable {
        case youtube
        case bv
        case pureLive
        case plezy
        case generic
    }

    public let urlString: String
    public let kind: Kind
    public let displayHost: String

    /// True only for known TV video / live-streaming links that can be safely auto-cast
    /// without misfiring on ordinary web pages in the clipboard.
    public var isRecognizedTVMediaLink: Bool {
        kind != .web
    }

    public var targetApp: TargetTVApp {
        switch kind {
        case .youtube: .youtube
        case .bilibili: .bv
        case .bilibiliLive, .huya, .douyu, .douyin, .kuaishou, .cc, .pureLive: .pureLive
        case .plezy: .plezy
        case .web: .generic
        }
    }

    public init(urlString: String, kind: Kind, displayHost: String) {
        self.urlString = urlString
        self.kind = kind
        self.displayHost = displayHost
    }
}

/// Extracts and normalizes media/web links from raw clipboard strings, share-sheet text
/// (e.g. YouTube/Bilibili/Huya/Douyu/Douyin/Kuaishou/CC shares), or direct URLs.
public enum TVAppLinkExtractor {
    private static let customSchemes: Set<String> = [
        "vnd.youtube",
        "plezy",
        "bilibili",
        "purelive"
    ]

    private static let trailingTrimCharacters = CharacterSet(
        charactersIn: ".,;:!?)]}>\"'`。，、；：！？）】》」』"
    )

    public static func extract(from rawText: String) -> ExtractedTVAppLink? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard let candidate = findFirstURLCandidate(in: trimmed) else {
            return nil
        }

        return normalize(candidate)
    }

    private static func findFirstURLCandidate(in text: String) -> URL? {
        // 1. Direct URL (covers both http/https and custom TV deep-link schemes)
        if let direct = cleanURL(from: text), isSupportedScheme(direct) {
            return direct
        }

        // 2. Scan embedded custom scheme links (e.g. "plezy://..." or "purelive://...")
        if let customRange = text.range(
            of: #"(?i)\b(?:vnd\.youtube|plezy|bilibili|purelive)://[^\s<>"]+"#,
            options: .regularExpression
        ) {
            let token = String(text[customRange])
            if let url = cleanURL(from: token), isSupportedScheme(url) {
                return url
            }
        }

        // 3. Extract first HTTP(S) URL from arbitrary share text (handles adjacent CJK text/punctuation)
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
            let matches = detector.matches(in: text, options: [], range: nsRange)
            for match in matches {
                if let range = Range(match.range, in: text) {
                    let matchedText = String(text[range])
                    if let url = cleanURL(from: matchedText), isSupportedScheme(url) {
                        return url
                    }
                }
                if let url = match.url, isSupportedScheme(url) {
                    return url
                }
            }
        }

        return nil
    }

    private static func cleanURL(from token: String) -> URL? {
        var cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = cleaned.unicodeScalars.last, trailingTrimCharacters.contains(last) {
            cleaned.unicodeScalars.removeLast()
        }
        guard !cleaned.isEmpty, let url = URL(string: cleaned) else {
            return nil
        }
        return url
    }

    private static func isSupportedScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "http" || scheme == "https" {
            guard let host = url.host, !host.isEmpty else { return false }
            return true
        }
        return customSchemes.contains(scheme)
    }

    private static func normalize(_ url: URL) -> ExtractedTVAppLink? {
        let scheme = url.scheme?.lowercased() ?? ""
        let rawHost = url.host?.lowercased() ?? ""
        let displayHost = stripLeadingWWW(rawHost)
        let pathSegments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }

        // Custom TV deep-link schemes pass through verbatim
        if scheme == "vnd.youtube" {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .youtube, displayHost: "youtube.com")
        }
        if scheme == "plezy" {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .plezy, displayHost: "plezy")
        }
        if scheme == "bilibili" {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .bilibili, displayHost: "bilibili.com")
        }
        if scheme == "purelive" {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .pureLive, displayHost: "purelive")
        }

        // YouTube (watch, youtu.be, shorts, live, playlists)
        if isYouTubeHost(rawHost) {
            if let normalized = normalizeYouTubeMediaURL(url) {
                return ExtractedTVAppLink(urlString: normalized, kind: .youtube, displayHost: "youtube.com")
            }
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .web, displayHost: "youtube.com")
        }

        // Bilibili Live (must precede general bilibili.com check)
        if rawHost == "live.bilibili.com", !pathSegments.isEmpty {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .bilibiliLive, displayHost: "live.bilibili.com")
        }

        // Bilibili short share links (b23.tv / bili2233.cn)
        if (rawHost == "b23.tv" || rawHost == "bili2233.cn"), !pathSegments.isEmpty {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .bilibili, displayHost: displayHost)
        }

        // Bilibili VOD / Bangumi URLs (exclude articles, spaces, docs from auto-cast)
        if rawHost == "bilibili.com" || rawHost == "www.bilibili.com" || rawHost == "m.bilibili.com" {
            if isBilibiliVideoOrBangumi(pathSegments) {
                return ExtractedTVAppLink(urlString: url.absoluteString, kind: .bilibili, displayHost: displayHost)
            }
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .web, displayHost: displayHost)
        }

        // Live streaming platforms supported by PureLive TV
        if (rawHost == "huya.com" || rawHost == "www.huya.com" || rawHost == "m.huya.com"), !pathSegments.isEmpty {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .huya, displayHost: "huya.com")
        }
        if (rawHost == "douyu.com" || rawHost == "www.douyu.com" || rawHost == "m.douyu.com"), !pathSegments.isEmpty {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .douyu, displayHost: "douyu.com")
        }
        if (rawHost == "live.douyin.com" || rawHost == "v.douyin.com"), !pathSegments.isEmpty {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .douyin, displayHost: "douyin.com")
        }
        if (rawHost == "live.kuaishou.com" || rawHost == "live.kuaishou.cn"), pathSegments.count >= 2, pathSegments[0] == "u" {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .kuaishou, displayHost: "kuaishou.com")
        }
        if rawHost == "cc.163.com", !pathSegments.isEmpty {
            return ExtractedTVAppLink(urlString: url.absoluteString, kind: .cc, displayHost: "cc.163.com")
        }

        return ExtractedTVAppLink(urlString: url.absoluteString, kind: .web, displayHost: displayHost)
    }

    private static func isBilibiliVideoOrBangumi(_ segments: [String]) -> Bool {
        if let videoIdx = segments.firstIndex(of: "video"), videoIdx + 1 < segments.count {
            return true
        }
        if let playIdx = segments.firstIndex(of: "play"), playIdx >= 1, segments[playIdx - 1] == "bangumi", playIdx + 1 < segments.count {
            return true
        }
        return false
    }

    private static func isYouTubeHost(_ host: String) -> Bool {
        host == "youtu.be"
            || host == "youtube.com"
            || host.hasSuffix(".youtube.com")
            || host == "youtube-nocookie.com"
            || host.hasSuffix(".youtube-nocookie.com")
    }

    private static func normalizeYouTubeMediaURL(_ url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let host = components.host?.lowercased() ?? ""
        let pathParts = components.path.split(separator: "/").map(String.init)
        let queryItems = components.queryItems ?? []

        var videoID: String?
        if host == "youtu.be" {
            videoID = pathParts.first
        } else if pathParts.count >= 2,
                  ["shorts", "live", "embed", "v"].contains(pathParts[0].lowercased()) {
            videoID = pathParts[1]
        } else if pathParts.first?.lowercased() == "watch" {
            videoID = queryItems.first(where: { $0.name == "v" })?.value
        }

        if let videoID, !videoID.isEmpty {
            var normalized = URLComponents()
            normalized.scheme = "https"
            normalized.host = "www.youtube.com"
            normalized.path = "/watch"
            var keptItems = [URLQueryItem(name: "v", value: videoID)]
            for name in ["t", "list", "index"] {
                if let item = queryItems.first(where: { $0.name == name }), let value = item.value, !value.isEmpty {
                    keptItems.append(URLQueryItem(name: name, value: value))
                }
            }
            normalized.queryItems = keptItems
            return normalized.string ?? url.absoluteString
        }

        // Also recognize playlists (/playlist?list=...)
        if pathParts.first?.lowercased() == "playlist",
           let list = queryItems.first(where: { $0.name == "list" })?.value,
           !list.isEmpty {
            var canonical = components
            canonical.scheme = "https"
            canonical.host = "www.youtube.com"
            return canonical.string ?? url.absoluteString
        }

        return nil
    }

    private static func stripLeadingWWW(_ host: String) -> String {
        if host.hasPrefix("www.") {
            return String(host.dropFirst(4))
        }
        if host.hasPrefix("m.") {
            return String(host.dropFirst(2))
        }
        return host
    }
}
