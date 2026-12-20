#if DEBUG
import CompanionClient
import SwiftUI
import UIKit

enum UIPreviewScene: String {
    case idle
    case playingVod = "playing"
    case volumeDrag = "volume-drag"
    case playingLive = "live"
    case appsPopover = "apps"
    case infoSheet = "info"
    case keyboard
    case lockScreenWidgets = "widgets"

    static var current: UIPreviewScene? {
        for arg in ProcessInfo.processInfo.arguments {
            if arg.hasPrefix("--ui-preview=") {
                let raw = String(arg.dropFirst("--ui-preview=".count))
                return UIPreviewScene(rawValue: raw)
            }
        }
        return nil
    }
}

/// DEBUG-only visual verification canvas for Simulator screenshots.
/// Renders the real production SwiftUI views with deterministic mock states.
struct DebugPreviewRootView: View {
    let scene: UIPreviewScene
    @State private var viewModel = RemoteViewModel()

    var body: some View {
        Group {
            if scene == .lockScreenWidgets {
                lockScreenAndControlShowcase
            } else {
                ContentView(viewModel: viewModel)
                    .onAppear {
                        applyPreviewState(scene)
                    }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func applyPreviewState(_ scene: UIPreviewScene) {
        viewModel.pairedProfile = PairedTVProfile(
            host: "192.168.1.100",
            displayName: "Living Room TV",
            companionToken: "preview",
            isRemotePaired: true
        )
        viewModel.isDeviceSheetPresented = false

        switch scene {
        case .idle:
            viewModel.debugNowPlayingOverride = .idle
        case .playingVod:
            viewModel.debugNowPlayingOverride = NowPlayingState(
                tier: .session,
                packageName: "com.edde746.plezy",
                appName: "Plezy",
                title: "Arcane • S2 E9 — The Dirt Under Your Nails",
                subtitle: "Season 2 Finale",
                isPlaying: true,
                positionMs: 980_000,
                bufferedPositionMs: 1_650_000,
                durationMs: 2_460_000,
                isLive: false,
                playbackSpeed: 1.5,
                canSeek: true,
                canPause: true,
                canSkipNext: true,
                canSkipPrevious: true,
                canSetPlaybackSpeed: true,
                queue: [
                    MediaQueueItem(queueId: 1, title: "Behind the Scenes: Piltover Art Direction", subtitle: "12:04")
                ],
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
            viewModel.setDebugVolumePreview(level: 16, maxLevel: 25, expanded: false)
        case .volumeDrag:
            viewModel.debugNowPlayingOverride = NowPlayingState(
                tier: .session,
                packageName: "com.edde746.plezy",
                appName: "Plezy",
                title: "Arcane • S2 E9 — The Dirt Under Your Nails",
                subtitle: "Season 2 Finale",
                isPlaying: true,
                positionMs: 980_000,
                bufferedPositionMs: 1_650_000,
                durationMs: 2_460_000,
                isLive: false,
                playbackSpeed: 1.5,
                canSeek: true,
                canPause: true,
                canSkipNext: true,
                canSkipPrevious: true,
                canSetPlaybackSpeed: true,
                queue: [
                    MediaQueueItem(queueId: 1, title: "Behind the Scenes: Piltover Art Direction", subtitle: "12:04")
                ],
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
            viewModel.setDebugVolumePreview(level: 16, maxLevel: 25, expanded: true)
        case .playingLive:
            viewModel.debugNowPlayingOverride = NowPlayingState(
                tier: .audioFallback,
                packageName: "com.mystyle.purelive.tv",
                appName: "PureLive",
                title: "Championship Finals — Live Broadcast",
                isPlaying: true,
                isLive: true,
                canSeek: false,
                canPause: true,
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
        case .appsPopover:
            viewModel.debugNowPlayingOverride = .idle
            let mockApps: [(pkg: String, label: String, symbol: String, top: UIColor, bottom: UIColor)] = [
                ("com.google.android.youtube.tv", "YouTube", "play.rectangle.fill", UIColor(red: 0.96, green: 0.18, blue: 0.18, alpha: 1), UIColor(red: 0.68, green: 0.06, blue: 0.09, alpha: 1)),
                ("com.edde746.plezy", "Plezy", "film.fill", UIColor(red: 0.95, green: 0.67, blue: 0.15, alpha: 1), UIColor(red: 0.72, green: 0.42, blue: 0.04, alpha: 1)),
                ("dev.aaa1115910.bv2", "BV", "tv.fill", UIColor(red: 0.98, green: 0.45, blue: 0.60, alpha: 1), UIColor(red: 0.80, green: 0.22, blue: 0.42, alpha: 1)),
                ("com.mystyle.purelive.tv", "PureLive", "dot.radiowaves.left.and.right", UIColor(red: 0.20, green: 0.65, blue: 0.98, alpha: 1), UIColor(red: 0.08, green: 0.36, blue: 0.78, alpha: 1)),
                ("com.netflix.ninja", "Netflix", "sparkles.tv.fill", UIColor(red: 0.82, green: 0.10, blue: 0.12, alpha: 1), UIColor(red: 0.40, green: 0.03, blue: 0.05, alpha: 1)),
                ("com.spotify.tv.android", "Spotify", "music.note", UIColor(red: 0.14, green: 0.82, blue: 0.42, alpha: 1), UIColor(red: 0.05, green: 0.48, blue: 0.22, alpha: 1))
            ]
            viewModel.debugAppsOverride = mockApps.map {
                TVAppItem(packageName: $0.pkg, label: $0.label, iconUrl: "", isPreferred: true)
            }
            var icons: [String: UIImage] = [:]
            for app in mockApps {
                icons[app.pkg] = Self.renderMockAppIcon(symbol: app.symbol, topColor: app.top, bottomColor: app.bottom)
            }
            viewModel.appIcons = icons
            viewModel.isAppPopoverPresented = true
        case .infoSheet:
            viewModel.debugNowPlayingOverride = NowPlayingState(
                tier: .session,
                packageName: "com.edde746.plezy",
                appName: "Plezy",
                title: "Arcane • S2 E9 — The Dirt Under Your Nails",
                subtitle: "Season 2 Finale",
                isPlaying: true,
                positionMs: 980_000,
                bufferedPositionMs: 1_650_000,
                durationMs: 2_460_000,
                isLive: false,
                playbackSpeed: 1.5,
                canSeek: true,
                canPause: true,
                canSkipNext: true,
                canSkipPrevious: true,
                canSetPlaybackSpeed: true,
                queue: [
                    MediaQueueItem(queueId: 1, title: "Behind the Scenes: Piltover Art Direction", subtitle: "12:04"),
                    MediaQueueItem(queueId: 2, title: "Soundtrack Session: Orchestral Suite", subtitle: "08:42")
                ],
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
            viewModel.currentArtwork = Self.renderMockAppIcon(
                symbol: "film.stack.fill",
                topColor: UIColor(red: 0.25, green: 0.32, blue: 0.52, alpha: 1),
                bottomColor: UIColor(red: 0.10, green: 0.13, blue: 0.24, alpha: 1)
            )
            viewModel.isMediaInfoPresented = true
        case .keyboard:
            viewModel.debugNowPlayingOverride = .idle
            viewModel.keyboardText = "4K HDR Nature Documentary"
            viewModel.isKeyboardPresented = true
        case .lockScreenWidgets:
            break
        }
    }

    private static func renderMockAppIcon(symbol: String, topColor: UIColor, bottomColor: UIColor) -> UIImage {
        let size = CGSize(width: 204, height: 204)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let colors = [topColor.cgColor, bottomColor.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            let config = UIImage.SymbolConfiguration(pointSize: 78, weight: .semibold)
            if let sym = UIImage(systemName: symbol, withConfiguration: config)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let symSize = sym.size
                let origin = CGPoint(x: (size.width - symSize.width) / 2, y: (size.height - symSize.height) / 2)
                sym.draw(at: origin)
            }
        }
    }

    /// Renders the exact production LockScreenRemoteView (VOD & Live), Dynamic Island Expanded,
    /// and Control Center tile layout on a realistic Lock Screen dark backdrop.
    private var lockScreenAndControlShowcase: some View {
        let vodState = OrchardRemoteAttributes.ContentState(
            tierRaw: "session",
            appName: "Plezy",
            title: "Arcane • S2 E9 — The Dirt Under Your Nails",
            isPlaying: false,
            isLive: false,
            canSeek: true,
            positionMs: 980_000,
            durationMs: 2_460_000,
            playbackSpeed: 1.5,
            volumeLevel: 14,
            volumeMax: 25,
            isMuted: false,
            updatedAt: .now
        )

        let liveState = OrchardRemoteAttributes.ContentState(
            tierRaw: "audio_fallback",
            appName: "PureLive",
            title: "Championship Finals — Live Broadcast",
            isPlaying: true,
            isLive: true,
            canSeek: false,
            positionMs: 0,
            durationMs: 0,
            playbackSpeed: 1.0,
            volumeLevel: 12,
            volumeMax: 25,
            isMuted: true,
            updatedAt: .now
        )

        return ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.11, blue: 0.18),
                    Color(red: 0.04, green: 0.05, blue: 0.09),
                    Color.black
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                // Dynamic Island Expanded mockup using real LiveActivityControlRow
                VStack(spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(verbatim: "TV")
                                    .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(RoundedRectangle(cornerRadius: 3.5).fill(Color.white))
                                Text(verbatim: "Plezy")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            Text(verbatim: "Arcane • S2 E9 — The Dirt Under Your Nails")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        Spacer()
                        LiveActivityVolumeBadge(level: 14, isMuted: false)
                    }
                    LiveActivityControlRow(state: vodState, compact: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 36, style: .continuous)
                        .fill(Color.black)
                        .overlay(
                            RoundedRectangle(cornerRadius: 36, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                        )
                )

                // Lock Screen Clock
                VStack(spacing: 2) {
                    Text(verbatim: "Sunday, Dec 20")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                    Text(verbatim: "9:41")
                        .font(.system(size: 64, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .padding(.vertical, 4)

                // Real LockScreenRemoteView (VOD)
                LockScreenRemoteView(deviceName: "Living Room TV", state: vodState)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                    )

                // Real LockScreenRemoteView (PureLive + Muted)
                LockScreenRemoteView(deviceName: "Living Room TV", state: liveState)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                    )

                // iOS 18 Control Center 5-tile strip preview
                HStack(spacing: 12) {
                    controlTile(icon: "appletvremote.gen4.fill", title: "TV Remote")
                    controlTile(icon: "playpause.fill", title: "Play/Pause")
                    controlTile(icon: "speaker.slash.fill", title: "Mute")
                    controlTile(icon: "speaker.wave.1.fill", title: "Vol -")
                    controlTile(icon: "speaker.wave.3.fill", title: "Vol +")
                }
                .padding(.top, 4)

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
    }

    private func controlTile(icon: String, title: LocalizedStringKey) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(
                    Circle()
                        .fill(.ultraThinMaterial)
                        .overlay(Circle().fill(Color.white.opacity(0.08)))
                )
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
        }
    }
}
#endif
