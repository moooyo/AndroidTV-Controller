import SwiftUI

/// Minimal Siri Remote-style circular directional ring inside the same 34pt charcoal surface.
/// Uses full-ring polar quadrant hit-testing so 45-degree diagonal taps never fall into dead zones.
struct DPadView: View {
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

    @State private var activeDirection: RemoteNavDirection?
    @State private var repeatTask: Task<Void, Never>?
    @State private var isCenterPressed = false
    @State private var isCenterLongPressing = false
    @State private var centerLongPressTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(Color(red: 0.11, green: 0.11, blue: 0.118)) // #1C1C1E
                .overlay(
                    RoundedRectangle(cornerRadius: 34, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.055), lineWidth: 0.5)
                )

            GeometryReader { proxy in
                let maxSide = min(proxy.size.width, proxy.size.height - (showPlaybackControls ? 58 : 0))
                let ringDiameter = min(230, max(168, maxSide * 0.78))
                let innerDiameter = ringDiameter * 0.4
                let ringRadius = ringDiameter / 2
                let innerRadius = innerDiameter / 2

                ZStack {
                    // Full-ring polar 4-quadrant touch surface (zero diagonal dead zones)
                    ZStack {
                        Circle()
                            .fill(Color(red: 0.173, green: 0.173, blue: 0.18)) // #2C2C2E
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5))

                        directionChevron(.up, icon: "chevron.up", offset: CGSize(width: 0, height: -ringDiameter * 0.35))
                        directionChevron(.down, icon: "chevron.down", offset: CGSize(width: 0, height: ringDiameter * 0.35))
                        directionChevron(.left, icon: "chevron.left", offset: CGSize(width: -ringDiameter * 0.35, height: 0))
                        directionChevron(.right, icon: "chevron.right", offset: CGSize(width: ringDiameter * 0.35, height: 0))
                    }
                    .frame(width: ringDiameter, height: ringDiameter)
                    .contentShape(Circle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { value in
                                let dx = value.location.x - ringRadius
                                let dy = value.location.y - ringRadius
                                let dist = hypot(dx, dy)
                                guard dist > innerRadius * 0.92 else {
                                    stopRepeat()
                                    return
                                }
                                let direction: RemoteNavDirection
                                if abs(dx) > abs(dy) {
                                    direction = dx > 0 ? .right : .left
                                } else {
                                    direction = dy > 0 ? .down : .up
                                }
                                if activeDirection != direction {
                                    startRepeat(direction)
                                }
                            }
                            .onEnded { _ in
                                stopRepeat()
                            }
                    )

                    // Center Select circle
                    Circle()
                        .fill(Color(red: 0.11, green: 0.11, blue: 0.118))
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(isCenterPressed ? 0.24 : 0.09), lineWidth: 0.7)
                        )
                        .frame(width: innerDiameter, height: innerDiameter)
                        .scaleEffect(isCenterPressed ? 0.94 : 1.0)
                        .animation(.spring(response: 0.18, dampingFraction: 0.74), value: isCenterPressed)
                        .contentShape(Circle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in
                                    guard !isCenterPressed else { return }
                                    isCenterPressed = true
                                    centerLongPressTask?.cancel()
                                    centerLongPressTask = Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 380_000_000)
                                        guard !Task.isCancelled, isCenterPressed else { return }
                                        isCenterLongPressing = true
                                        HapticsEngine.shared.heavyPulse()
                                        onSelectLongPressStart()
                                    }
                                }
                                .onEnded { _ in
                                    centerLongPressTask?.cancel()
                                    centerLongPressTask = nil
                                    isCenterPressed = false
                                    if isCenterLongPressing {
                                        isCenterLongPressing = false
                                        onSelectLongPressEnd()
                                    } else {
                                        HapticsEngine.shared.buttonClick()
                                        onSelectTap()
                                    }
                                }
                        )
                        .accessibilityLabel("Select")
                        .accessibilityAddTraits(.isButton)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, showPlaybackControls ? 48 : 0)
            }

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
            }
        }
        .onDisappear {
            stopRepeat()
            centerLongPressTask?.cancel()
            centerLongPressTask = nil
            isCenterPressed = false
            if isCenterLongPressing {
                isCenterLongPressing = false
                onSelectLongPressEnd()
            }
        }
    }

    @ViewBuilder
    private func directionChevron(_ direction: RemoteNavDirection, icon: String, offset: CGSize) -> some View {
        let isActive = activeDirection == direction
        Image(systemName: icon)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white.opacity(isActive ? 1.0 : 0.65))
            .scaleEffect(isActive ? 1.15 : 1.0)
            .animation(.easeOut(duration: 0.1), value: isActive)
            .offset(offset)
            .allowsHitTesting(false)
    }

    private func startRepeat(_ direction: RemoteNavDirection) {
        stopRepeat()
        activeDirection = direction
        HapticsEngine.shared.navigationTick(intensity: 0.6)
        onNavigate(direction)

        repeatTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 320_000_000)
            while !Task.isCancelled {
                HapticsEngine.shared.navigationTick(intensity: 0.4)
                onNavigate(direction)
                try? await Task.sleep(nanoseconds: 105_000_000)
            }
        }
    }

    private func stopRepeat() {
        repeatTask?.cancel()
        repeatTask = nil
        activeDirection = nil
    }
}
