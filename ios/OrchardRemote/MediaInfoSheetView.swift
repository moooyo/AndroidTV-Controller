import CompanionClient
import SwiftUI
import UIKit

/// Minimal dark frosted overlay triggered by tapping the `ⓘ` button during playback.
/// Supports interactive downward swipe-to-dismiss on the grabber/card and dynamically
/// renders speed, skip, and queue controls per MediaSession capability bitmask.
struct MediaInfoSheetView: View {
    let state: NowPlayingState
    let artwork: UIImage?
    let onSetSpeed: (Double) -> Void
    let onSkipPrevious: () -> Void
    let onSkipNext: () -> Void
    let onSkipQueueItem: (Int64) -> Void
    var onCustomAction: (String) -> Void = { _ in }
    let onDismiss: () -> Void

    @State private var dragOffsetY: CGFloat = 0

    private let speedPresets: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        VStack {
            Spacer()
            sheetContent
                .offset(y: max(0, dragOffsetY))
                .gesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            if value.translation.height > 0 {
                                dragOffsetY = value.translation.height
                            }
                        }
                        .onEnded { value in
                            if value.translation.height > 72 || value.predictedEndTranslation.height > 140 {
                                HapticsEngine.shared.navigationTick(intensity: 0.35)
                                onDismiss()
                            } else {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                    dragOffsetY = 0
                                }
                            }
                        }
                )
        }
    }

    private var sheetContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Grabber
            Capsule()
                .fill(Color.white.opacity(0.28))
                .frame(width: 36, height: 4)
                .frame(maxWidth: .infinity)
                .padding(.top, 2)

            // Metadata header
            HStack(spacing: 12) {
                ZStack {
                    if let artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color(red: 0.173, green: 0.173, blue: 0.18)
                        Image(systemName: "play.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(state.title ?? state.appName ?? String(localized: "Now Playing"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    Text(subtitleLine)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }

            // Playback Speed Selector (shown only if player advertises ACTION_SET_PLAYBACK_SPEED)
            if state.canSetPlaybackSpeed && !state.isLive {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Playback Speed")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))

                    HStack(spacing: 4) {
                        ForEach(speedPresets, id: \.self) { speed in
                            let isSelected = abs(state.playbackSpeed - speed) < 0.06
                            Button {
                                HapticsEngine.shared.navigationTick()
                                onSetSpeed(speed)
                            } label: {
                                Text(formatSpeed(speed))
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? .black : .white.opacity(0.78))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(isSelected ? Color.white : Color.clear)
                                    )
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                    .padding(3)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(red: 0.173, green: 0.173, blue: 0.18))
                    )
                }
            }

            // Previous / Next track buttons (shown only if supported)
            if state.canSkipPrevious || state.canSkipNext {
                HStack(spacing: 10) {
                    if state.canSkipPrevious {
                        Button {
                            HapticsEngine.shared.buttonClick()
                            onSkipPrevious()
                        } label: {
                            Label("Previous", systemImage: "backward.end.fill")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color(red: 0.173, green: 0.173, blue: 0.18))
                                )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }

                    if state.canSkipNext {
                        Button {
                            HapticsEngine.shared.buttonClick()
                            onSkipNext()
                        } label: {
                            Label("Next", systemImage: "forward.end.fill")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color(red: 0.173, green: 0.173, blue: 0.18))
                                )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
            }

            // Quick Custom Actions (e.g. toggle danmaku, switch live line, refresh)
            if !state.customActions.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Quick Actions")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))

                    HStack(spacing: 8) {
                        ForEach(state.customActions) { action in
                            Button {
                                HapticsEngine.shared.buttonClick()
                                onCustomAction(action.id)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: customActionSymbol(for: action))
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(action.label)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(action.active ? Color(red: 0.56, green: 0.78, blue: 1.0) : .white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 38)
                                .padding(.horizontal, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(
                                            action.active
                                                ? Color.blue.opacity(0.24)
                                                : Color(red: 0.173, green: 0.173, blue: 0.18)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                .strokeBorder(
                                                    action.active ? Color.blue.opacity(0.5) : Color.clear,
                                                    lineWidth: 0.75
                                                )
                                        )
                                )
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                }
            }

            // Upcoming Queue (shown only when player publishes a MediaSession queue)
            if !state.queue.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Up Next")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 6) {
                            ForEach(state.queue) { item in
                                Button {
                                    HapticsEngine.shared.buttonClick()
                                    onSkipQueueItem(item.queueId)
                                    onDismiss()
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.9))
                                                .lineLimit(1)
                                            if let sub = item.subtitle, !sub.isEmpty {
                                                Text(sub)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.white.opacity(0.5))
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.white.opacity(0.5))
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(Color(red: 0.15, green: 0.15, blue: 0.16))
                                    )
                                }
                                .buttonStyle(ScalePressButtonStyle())
                            }
                        }
                    }
                    .frame(maxHeight: 150)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 28)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 28,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 28,
                style: .continuous
            )
            .fill(Color(red: 0.11, green: 0.11, blue: 0.118))
            .overlay(
                UnevenRoundedRectangle(
                    topLeadingRadius: 28,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 28,
                    style: .continuous
                )
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5)
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private func customActionSymbol(for action: MediaCustomAction) -> String {
        switch action.id {
        case "toggle_danmaku":
            return action.active ? "text.bubble.fill" : "text.bubble"
        case "next_line":
            return "antenna.radiowaves.left.and.right"
        case "refresh_stream":
            return "arrow.clockwise"
        default:
            return "sparkles"
        }
    }

    private var subtitleLine: String {
        var parts: [String] = []
        if let app = state.appName, !app.isEmpty { parts.append(app) }
        if let sub = state.subtitle, !sub.isEmpty { parts.append(sub) }
        if state.isLive {
            parts.append(String(localized: "LIVE"))
        } else if state.durationMs > 0 && state.bufferedPositionMs > 0 {
            let pct = min(100, max(0, Int((Double(state.bufferedPositionMs) / Double(state.durationMs)) * 100)))
            parts.append(String(localized: "Buffered \(pct)%"))
        }
        return parts.joined(separator: " · ")
    }

    private func formatSpeed(_ speed: Double) -> String {
        if abs(speed.rounded() - speed) < 0.01 {
            return "\(Int(speed.rounded())).0x"
        }
        return String(format: "%.2gx", speed)
    }
}
