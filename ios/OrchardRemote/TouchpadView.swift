import SwiftUI

enum RemoteNavDirection: Sendable {
    case up
    case down
    case left
    case right
}

/// Pure Apple TV Remote-style matte charcoal touchpad (`#1C1C1E`, 34pt radius).
/// Completely blank during idle navigation; smoothly surfaces the 4 native linear
/// playback icons along its bottom edge only during active media playback.
struct TouchpadView: View {
    let showPlaybackControls: Bool
    let isLive: Bool
    let canSkipPrevious: Bool
    let canSkipNext: Bool
    let onNavigate: (RemoteNavDirection) -> Void
    let onSelectTap: () -> Void
    let onSelectLongPressStart: () -> Void
    let onSelectLongPressEnd: () -> Void
    let onSkipBack10: () -> Void
    let onSkipForward10: () -> Void
    let onSkipPrevious: () -> Void
    let onSkipNext: () -> Void
    let onShowInfo: () -> Void
    let onToggleCaptions: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            // Isolated gesture canvas so 120Hz touchPoint glow updates never invalidate PlaybackBottomIconsBar
            TouchpadGestureCanvas(
                onNavigate: onNavigate,
                onSelectTap: onSelectTap,
                onSelectLongPressStart: onSelectLongPressStart,
                onSelectLongPressEnd: onSelectLongPressEnd
            )

            // Native Apple TV Remote bottom 4 playback icons (only visible during media playback)
            if showPlaybackControls {
                PlaybackBottomIconsBar(
                    isLive: isLive,
                    canSkipPrevious: canSkipPrevious,
                    canSkipNext: canSkipNext,
                    onSkipBack10: onSkipBack10,
                    onSkipForward10: onSkipForward10,
                    onSkipPrevious: onSkipPrevious,
                    onSkipNext: onSkipNext,
                    onShowInfo: onShowInfo,
                    onToggleCaptions: onToggleCaptions
                )
                .padding(.horizontal, 18)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: showPlaybackControls)
    }
}

private struct TouchpadGestureCanvas: View {
    let onNavigate: (RemoteNavDirection) -> Void
    let onSelectTap: () -> Void
    let onSelectLongPressStart: () -> Void
    let onSelectLongPressEnd: () -> Void

    @State private var touchPoint: CGPoint?
    @State private var lastAnchor: CGPoint?
    @State private var hasSwiped = false
    @State private var isLongPressing = false
    @State private var longPressTask: Task<Void, Never>?

    private let firstStepDistance: CGFloat = 22
    private let baseStepDistance: CGFloat = 36
    private let fastStepDistance: CGFloat = 24
    private let tapMaxDistance: CGFloat = 16
    private let longPressDelayNs: UInt64 = 380_000_000

    private static let touchGlowGradient = RadialGradient(
        colors: [Color.white.opacity(0.12), Color.clear],
        center: .center,
        startRadius: 4,
        endRadius: 68
    )

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(Color(red: 0.11, green: 0.11, blue: 0.118)) // #1C1C1E
                .overlay(
                    RoundedRectangle(cornerRadius: 34, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(isLongPressing ? 0.14 : 0.055),
                            lineWidth: 0.5
                        )
                )

            // Persistent glow layer moved via GPU transform/opacity to avoid inserting/removing nodes at 120Hz
            Circle()
                .fill(Self.touchGlowGradient)
                .frame(width: 136, height: 136)
                .offset(
                    x: (touchPoint?.x ?? -200) - 68,
                    y: (touchPoint?.y ?? -200) - 68
                )
                .opacity(touchPoint == nil ? 0 : (isLongPressing ? 1.0 : 0.54))
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged(handleDragChanged)
                .onEnded(handleDragEnded)
        )
        .accessibilityLabel("Touchpad")
        .accessibilityHint("Swipe to navigate, tap to select, press and hold for menu")
        .onDisappear {
            cleanupTimers()
        }
    }

    private func handleDragChanged(_ value: DragGesture.Value) {
        let loc = value.location
        touchPoint = loc

        if lastAnchor == nil {
            lastAnchor = loc
            hasSwiped = false
            HapticsEngine.shared.prepare()
            scheduleLongPress()
            return
        }

        guard let anchor = lastAnchor else { return }
        let dx = loc.x - anchor.x
        let dy = loc.y - anchor.y
        let totalDist = hypot(value.translation.width, value.translation.height)

        if totalDist > 14 {
            longPressTask?.cancel()
            longPressTask = nil
        }

        guard !isLongPressing else { return }

        let velocity = hypot(value.velocity.width, value.velocity.height)
        let threshold: CGFloat
        if !hasSwiped {
            threshold = firstStepDistance
        } else {
            threshold = velocity > 800 ? fastStepDistance : baseStepDistance
        }

        if abs(dx) >= threshold || abs(dy) >= threshold {
            hasSwiped = true
            let direction: RemoteNavDirection
            if abs(dx) > abs(dy) {
                direction = dx > 0 ? .right : .left
            } else {
                direction = dy > 0 ? .down : .up
            }
            lastAnchor = loc
            HapticsEngine.shared.navigationTick(intensity: velocity > 800 ? 0.38 : 0.55)
            onNavigate(direction)
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value) {
        longPressTask?.cancel()
        longPressTask = nil

        if isLongPressing {
            isLongPressing = false
            onSelectLongPressEnd()
            HapticsEngine.shared.navigationTick(intensity: 0.35)
        } else if !hasSwiped {
            let dx = value.translation.width
            let dy = value.translation.height
            let dist = hypot(dx, dy)

            if dist <= tapMaxDistance {
                HapticsEngine.shared.buttonClick()
                onSelectTap()
            } else {
                // Eliminate the previous 18–44pt dead zone: every deliberate short swipe
                // exceeding tap jitter reliably triggers one directional navigation step.
                let direction: RemoteNavDirection
                if abs(dx) > abs(dy) {
                    direction = dx > 0 ? .right : .left
                } else {
                    direction = dy > 0 ? .down : .up
                }
                HapticsEngine.shared.navigationTick(intensity: 0.45)
                onNavigate(direction)
            }
        }

        touchPoint = nil
        lastAnchor = nil
        hasSwiped = false
    }

    private func scheduleLongPress() {
        longPressTask?.cancel()
        longPressTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: longPressDelayNs)
            guard !Task.isCancelled, !hasSwiped, touchPoint != nil else { return }
            isLongPressing = true
            HapticsEngine.shared.heavyPulse()
            onSelectLongPressStart()
        }
    }

    private func cleanupTimers() {
        longPressTask?.cancel()
        longPressTask = nil
        if isLongPressing {
            isLongPressing = false
            onSelectLongPressEnd()
        }
        touchPoint = nil
        lastAnchor = nil
        hasSwiped = false
    }
}

/// Shared bottom 4 linear playback controls embedded along the bottom edge of the Touchpad / D-Pad surface.
/// Uses full 48x44pt HIG hit targets with tactile press feedback to prevent accidental bleed-through to Select.
struct PlaybackBottomIconsBar: View {
    let isLive: Bool
    let canSkipPrevious: Bool
    let canSkipNext: Bool
    let onSkipBack10: () -> Void
    let onSkipForward10: () -> Void
    let onSkipPrevious: () -> Void
    let onSkipNext: () -> Void
    let onShowInfo: () -> Void
    let onToggleCaptions: () -> Void

    var body: some View {
        HStack {
            PlaybackSkipIconButton(
                systemImage: "gobackward.10",
                accessibilityLabel: "Rewind 10 seconds",
                disabled: isLive,
                supportsLongPress: canSkipPrevious,
                onTap: onSkipBack10,
                onLongPress: onSkipPrevious
            )

            Spacer()

            Button {
                HapticsEngine.shared.navigationTick()
                onShowInfo()
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 21, weight: .regular))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 48, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ScalePressButtonStyle())
            .accessibilityLabel("Media Info and Speed")

            Spacer()

            Button {
                HapticsEngine.shared.navigationTick()
                onToggleCaptions()
            } label: {
                Image(systemName: "captions.bubble")
                    .font(.system(size: 21, weight: .regular))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 48, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ScalePressButtonStyle())
            .accessibilityLabel("Subtitles and Captions")

            Spacer()

            PlaybackSkipIconButton(
                systemImage: "goforward.10",
                accessibilityLabel: "Forward 10 seconds",
                disabled: isLive,
                supportsLongPress: canSkipNext,
                onTap: onSkipForward10,
                onLongPress: onSkipNext
            )
        }
    }
}

private struct PlaybackSkipIconButton: View {
    let systemImage: String
    let accessibilityLabel: LocalizedStringKey
    let disabled: Bool
    let supportsLongPress: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void

    @State private var isPressed = false
    @State private var didTriggerLongPress = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 22, weight: .regular))
            .foregroundStyle(.white.opacity(disabled ? 0.3 : 0.92))
            .frame(width: 48, height: 44)
            .scaleEffect(isPressed ? 0.88 : 1.0)
            .opacity(isPressed ? 0.72 : 1.0)
            .animation(.easeOut(duration: 0.12), value: isPressed)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !disabled, !isPressed else { return }
                        isPressed = true
                        didTriggerLongPress = false
                        guard supportsLongPress else { return }
                        holdTask?.cancel()
                        holdTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            guard !Task.isCancelled, isPressed else { return }
                            didTriggerLongPress = true
                            HapticsEngine.shared.heavyPulse()
                            onLongPress()
                        }
                    }
                    .onEnded { _ in
                        holdTask?.cancel()
                        holdTask = nil
                        let shouldTap = isPressed && !didTriggerLongPress && !disabled
                        isPressed = false
                        didTriggerLongPress = false
                        if shouldTap {
                            HapticsEngine.shared.navigationTick()
                            onTap()
                        }
                    }
            )
            .onDisappear {
                holdTask?.cancel()
                holdTask = nil
                isPressed = false
            }
            .accessibilityLabel(accessibilityLabel)
            .accessibilityAddTraits(.isButton)
    }
}
