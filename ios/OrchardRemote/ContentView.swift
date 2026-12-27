import CompanionClient
import SwiftUI

/// Pure OLED black Apple TV iOS Remote UI (1:1 Apple TV Remote proportions + Design 2 App Popover).
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var viewModel: RemoteViewModel

    private let sideCircleSize: CGFloat = 74
    private let centerCircleSize: CGFloat = 114
    private let clusterSpacing: CGFloat = 16

    var body: some View {
        ZStack {
            // Pure OLED black canvas
            Color.black.ignoresSafeArea()

            // Hidden MPVolumeView to intercept side volume keys without showing system HUD
            HiddenSystemVolumeHost(controller: viewModel.hardwareVolume)
                .frame(width: 1, height: 1)
                .opacity(0.0001)
                .allowsHitTesting(false)

            VStack(spacing: 14) {
                topBar

                if viewModel.isKeyboardPresented {
                    // State 4: Native Apple TV Remote inline text input state
                    InlineKeyboardStageView(
                        text: $viewModel.keyboardText,
                        fieldTraits: viewModel.imeFieldTraits,
                        completions: viewModel.imeCompletions,
                        onNavigate: viewModel.navigate,
                        onSelectTap: viewModel.selectTap,
                        onTextEdited: viewModel.handleLocalKeyboardEdit,
                        onComposingChanged: viewModel.handleLocalKeyboardComposingChanged,
                        onSelectCompletion: viewModel.selectImeCompletion,
                        onSubmit: { text in
                            viewModel.sendTextToTV(text)
                            viewModel.dismissKeyboard(closeTVInput: false)
                        },
                        onBackspace: viewModel.sendBackspace,
                        onDismiss: {
                            viewModel.dismissKeyboard(closeTVInput: true)
                        }
                    )
                    .transition(.opacity)
                } else {
                    // States 1 / 2 / 3 / 5: Remote navigation & media playback
                    if viewModel.playbackSurfaceFlags.isPlayingMedia {
                        NowPlayingStripHost(viewModel: viewModel)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    ZStack(alignment: .top) {
                        mainControlSurface

                        HStack(alignment: .top) {
                            // Targeted floating Cast pill in Smart Banner mode (only for recognized TV media links)
                            if viewModel.statusToastMessage == nil,
                               let pendingLink = viewModel.pendingClipboardLink,
                               viewModel.pairedProfile?.isRemotePaired == true {
                                HStack(spacing: 0) {
                                    Button {
                                        HapticsEngine.shared.buttonClick()
                                        viewModel.castPendingClipboardLink()
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: viewModel.clipboardBannerIcon(for: pendingLink))
                                                .font(.system(size: 13, weight: .semibold))
                                            Text(viewModel.clipboardBannerTitle(for: pendingLink))
                                                .font(.system(size: 13, weight: .semibold))
                                                .lineLimit(1)
                                        }
                                        .foregroundStyle(.white.opacity(0.95))
                                        .padding(.leading, 13)
                                        .padding(.trailing, 8)
                                        .frame(height: 38)
                                    }
                                    .buttonStyle(ScalePressButtonStyle())

                                    Button {
                                        HapticsEngine.shared.navigationTick(intensity: 0.35)
                                        viewModel.dismissClipboardCastHint()
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 10.5, weight: .bold))
                                            .foregroundStyle(.white.opacity(0.5))
                                            .frame(width: 28, height: 38)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(ScalePressButtonStyle())
                                    .accessibilityLabel("Dismiss link banner")
                                }
                                .background(
                                    Capsule()
                                        .fill(Color(red: 0.22, green: 0.22, blue: 0.24))
                                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                                )
                                .transition(.scale(scale: 0.85, anchor: .topLeading).combined(with: .opacity))
                            }

                            Spacer(minLength: 0)

                            // Subtle floating keyboard recall pill only when TV IME is active while user dismissed phone keyboard
                            if viewModel.isTVExpectingKeyboard {
                                Button {
                                    HapticsEngine.shared.buttonClick()
                                    viewModel.openKeyboardManually()
                                } label: {
                                    Image(systemName: "keyboard")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .frame(width: 40, height: 40)
                                        .background(
                                            Circle()
                                                .fill(Color(red: 0.22, green: 0.22, blue: 0.24))
                                                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                                        )
                                }
                                .buttonStyle(ScalePressButtonStyle())
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                                .accessibilityLabel("Show TV Keyboard")
                            }
                        }
                        .padding(.top, 14)
                        .padding(.horizontal, 14)

                        if let toast = viewModel.statusToastMessage {
                            HStack(spacing: 6) {
                                Image(systemName: viewModel.statusToastIcon)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                                Text(toast)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(
                                Capsule()
                                    .fill(Color(red: 0.16, green: 0.16, blue: 0.18).opacity(0.96))
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                                    .shadow(color: .black.opacity(0.45), radius: 10, x: 0, y: 4)
                            )
                            .padding(.top, 14)
                            .allowsHitTesting(false)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }

                    bottomCluster
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, viewModel.isKeyboardPresented ? 6 : 14)
            .animation(.spring(response: 0.28, dampingFraction: 0.88), value: viewModel.playbackSurfaceFlags.isPlayingMedia)
            .animation(.spring(response: 0.28, dampingFraction: 0.88), value: viewModel.isKeyboardPresented)

            // Apple-style side volume bar isolated in its own view so volume steps never re-evaluate ContentView
            SideVolumeHUDHost(viewModel: viewModel)
                .zIndex(5)

            // Design 2: Always-mounted, zero-ghost-hit-testing overlay isolated so tvApps/appIcons updates
            // never re-evaluate the main touchpad or bottom cluster
            AppLauncherOverlayHost(
                viewModel: viewModel,
                sideCircleSize: sideCircleSize,
                centerCircleSize: centerCircleSize,
                clusterSpacing: clusterSpacing
            )
            .zIndex(9)

            // `ⓘ` Media Info / Speed / Queue frosted overlay (isolated so nowPlaying/artwork never invalidate ContentView)
            MediaInfoOverlayHost(viewModel: viewModel)
                .zIndex(12)
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.88), value: viewModel.isMediaInfoPresented)
        .sheet(
            isPresented: $viewModel.isDeviceSheetPresented,
            onDismiss: {
                viewModel.consumePendingKeyboardOpenIfNeeded()
                viewModel.refreshClipboardCastHint(delayNanoseconds: 250_000_000)
            }
        ) {
            DevicePairingSheetView(viewModel: viewModel)
        }
        .onChange(of: scenePhase) { _, newPhase in
            viewModel.handleScenePhase(newPhase)
        }
        .onAppear {
            viewModel.handleScenePhase(.active)
            if viewModel.pairedProfile == nil {
                viewModel.isDeviceSheetPresented = true
            }
        }
    }

    // MARK: - Top Bar: [Mute] [TV Device Pill ›] [Power]

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                viewModel.toggleMute()
            } label: {
                Image(systemName: viewModel.isMuted ? "speaker.slash.fill" : "speaker.slash")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(viewModel.isMuted ? .black : .white)
                    .frame(width: 48, height: 48)
                    .background(
                        Circle()
                            .fill(viewModel.isMuted ? Color.white : Color(red: 0.173, green: 0.173, blue: 0.18))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
                    )
            }
            .buttonStyle(ScalePressButtonStyle())
            .accessibilityLabel("Mute")

            Button {
                HapticsEngine.shared.navigationTick()
                viewModel.isDeviceSheetPresented = true
            } label: {
                HStack(spacing: 7) {
                    Text(verbatim: "TV")
                        .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white))

                    Text(viewModel.deviceDisplayName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.42))
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    Capsule()
                        .fill(Color(red: 0.11, green: 0.11, blue: 0.118))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 0.5))
                )
            }
            .buttonStyle(ScalePressButtonStyle())
            .accessibilityLabel("Select TV or remote settings")

            TactileActionCircle(
                diameter: 48,
                fill: Color(red: 0.173, green: 0.173, blue: 0.18),
                strokeOpacity: 0.08,
                longPressDurationSeconds: 0.45,
                onTap: {
                    if !viewModel.remoteClient.isPoweredOn {
                        viewModel.powerToggle()
                    } else {
                        HapticsEngine.shared.navigationTick(intensity: 0.35)
                    }
                },
                onLongPress: {
                    viewModel.powerToggle()
                }
            ) {
                Image(systemName: "power")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Power")
            .accessibilityHint(
                viewModel.powerStandbyMode == .tvCec
                    ? "Press and hold to sleep TV via CEC, tap to wake"
                    : "Press and hold to sleep box only, tap to wake"
            )
        }
    }

    // MARK: - Main Control Surface (Touchpad or D-Pad)

    @ViewBuilder
    private var mainControlSurface: some View {
        let flags = viewModel.playbackSurfaceFlags
        if viewModel.controlMode == .touchpad {
            TouchpadView(
                showPlaybackControls: flags.isPlayingMedia,
                isLive: flags.isLive,
                canSkipPrevious: flags.canSkipPrevious,
                canSkipNext: flags.canSkipNext,
                onNavigate: viewModel.navigate,
                onSelectTap: viewModel.selectTap,
                onSelectLongPressStart: viewModel.selectLongPressStart,
                onSelectLongPressEnd: viewModel.selectLongPressEnd,
                onSkipBack10: { viewModel.skipRelative(seconds: -10) },
                onSkipForward10: { viewModel.skipRelative(seconds: 10) },
                onSkipPrevious: viewModel.skipPrevious,
                onSkipNext: viewModel.skipNext,
                onShowInfo: {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        viewModel.isMediaInfoPresented = true
                    }
                },
                onToggleCaptions: viewModel.toggleCaptions
            )
        } else {
            DPadView(
                showPlaybackControls: flags.isPlayingMedia,
                isLive: flags.isLive,
                canSkipPrevious: flags.canSkipPrevious,
                canSkipNext: flags.canSkipNext,
                onNavigate: viewModel.navigate,
                onSelectTap: viewModel.selectTap,
                onSelectLongPressStart: viewModel.selectLongPressStart,
                onSelectLongPressEnd: viewModel.selectLongPressEnd,
                onSkipBack10: { viewModel.skipRelative(seconds: -10) },
                onSkipForward10: { viewModel.skipRelative(seconds: 10) },
                onSkipPrevious: viewModel.skipPrevious,
                onSkipNext: viewModel.skipNext,
                onShowInfo: {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        viewModel.isMediaInfoPresented = true
                    }
                },
                onToggleCaptions: viewModel.toggleCaptions
            )
        }
    }

    // MARK: - Bottom Iconic 3-Circle Cluster (Exact Apple TV Remote Tight Centered Proportions: 74 | 114 | 74)

    private var bottomCluster: some View {
        HStack(spacing: clusterSpacing) {
            // Left: Play / Pause (74pt)
            Button {
                viewModel.togglePlayPause()
            } label: {
                Image(systemName: "playpause.fill")
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(.white)
                    .frame(width: sideCircleSize, height: sideCircleSize)
                    .background(
                        Circle()
                            .fill(Color(red: 0.173, green: 0.173, blue: 0.18))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5))
                    )
            }
            .buttonStyle(ScalePressButtonStyle())
            .accessibilityLabel("Play or Pause")

            // Center: Iconic large Back circle (114pt, sleek light chevron matching Apple TV Remote)
            TactileActionCircle(
                diameter: centerCircleSize,
                fill: Color(red: 0.173, green: 0.173, blue: 0.18),
                strokeOpacity: 0.08,
                longPressDurationSeconds: 0.28,
                onTap: {
                    HapticsEngine.shared.buttonClick()
                    viewModel.backTap()
                },
                onLongPress: {
                    HapticsEngine.shared.heavyPulse()
                    viewModel.homeTap()
                }
            ) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.white)
                    .offset(x: -2)
            }
            .accessibilityLabel("Back")
            .accessibilityHint("Tap to go back, press and hold to return Home")

            // Right: TV / Home circle (74pt; 0ms UIControl tap = Home, crisp 200ms native long-press = App Launcher)
            TactileActionCircle(
                diameter: sideCircleSize,
                fill: Color(red: 0.173, green: 0.173, blue: 0.18),
                strokeOpacity: 0.07,
                longPressDurationSeconds: 0.20,
                onTap: {
                    HapticsEngine.shared.buttonClick()
                    viewModel.homeTap()
                },
                onLongPress: {
                    viewModel.toggleAppPopover()
                }
            ) {
                Image(systemName: "tv")
                    .font(.system(size: 23, weight: .regular))
                    .foregroundStyle(.white)
            }
            .opacity(viewModel.isAppPopoverPresented ? 0 : 1)
            .accessibilityLabel("Home and Apps")
            .accessibilityHint("Tap for Home screen, press and hold for quick app launcher")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
    }
}

private struct NowPlayingStripHost: View {
    let viewModel: RemoteViewModel

    var body: some View {
        NowPlayingStripView(
            state: viewModel.nowPlaying,
            onSeekTo: viewModel.seekTo,
            onBlindScrubStep: viewModel.blindScrubStep
        )
    }
}

private struct MediaInfoOverlayHost: View {
    let viewModel: RemoteViewModel

    var body: some View {
        if viewModel.isMediaInfoPresented {
            ZStack {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .onTapGesture {
                        HapticsEngine.shared.navigationTick(intensity: 0.3)
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                            viewModel.isMediaInfoPresented = false
                        }
                    }
                    .transition(.opacity)

                MediaInfoSheetView(
                    state: viewModel.nowPlaying,
                    artwork: viewModel.currentArtwork,
                    onSetSpeed: viewModel.setPlaybackSpeed,
                    onSkipPrevious: viewModel.skipPrevious,
                    onSkipNext: viewModel.skipNext,
                    onSkipQueueItem: viewModel.skipToQueueItem,
                    onCustomAction: viewModel.sendMediaCustomAction,
                    onDismiss: {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                            viewModel.isMediaInfoPresented = false
                        }
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}

private struct SideVolumeHUDHost: View {
    let viewModel: RemoteViewModel

    var body: some View {
        Group {
            if viewModel.showVolumeHUD {
                VStack {
                    HStack {
                        SideVolumeHUDView(
                            level: viewModel.hudVolumeLevel,
                            maxLevel: viewModel.volumeMax,
                            isMuted: viewModel.hudIsMuted,
                            stage: viewModel.volumeHUDStage,
                            isBluetoothAudio: viewModel.isBluetoothAudioActive,
                            audioDeviceName: viewModel.activeAudioDeviceName,
                            onDragChanged: viewModel.handleVolumeHUDDragChanged,
                            onDragEnded: viewModel.handleVolumeHUDDragEnded,
                            onBoundaryHit: viewModel.handleVolumeHUDBoundaryHit
                        )
                        .padding(.leading, 4)
                        .padding(.top, 128)
                        Spacer()
                    }
                    Spacer()
                }
                .transition(
                    .asymmetric(
                        insertion: .move(edge: .leading).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    )
                )
            }
        }
    }
}

private struct AppLauncherOverlayHost: View {
    let viewModel: RemoteViewModel
    let sideCircleSize: CGFloat
    let centerCircleSize: CGFloat
    let clusterSpacing: CGFloat

    var body: some View {
        let isPresented = viewModel.isAppPopoverPresented
        ZStack {
            Color.black.opacity(isPresented ? 0.48 : 0)
                .ignoresSafeArea(edges: .bottom)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard viewModel.isAppPopoverPresented else { return }
                    HapticsEngine.shared.navigationTick(intensity: 0.3)
                    withAnimation(.spring(response: 0.2, dampingFraction: 0.88)) {
                        viewModel.isAppPopoverPresented = false
                    }
                }
                .allowsHitTesting(isPresented)

            AppLauncherPopoverView(
                apps: viewModel.tvApps,
                isCompanionPaired: viewModel.pairedProfile?.companionToken != nil,
                canCastLink: viewModel.pairedProfile?.isRemotePaired == true,
                isLoadingApps: viewModel.isLoadingApps,
                iconProvider: viewModel.icon(for:),
                onSelectApp: viewModel.launchApp,
                onCastClipboardLink: viewModel.castClipboardLink,
                onOpenPairing: {
                    withAnimation(.spring(response: 0.2, dampingFraction: 0.88)) {
                        viewModel.isAppPopoverPresented = false
                    }
                    viewModel.isDeviceSheetPresented = true
                },
                onDismiss: {
                    withAnimation(.spring(response: 0.2, dampingFraction: 0.88)) {
                        viewModel.isAppPopoverPresented = false
                    }
                }
            )
            .scaleEffect(isPresented ? 1.0 : 0.72, anchor: .bottomTrailing)
            .opacity(isPresented ? 1.0 : 0.0)
            .allowsHitTesting(isPresented)

            // Active solid-white [TV] circle above scrim; immediately yields hit-testing at 0ms when dismissed
            VStack {
                Spacer()
                HStack(spacing: clusterSpacing) {
                    Color.clear
                        .frame(width: sideCircleSize, height: sideCircleSize)
                        .allowsHitTesting(false)
                    Color.clear
                        .frame(width: centerCircleSize, height: centerCircleSize)
                        .allowsHitTesting(false)
                    Button {
                        guard viewModel.isAppPopoverPresented else { return }
                        HapticsEngine.shared.navigationTick(intensity: 0.35)
                        withAnimation(.spring(response: 0.2, dampingFraction: 0.88)) {
                            viewModel.isAppPopoverPresented = false
                        }
                    } label: {
                        Image(systemName: "tv")
                            .font(.system(size: 23, weight: .regular))
                            .foregroundStyle(.black)
                            .frame(width: sideCircleSize, height: sideCircleSize)
                            .background(Circle().fill(Color.white))
                            .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 4)
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .accessibilityLabel("Close App Launcher")
                }
                .padding(.top, 2)
                .padding(.bottom, 14)
            }
            .opacity(isPresented ? 1.0 : 0.0)
            .allowsHitTesting(isPresented)
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.74), value: isPresented)
    }
}

private enum TactileTouchPhase {
    case idle
    case pressed
    case charging
}

/// True UIKit `UIControl`-backed tactile circle button that receives `touchesBegan` at 0ms
/// without SwiftUI `DragGesture`'s ~200ms bottom-edge system gesture gate delay.
private struct TactileActionCircle<Label: View>: View {
    let diameter: CGFloat
    let fill: Color
    let strokeOpacity: Double
    let longPressDurationSeconds: TimeInterval
    let onTap: () -> Void
    let onLongPress: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var phase: TactileTouchPhase = .idle

    private var currentScale: CGFloat {
        switch phase {
        case .idle: return 1.0
        case .pressed: return 0.93
        case .charging: return 1.05
        }
    }

    private var currentFill: Color {
        switch phase {
        case .idle: return fill
        case .pressed: return Color(red: 0.24, green: 0.24, blue: 0.26)
        case .charging: return Color(red: 0.29, green: 0.29, blue: 0.31)
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(currentFill)
                .overlay(
                    Circle().strokeBorder(
                        Color.white.opacity(phase == .charging ? 0.26 : (phase == .pressed ? strokeOpacity * 2.2 : strokeOpacity)),
                        lineWidth: phase == .charging ? 0.9 : 0.5
                    )
                )
                .overlay(label())
                .scaleEffect(currentScale)
                .animation(
                    phase == .charging
                        ? .spring(response: 0.18, dampingFraction: 0.68)
                        : .spring(response: 0.12, dampingFraction: 0.8),
                    value: phase
                )
                .allowsHitTesting(false)

            NativeTouchControlOverlay(
                longPressDuration: longPressDurationSeconds,
                onPhaseChange: { newPhase in
                    phase = newPhase
                },
                onTap: onTap,
                onLongPress: onLongPress
            )
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .accessibilityAddTraits(.isButton)
    }
}

private struct NativeTouchControlOverlay: UIViewRepresentable {
    let longPressDuration: TimeInterval
    let onPhaseChange: (TactileTouchPhase) -> Void
    let onTap: () -> Void
    let onLongPress: () -> Void

    func makeUIView(context: Context) -> TouchControlView {
        let view = TouchControlView()
        view.longPressDuration = longPressDuration
        view.onPhaseChange = onPhaseChange
        view.onTap = onTap
        view.onLongPress = onLongPress
        return view
    }

    func updateUIView(_ uiView: TouchControlView, context: Context) {
        uiView.longPressDuration = longPressDuration
        uiView.onPhaseChange = onPhaseChange
        uiView.onTap = onTap
        uiView.onLongPress = onLongPress
    }

    final class TouchControlView: UIControl {
        var longPressDuration: TimeInterval = 0.20
        var onPhaseChange: ((TactileTouchPhase) -> Void)?
        var onTap: (() -> Void)?
        var onLongPress: (() -> Void)?

        private var chargeWorkItem: DispatchWorkItem?
        private var holdWorkItem: DispatchWorkItem?
        private var didTriggerLongPress = false
        private var isTrackingTouch = false
        private var touchOrigin: CGPoint = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first else { return }
            cancelPending()
            isTrackingTouch = true
            didTriggerLongPress = false
            touchOrigin = touch.location(in: self)
            onPhaseChange?(.pressed)
            HapticsEngine.shared.prepare()

            let chargeDelay = min(0.085, longPressDuration * 0.45)
            let charge = DispatchWorkItem { [weak self] in
                guard let self, self.isTrackingTouch, !self.didTriggerLongPress else { return }
                self.onPhaseChange?(.charging)
            }
            chargeWorkItem = charge
            DispatchQueue.main.asyncAfter(deadline: .now() + chargeDelay, execute: charge)

            let hold = DispatchWorkItem { [weak self] in
                guard let self, self.isTrackingTouch else { return }
                self.didTriggerLongPress = true
                self.isTrackingTouch = false
                self.onPhaseChange?(.idle)
                self.onLongPress?()
            }
            holdWorkItem = hold
            DispatchQueue.main.asyncAfter(deadline: .now() + longPressDuration, execute: hold)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard isTrackingTouch, let touch = touches.first else { return }
            let loc = touch.location(in: self)
            let dist = hypot(loc.x - touchOrigin.x, loc.y - touchOrigin.y)
            if dist > max(40, bounds.width * 0.6) {
                cancelPending()
                isTrackingTouch = false
                onPhaseChange?(.idle)
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            let shouldTap = isTrackingTouch && !didTriggerLongPress
            cancelPending()
            isTrackingTouch = false
            didTriggerLongPress = false
            onPhaseChange?(.idle)
            if shouldTap {
                onTap?()
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            cancelPending()
            isTrackingTouch = false
            didTriggerLongPress = false
            onPhaseChange?(.idle)
        }

        private func cancelPending() {
            chargeWorkItem?.cancel()
            chargeWorkItem = nil
            holdWorkItem?.cancel()
            holdWorkItem = nil
        }
    }
}
