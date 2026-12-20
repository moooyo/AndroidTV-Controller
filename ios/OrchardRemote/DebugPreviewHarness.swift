#if DEBUG
import CompanionClient
import SwiftUI

enum UIPreviewScene: String {
    case idle
    case playingVod = "playing"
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
                title: "英雄联盟：双城之战 • S2 E9",
                subtitle: "指甲缝里的泥",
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
                    MediaQueueItem(queueId: 1, title: "幕后花絮：皮尔特沃夫美术设定", subtitle: "12:04")
                ],
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
            viewModel.showVolumeHUD = true
        case .playingLive:
            viewModel.debugNowPlayingOverride = NowPlayingState(
                tier: .audioFallback,
                packageName: "com.mystyle.purelive.tv",
                appName: "PureLive",
                title: "CCTV-5 体育赛事直播间",
                isPlaying: true,
                isLive: true,
                canSeek: false,
                canPause: true,
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
        case .appsPopover:
            viewModel.debugNowPlayingOverride = .idle
            viewModel.isAppPopoverPresented = true
        case .infoSheet:
            viewModel.debugNowPlayingOverride = NowPlayingState(
                tier: .session,
                packageName: "com.edde746.plezy",
                appName: "Plezy",
                title: "英雄联盟：双城之战 • S2 E9",
                subtitle: "指甲缝里的泥",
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
                    MediaQueueItem(queueId: 1, title: "幕后花絮：皮尔特沃夫美术设定", subtitle: "12:04")
                ],
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
            viewModel.isMediaInfoPresented = true
        case .keyboard:
            viewModel.debugNowPlayingOverride = .idle
            viewModel.keyboardText = "搜索 Apple TV 4K 评测"
            viewModel.isKeyboardPresented = true
        case .lockScreenWidgets:
            break
        }
    }

    /// Renders the exact production LockScreenRemoteView (VOD & Live), Dynamic Island Expanded,
    /// and Control Center tile layout on a realistic Lock Screen dark backdrop.
    private var lockScreenAndControlShowcase: some View {
        let vodState = OrchardRemoteAttributes.ContentState(
            tierRaw: "session",
            appName: "Plezy",
            title: "英雄联盟：双城之战 • S2 E9",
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
            title: "CCTV-5 体育赛事直播间",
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
                            Text(verbatim: "英雄联盟：双城之战 • S2 E9")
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
                    Text(verbatim: "12月20日 星期日")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                    Text(verbatim: "21:46")
                        .font(.system(size: 64, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .padding(.vertical, 4)

                // Real LockScreenRemoteView (VOD)
                LockScreenRemoteView(deviceName: "TX5 客厅", state: vodState)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                    )

                // Real LockScreenRemoteView (PureLive + Muted)
                LockScreenRemoteView(deviceName: "TX5 客厅", state: liveState)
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
