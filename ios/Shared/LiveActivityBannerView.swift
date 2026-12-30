import AppIntents
import SwiftUI
import UIKit

/// Styled square or circular cover artwork thumbnail for Dynamic Island and Lock Screen.
public struct LiveActivityArtworkThumbnail: View {
    public let image: UIImage
    public let size: CGFloat
    public let cornerRadius: CGFloat
    public let isCircular: Bool
    public let borderOpacity: Double

    public init(
        image: UIImage,
        size: CGFloat,
        cornerRadius: CGFloat = 8,
        isCircular: Bool = false,
        borderOpacity: Double = 0.14
    ) {
        self.image = image
        self.size = size
        self.cornerRadius = cornerRadius
        self.isCircular = isCircular
        self.borderOpacity = borderOpacity
    }

    public var body: some View {
        let base = Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)

        if isCircular {
            base
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: 0.5))
        } else {
            base
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: 0.5)
                )
        }
    }
}

/// Native adaptive system-glass Lock Screen & OLED Dynamic Island Live Activity presentation.
public struct LockScreenRemoteView: View {
    public let deviceName: String
    public let state: OrchardRemoteAttributes.ContentState

    @Environment(\.colorScheme) private var colorScheme

    public init(deviceName: String, state: OrchardRemoteAttributes.ContentState) {
        self.deviceName = deviceName
        self.state = state
    }

    private var invertedForeground: Color {
        colorScheme == .dark ? .black : .white
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerBlock

            if state.hasDeterminateProgress {
                LiveActivityProgressBar(state: state, compact: false)
            }

            LiveActivityControlRow(state: state, compact: false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    // Two-line Apple-native hierarchy: optional leading artwork + compact metadata row + title line
    private var headerBlock: some View {
        HStack(alignment: .center, spacing: 11) {
            if let artworkImage = SharedLiveActivityArtworkStore.loadUIImage(fileName: state.artworkFileName) {
                LiveActivityArtworkThumbnail(image: artworkImage, size: 42, cornerRadius: 9)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: "TV")
                        .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(invertedForeground)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(.primary))

                    Text(metaLine)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    if state.isLive {
                        LiveActivityLiveBadge(compact: false)
                            .padding(.trailing, 6)
                    } else if abs(state.playbackSpeed - 1.0) > 0.05 && state.playbackSpeed > 0 {
                        Text(formatSpeed(state.playbackSpeed))
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary.opacity(0.88))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.12)))
                            .padding(.trailing, 4)
                    }

                    LiveActivityVolumeBadge(level: state.volumeLevel, isMuted: state.isMuted, adaptive: true)
                }

                Text(state.displayTitle)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private var metaLine: String {
        if let appName = state.appName, !appName.isEmpty, appName != state.displayTitle {
            return "\(deviceName) · \(appName)"
        }
        return deviceName
    }

    private func formatSpeed(_ speed: Double) -> String {
        if abs(speed.rounded() - speed) < 0.01 {
            return "\(Int(speed.rounded())).0x"
        }
        return String(format: "%.2gx", speed)
    }
}

// MARK: - Progress Bar (Shared between Lock Screen & Dynamic Island Expanded)

public struct LiveActivityProgressBar: View {
    public let state: OrchardRemoteAttributes.ContentState
    public let compact: Bool

    public init(state: OrchardRemoteAttributes.ContentState, compact: Bool) {
        self.state = state
        self.compact = compact
    }

    public var body: some View {
        VStack(spacing: compact ? 3 : 4) {
            if let timerRange = state.playbackTimerRange {
                ProgressView(timerInterval: timerRange, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(compact ? Color.white : Color.primary)
                .frame(height: compact ? 3 : 4)

                if !compact {
                    HStack(spacing: 0) {
                        Text(timerInterval: timerRange, countsDown: false)
                            .multilineTextAlignment(.leading)
                        Text("-\(Text(timerInterval: timerRange, countsDown: true))")
                            .multilineTextAlignment(.trailing)
                    }
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            } else {
                GeometryReader { geo in
                    let fillWidth = max(0, geo.size.width * state.progressFraction)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(compact ? Color.white.opacity(0.16) : Color.primary.opacity(0.18))
                            .frame(height: compact ? 3 : 4)
                        Capsule()
                            .fill(compact ? Color.white : Color.primary)
                            .frame(width: fillWidth, height: compact ? 3 : 4)
                    }
                }
                .frame(height: compact ? 3 : 4)

                if !compact {
                    HStack {
                        Text(formatDuration(state.positionMs))
                        Spacer()
                        Text("-\(formatDuration(max(0, state.durationMs - state.positionMs)))")
                    }
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func formatDuration(_ ms: Int64) -> String {
        let totalSeconds = max(0, Int(ms / 1000))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

// MARK: - 5-Group Interactive Control Row (Fits 375pt–440pt Screens & Dynamic Island Cleanly)

public struct LiveActivityControlRow: View {
    public let state: OrchardRemoteAttributes.ContentState
    public let compact: Bool

    @Environment(\.colorScheme) private var colorScheme

    public init(state: OrchardRemoteAttributes.ContentState, compact: Bool) {
        self.state = state
        self.compact = compact
    }

    // Sized so total min width is ~286pt (fits 375pt SE/mini 311pt net width and Dynamic Island 326pt width)
    private var buttonSize: CGFloat { compact ? 36 : 40 }
    private var playWidth: CGFloat { compact ? 42 : 46 }
    private var volHalfWidth: CGFloat { compact ? 35 : 39 }
    private var iconSize: CGFloat { compact ? 14.5 : 16.5 }
    private var playIconSize: CGFloat { compact ? 15.5 : 17.5 }
    private var buttonFill: Color {
        compact ? Color(red: 0.173, green: 0.173, blue: 0.18) : Color.primary.opacity(0.12)
    }
    private var buttonStroke: Color {
        compact ? Color.white.opacity(0.08) : Color.primary.opacity(0.10)
    }
    private var iconForeground: Color {
        compact ? .white : .primary
    }
    private var primaryFill: Color {
        compact ? .white : .primary
    }
    private var primaryForeground: Color {
        compact ? .black : (colorScheme == .dark ? .black : .white)
    }
    private var skipDisabled: Bool { !state.allowsSkipButtons }

    public var body: some View {
        HStack(spacing: compact ? 7 : 8) {
            // 1. Rewind 10s
            Button(intent: TVSkipIntent(seconds: -10)) {
                Image(systemName: "gobackward.10")
                    .font(.system(size: iconSize, weight: .medium))
                    .foregroundStyle(iconForeground)
                    .frame(width: buttonSize, height: buttonSize)
                    .background(Circle().fill(buttonFill))
                    .overlay(Circle().strokeBorder(buttonStroke, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .disabled(skipDisabled)
            .opacity(skipDisabled ? 0.34 : 1.0)

            // 2. Play / Pause (high-contrast primary action)
            Button(intent: TVPlayPauseIntent()) {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: playIconSize, weight: .semibold))
                    .foregroundStyle(primaryForeground)
                    .frame(width: playWidth, height: buttonSize)
                    .background(Capsule().fill(primaryFill))
            }
            .buttonStyle(.plain)

            // 3. Forward 10s
            Button(intent: TVSkipIntent(seconds: 10)) {
                Image(systemName: "goforward.10")
                    .font(.system(size: iconSize, weight: .medium))
                    .foregroundStyle(iconForeground)
                    .frame(width: buttonSize, height: buttonSize)
                    .background(Circle().fill(buttonFill))
                    .overlay(Circle().strokeBorder(buttonStroke, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .disabled(skipDisabled)
            .opacity(skipDisabled ? 0.34 : 1.0)

            Spacer(minLength: compact ? 4 : 6)

            // 4. Mute toggle (inverted when muted)
            Button(intent: TVMuteIntent()) {
                Image(systemName: state.isMuted ? "speaker.slash.fill" : "speaker.slash")
                    .font(.system(size: iconSize - 1, weight: .medium))
                    .foregroundStyle(state.isMuted ? primaryForeground : iconForeground)
                    .frame(width: buttonSize, height: buttonSize)
                    .background(Circle().fill(state.isMuted ? primaryFill : buttonFill))
                    .overlay(
                        Circle().strokeBorder(
                            state.isMuted ? Color.clear : buttonStroke,
                            lineWidth: 0.5
                        )
                    )
            }
            .buttonStyle(.plain)

            // 5. Compact paired Volume Down / Volume Up capsule with concentric inner icon padding
            HStack(spacing: 0) {
                Button(intent: TVVolumeStepIntent(delta: -1)) {
                    Image(systemName: "speaker.minus.fill")
                        .font(.system(size: iconSize - 2, weight: .medium))
                        .foregroundStyle(iconForeground)
                        .frame(width: volHalfWidth, height: buttonSize)
                        .padding(.leading, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(compact ? Color.white.opacity(0.14) : Color.primary.opacity(0.18))
                    .frame(width: 0.75, height: buttonSize * 0.44)

                Button(intent: TVVolumeStepIntent(delta: 1)) {
                    Image(systemName: "speaker.plus.fill")
                        .font(.system(size: iconSize - 2, weight: .medium))
                        .foregroundStyle(iconForeground)
                        .frame(width: volHalfWidth, height: buttonSize)
                        .padding(.trailing, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(Capsule().fill(buttonFill))
            .overlay(Capsule().strokeBorder(buttonStroke, lineWidth: 0.5))
        }
    }
}

public struct LiveActivityVolumeBadge: View {
    public let level: Int
    public let isMuted: Bool
    public let adaptive: Bool

    public init(level: Int, isMuted: Bool, adaptive: Bool = false) {
        self.level = level
        self.isMuted = isMuted
        self.adaptive = adaptive
    }

    public var body: some View {
        HStack(spacing: 3.5) {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(
                    adaptive
                        ? (isMuted ? Color.primary : Color.primary.opacity(0.75))
                        : (isMuted ? Color.white : Color.white.opacity(0.75))
                )

            Text(verbatim: "\(level)")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(
                    adaptive
                        ? (isMuted ? Color.primary.opacity(0.45) : Color.primary.opacity(0.75))
                        : (isMuted ? Color.white.opacity(0.5) : Color.white.opacity(0.75))
                )
        }
    }
}

public struct LiveActivityLiveBadge: View {
    public let compact: Bool

    public init(compact: Bool) {
        self.compact = compact
    }

    public var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color(red: 1.0, green: 0.27, blue: 0.23))
                .frame(width: compact ? 5.5 : 6, height: compact ? 5.5 : 6)
            Text("LIVE")
                .font(.system(size: compact ? 9.5 : 10, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(compact ? Color.white : Color.primary)
        }
    }
}
