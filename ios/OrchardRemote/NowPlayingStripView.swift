import CompanionClient
import SwiftUI

/// Minimal Apple TV-style dark progress strip rendered directly above the touchpad
/// during active media playback:
/// - Tier 1 (VOD): single-line title + optional non-1.0x speed pill + 3-layer scrubbable bar
///   (track + bufferedPosition gray layer + white elapsed fill) + elapsed / remaining times.
/// - Tier 1 (Live): collapses progress bar into a clean `● LIVE` badge.
/// - Tier 2 (Audio fallback, e.g. BV): displays accessibility-extracted title + subtle tactile
///   blind-scrub tick rail for stepped rewind/fast-forward.
struct NowPlayingStripView: View {
    let state: NowPlayingState
    let onSeekTo: (Int64) -> Void
    let onBlindScrubStep: (Int) -> Void

    @State private var isScrubbing = false
    @State private var scrubFraction: Double = 0

    // Blind-scrub gesture state
    @State private var blindDragOffset: CGFloat = 0
    @State private var blindLastStep: Int = 0
    @State private var blindCumulativeSec: Int = 0
    @State private var isBlindDragging = false

    private let blindStepWidth: CGFloat = 30
    private let secondsPerBlindStep: Int = 10

    var body: some View {
        VStack(spacing: 8) {
            if state.tier == .session || state.isLive {
                sessionHeader
                if !state.isLive && state.durationMs > 0 {
                    sessionTimeline
                }
            } else if state.tier == .audioFallback {
                blindHeader
                blindScrubTrack
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(red: 0.11, green: 0.11, blue: 0.118)) // #1C1C1E
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.065), lineWidth: 0.5)
                )
        )
    }

    // MARK: - Tier 1 (MediaSession)

    private var sessionHeader: some View {
        HStack(spacing: 8) {
            Text(displayTitle)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)

            Spacer(minLength: 6)

            if state.isLive {
                HStack(spacing: 5) {
                    if let appName = state.appName, !appName.isEmpty {
                        Text(appName)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(.white.opacity(0.52))
                    }
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color(red: 1.0, green: 0.27, blue: 0.23))
                            .frame(width: 6, height: 6)
                        Text("LIVE")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.4)
                            .foregroundStyle(.white)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    if abs(state.playbackSpeed - 1.0) > 0.05 && state.playbackSpeed > 0 {
                        Text(formatSpeed(state.playbackSpeed))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.86))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.12)))
                    }
                    if let appName = state.appName, !appName.isEmpty {
                        Text(appName)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(.white.opacity(0.52))
                    }
                }
            }
        }
    }

    private var sessionTimeline: some View {
        TimelineView(.periodic(from: .now, by: state.isPlaying && !isScrubbing ? 1.0 : 60.0)) { context in
            let interpolatedMs = PlaybackProgressInterpolator.currentPositionMs(for: state, at: context.date)
            let duration = max(Int64(1), state.durationMs)
            let liveFraction = min(1.0, max(0.0, Double(interpolatedMs) / Double(duration)))
            let activeFraction = isScrubbing ? scrubFraction : liveFraction
            let bufferedFraction = min(1.0, max(activeFraction, Double(state.bufferedPositionMs) / Double(duration)))
            let shownMs = isScrubbing ? Int64(activeFraction * Double(duration)) : interpolatedMs
            let remainingMs = max(Int64(0), duration - shownMs)

            VStack(spacing: 2) {
                GeometryReader { geo in
                    let width = max(1, geo.size.width)
                    ZStack(alignment: .leading) {
                        // Base track
                        Capsule()
                            .fill(Color.white.opacity(0.12))
                            .frame(height: isScrubbing ? 6 : 4)

                        // Buffered progress gray layer
                        if bufferedFraction > activeFraction {
                            Capsule()
                                .fill(Color.white.opacity(0.26))
                                .frame(width: width * bufferedFraction, height: isScrubbing ? 6 : 4)
                        }

                        // Elapsed white fill
                        Capsule()
                            .fill(Color.white)
                            .frame(width: width * activeFraction, height: isScrubbing ? 6 : 4)

                        // Subtle scrubber knob
                        if state.canSeek {
                            Circle()
                                .fill(Color.white)
                                .frame(width: isScrubbing ? 13 : 9, height: isScrubbing ? 13 : 9)
                                .offset(x: max(0, min(width - (isScrubbing ? 13 : 9), width * activeFraction - (isScrubbing ? 6.5 : 4.5))))
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard state.canSeek else { return }
                                if !isScrubbing {
                                    isScrubbing = true
                                    HapticsEngine.shared.navigationTick(intensity: 0.4)
                                }
                                scrubFraction = min(1.0, max(0.0, Double(value.location.x / width)))
                            }
                            .onEnded { value in
                                guard state.canSeek else { return }
                                let finalFraction = min(1.0, max(0.0, Double(value.location.x / width)))
                                let targetMs = Int64(finalFraction * Double(duration))
                                isScrubbing = false
                                HapticsEngine.shared.buttonClick()
                                onSeekTo(targetMs)
                            }
                    )
                }
                .frame(height: 30)
                .animation(.easeOut(duration: 0.14), value: isScrubbing)

                HStack {
                    Text(formatTimestamp(shownMs))
                    Spacer()
                    Text("-\(formatTimestamp(remainingMs))")
                }
                .font(.system(size: 10.5, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.52))
            }
        }
    }

    // MARK: - Tier 2 (Audio Fallback / BV Blind Scrub)

    private var blindHeader: some View {
        HStack(spacing: 8) {
            Text(displayTitle)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)

            Spacer(minLength: 6)

            if isBlindDragging && blindCumulativeSec != 0 {
                Text(blindCumulativeSec > 0 ? String(localized: "+\(blindCumulativeSec)s") : String(localized: "\(blindCumulativeSec)s"))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            } else {
                Text(state.appName ?? String(localized: "Playing"))
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.white.opacity(0.52))
            }
        }
    }

    private var blindScrubTrack: some View {
        HStack(spacing: 0) {
            ForEach(0..<23, id: \.self) { index in
                Capsule()
                    .fill(
                        Color.white.opacity(
                            index == 11 ? (isBlindDragging ? 0.95 : 0.72) :
                            (index % 4 == 0 ? 0.4 : 0.2)
                        )
                    )
                    .frame(width: 1.5, height: index == 11 ? 14 : (index % 4 == 0 ? 9 : 6))
                if index < 22 {
                    Spacer(minLength: 0)
                }
            }
        }
        .offset(x: max(-14, min(14, blindDragOffset * 0.2)))
        .frame(height: 32)
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    if !isBlindDragging {
                        isBlindDragging = true
                        blindLastStep = 0
                        blindCumulativeSec = 0
                        HapticsEngine.shared.prepare()
                    }
                    blindDragOffset = value.translation.width
                    let stepIndex = Int((blindDragOffset / blindStepWidth).rounded(.towardZero))
                    if stepIndex != blindLastStep {
                        let deltaSteps = stepIndex - blindLastStep
                        blindLastStep = stepIndex
                        blindCumulativeSec += deltaSteps * secondsPerBlindStep
                        HapticsEngine.shared.navigationTick(intensity: 0.5)
                        onBlindScrubStep(deltaSteps)
                    }
                }
                .onEnded { _ in
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) {
                        blindDragOffset = 0
                        isBlindDragging = false
                    }
                    blindLastStep = 0
                    blindCumulativeSec = 0
                }
        )
    }

    // MARK: - Helpers

    private var displayTitle: String {
        if let title = state.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let appName = state.appName, !appName.isEmpty {
            return appName
        }
        return String(localized: "Now Playing")
    }

    private func formatSpeed(_ speed: Double) -> String {
        if abs(speed.rounded() - speed) < 0.01 {
            return "\(Int(speed.rounded())).0x"
        }
        return String(format: "%.2gx", speed)
    }

    private func formatTimestamp(_ ms: Int64) -> String {
        let totalSeconds = max(0, Int(ms / 1000))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
