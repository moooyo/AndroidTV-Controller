import ATVRemoteKit
import AVFoundation
import MediaPlayer
import os
import SwiftUI
import UIKit

/// Intercepts iPhone hardware side volume buttons while the app is active in the foreground
/// and suppresses the iOS system volume HUD by embedding a hidden MPVolumeView.
///
/// Uses a wide `[0.07, 0.93]` safe window with directional reset echo filtering so normal
/// taps and holds perform zero programmatic `MPVolumeSlider` writes during adjustment,
/// recenter asymmetrically at boundaries (giving 11+ uninterrupted steps per reset) without
/// any reverse bounce-back, and restore the user's original iPhone volume on `.inactive`.
@MainActor
final class HardwareVolumeController: NSObject {
    enum Direction {
        case up
        case down
    }

    var onVolumeStep: ((Direction) -> Void)?

    private let safeMinVolume: Float = 0.07
    private let safeMaxVolume: Float = 0.93
    private let idleAnchorVolume: Float = 0.50
    private let topBoundaryResetVolume: Float = 0.25
    private let bottomBoundaryResetVolume: Float = 0.75
    private let idleResetDelay: TimeInterval = 0.45
    private let boundaryResetDelay: TimeInterval = 0.015
    private let resetSuppressWindow: TimeInterval = 0.40
    private let volumeEpsilon: Float = 0.001

    private var isActive = false
    private var observation: NSKeyValueObservation?
    private weak var volumeSlider: UISlider?

    private var savedUserVolume: Float?
    private var didMutateSystemVolume = false
    private var needsInitialSafeNudge = false

    private var filter = HardwareVolumeStepFilter(initialVolume: 0.5)
    private var resetWorkItem: DispatchWorkItem?
    private var audioSessionTask: Task<Void, Never>?
    private nonisolated static let audioSessionConfigured = OSAllocatedUnfairLock(initialState: false)

    func attach(volumeView: MPVolumeView) {
        if volumeSlider == nil {
            volumeSlider = volumeView.subviews.compactMap { $0 as? UISlider }.first
        }
        if isActive && needsInitialSafeNudge && volumeSlider != nil {
            needsInitialSafeNudge = false
            didMutateSystemVolume = true
            scheduleSilentReset(to: idleAnchorVolume, delay: boundaryResetDelay)
        }
    }

    func start() {
        guard !isActive else { return }
        isActive = true

        let session = AVAudioSession.sharedInstance()
        let current = session.outputVolume
        let now = Date().timeIntervalSinceReferenceDate
        if let trailing = filter.pendingReset, now <= trailing.expiresAt {
            // Returning to active immediately after an `.inactive` restore (e.g. cancelled swipe-up):
            // keep the true user volume and continue absorbing the trailing KVO echo.
            savedUserVolume = trailing.target
            filter.resetTracking(to: trailing.target, clearPendingReset: false)
        } else {
            savedUserVolume = current
            filter.resetTracking(to: current, clearPendingReset: true)
        }
        didMutateSystemVolume = false
        needsInitialSafeNudge = false

        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let newVal = change.newValue else { return }
            Task { @MainActor [weak self] in
                self?.handleOutputVolumeChange(newVal)
            }
        }

        // Activate AVAudioSession off the main thread so mediaserverd XPC never stalls foreground resume.
        audioSessionTask?.cancel()
        audioSessionTask = Task.detached(priority: .userInitiated) {
            let bgSession = AVAudioSession.sharedInstance()
            let needsCategory = Self.audioSessionConfigured.withLock { configured -> Bool in
                if configured { return false }
                configured = true
                return true
            }
            if needsCategory {
                try? bgSession.setCategory(.ambient, options: [.mixWithOthers])
            }
            try? bgSession.setActive(true)
        }

        // Only nudge into the safe window on foreground entry if the iPhone is pinned near 0% or 100%.
        let effectiveInitial = savedUserVolume ?? current
        if effectiveInitial < safeMinVolume || effectiveInitial > safeMaxVolume {
            if volumeSlider != nil {
                didMutateSystemVolume = true
                scheduleSilentReset(to: idleAnchorVolume, delay: boundaryResetDelay)
            } else {
                needsInitialSafeNudge = true
            }
        }
    }

    func stop() {
        guard isActive else { return }
        isActive = false

        audioSessionTask?.cancel()
        audioSessionTask = nil
        resetWorkItem?.cancel()
        resetWorkItem = nil
        observation?.invalidate()
        observation = nil
        needsInitialSafeNudge = false

        // Restore the user's pre-session iPhone volume while iOS still permits MPVolumeSlider writes
        // (called immediately on ScenePhase.inactive such as locking the screen or swiping home).
        if didMutateSystemVolume,
           let original = savedUserVolume,
           let slider = volumeSlider {
            let current = AVAudioSession.sharedInstance().outputVolume
            if abs(current - original) > volumeEpsilon {
                let now = Date().timeIntervalSinceReferenceDate
                filter.beginProgrammaticReset(
                    from: current,
                    to: original,
                    now: now,
                    suppressDuration: resetSuppressWindow
                )
                applySliderValue(slider, value: original)
            }
        }

        savedUserVolume = nil
        didMutateSystemVolume = false
    }

    private func handleOutputVolumeChange(_ newValue: Float) {
        guard isActive else { return }

        let now = Date().timeIntervalSinceReferenceDate
        guard let stepDir = filter.processOutputVolume(newValue, now: now) else { return }

        didMutateSystemVolume = true
        onVolumeStep?(stepDir == .up ? .up : .down)

        resetWorkItem?.cancel()
        resetWorkItem = nil

        if newValue > safeMaxVolume {
            // Reached upper edge while raising volume: jump down to 0.25 for 11+ more uninterrupted UP steps.
            scheduleSilentReset(to: topBoundaryResetVolume, delay: boundaryResetDelay)
        } else if newValue < safeMinVolume {
            // Reached lower edge while lowering volume: jump up to 0.75 for 11+ more uninterrupted DOWN steps.
            scheduleSilentReset(to: bottomBoundaryResetVolume, delay: boundaryResetDelay)
        } else if abs(newValue - idleAnchorVolume) > 0.04 {
            // Stay completely write-free while actively adjusting; recenter once after user stops.
            scheduleSilentReset(to: idleAnchorVolume, delay: idleResetDelay)
        }
    }

    private func scheduleSilentReset(to target: Float, delay: TimeInterval) {
        guard volumeSlider != nil else { return }
        resetWorkItem?.cancel()

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, let slider = self.volumeSlider else { return }
            self.resetWorkItem = nil
            let current = AVAudioSession.sharedInstance().outputVolume
            guard abs(current - target) > 0.015 else {
                self.filter.resetTracking(to: current, clearPendingReset: true)
                return
            }
            let now = Date().timeIntervalSinceReferenceDate
            self.filter.beginProgrammaticReset(
                from: current,
                to: target,
                now: now,
                suppressDuration: self.resetSuppressWindow
            )
            self.applySliderValue(slider, value: target)
        }
        resetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func applySliderValue(_ slider: UISlider, value: Float) {
        let clamped = min(1.0, max(0.0, value))
        // If UIKit's cached slider value lags behind AVAudioSession and already equals `clamped`,
        // nudge slightly so MPVolumeSlider does not treat the setter as a no-op.
        if abs(slider.value - clamped) < volumeEpsilon {
            let nudge: Float = clamped >= 0.5 ? max(0.0, clamped - 0.002) : min(1.0, clamped + 0.002)
            slider.setValue(nudge, animated: false)
        }
        slider.setValue(clamped, animated: false)
    }
}

/// Zero-size hidden host view that suppresses the iOS system volume HUD when mounted in the window hierarchy.
struct HiddenSystemVolumeHost: UIViewRepresentable {
    let controller: HardwareVolumeController

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
        view.alpha = 0.0001
        view.isUserInteractionEnabled = false
        controller.attach(volumeView: view)
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        controller.attach(volumeView: uiView)
    }
}
