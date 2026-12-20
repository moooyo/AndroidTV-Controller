import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// Intercepts iPhone hardware side volume buttons while the app is active in the foreground
/// and suppresses the iOS system volume HUD by embedding a hidden MPVolumeView.
///
/// Uses a wide `[0.15, 0.85]` safe window so normal taps and holds perform zero programmatic
/// `MPVolumeSlider` XPC writes during active adjustment, recentering silently only after
/// 350ms of idleness or when approaching a boundary, and restoring the user's original
/// iPhone volume whenever the app leaves the active foreground (lock screen, app switch,
/// Control Center, or feature toggle).
@MainActor
final class HardwareVolumeController: NSObject {
    enum Direction {
        case up
        case down
    }

    var onVolumeStep: ((Direction) -> Void)?

    private let safeMinVolume: Float = 0.15
    private let safeMaxVolume: Float = 0.85
    private let anchorVolume: Float = 0.50
    private let idleResetDelay: TimeInterval = 0.35
    private let boundaryResetDelay: TimeInterval = 0.015
    private let resetSuppressWindow: TimeInterval = 0.25
    private let volumeEpsilon: Float = 0.001

    private var isActive = false
    private var observation: NSKeyValueObservation?
    private weak var volumeSlider: UISlider?

    private var savedUserVolume: Float?
    private var didMutateSystemVolume = false
    private var needsInitialSafeNudge = false

    private var lastKnownVolume: Float = 0.5
    private var pendingResetTarget: Float?
    private var suppressResetUntil: Date = .distantPast
    private var resetWorkItem: DispatchWorkItem?

    func attach(volumeView: MPVolumeView) {
        if volumeSlider == nil {
            volumeSlider = volumeView.subviews.compactMap { $0 as? UISlider }.first
        }
        if isActive && needsInitialSafeNudge && volumeSlider != nil {
            needsInitialSafeNudge = false
            didMutateSystemVolume = true
            scheduleSilentReset(to: anchorVolume, delay: boundaryResetDelay)
        }
    }

    func start() {
        guard !isActive else { return }
        isActive = true

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            // Audio session activation may fail on Simulator; degrade gracefully.
        }

        let current = session.outputVolume
        let now = Date()
        if let trailingRestore = pendingResetTarget, now <= suppressResetUntil {
            // Returning to active right after an `.inactive` restore (e.g. cancelled swipe-up):
            // preserve the true user volume and keep absorbing the trailing KVO echo.
            savedUserVolume = trailingRestore
            lastKnownVolume = trailingRestore
        } else {
            savedUserVolume = current
            lastKnownVolume = current
            pendingResetTarget = nil
            suppressResetUntil = .distantPast
        }
        didMutateSystemVolume = false
        needsInitialSafeNudge = false

        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let newVal = change.newValue else { return }
            Task { @MainActor [weak self] in
                self?.handleOutputVolumeChange(newVal)
            }
        }

        // Only nudge into the safe window on foreground entry if the iPhone is pinned near 0% or 100%.
        let effectiveInitial = savedUserVolume ?? current
        if effectiveInitial < safeMinVolume || effectiveInitial > safeMaxVolume {
            if volumeSlider != nil {
                didMutateSystemVolume = true
                scheduleSilentReset(to: anchorVolume, delay: boundaryResetDelay)
            } else {
                needsInitialSafeNudge = true
            }
        }
    }

    func stop() {
        guard isActive else { return }
        isActive = false

        resetWorkItem?.cancel()
        resetWorkItem = nil
        observation?.invalidate()
        observation = nil
        pendingResetTarget = nil
        suppressResetUntil = .distantPast
        needsInitialSafeNudge = false

        // Restore the user's pre-session iPhone volume while iOS still permits MPVolumeSlider writes
        // (called immediately on ScenePhase.inactive such as locking the screen or swiping home).
        if didMutateSystemVolume,
           let original = savedUserVolume,
           let slider = volumeSlider {
            let current = AVAudioSession.sharedInstance().outputVolume
            if abs(current - original) > volumeEpsilon {
                pendingResetTarget = original
                suppressResetUntil = Date().addingTimeInterval(resetSuppressWindow)
                applySliderValue(slider, value: original)
            }
        }

        savedUserVolume = nil
        didMutateSystemVolume = false
    }

    private func handleOutputVolumeChange(_ newValue: Float) {
        guard isActive else { return }

        if let target = pendingResetTarget {
            let now = Date()
            if now <= suppressResetUntil {
                if abs(newValue - target) <= 0.025 {
                    pendingResetTarget = nil
                    suppressResetUntil = .distantPast
                    lastKnownVolume = newValue
                    return
                }
                let movingTowardTarget =
                    (target > lastKnownVolume && newValue > lastKnownVolume && newValue < target) ||
                    (target < lastKnownVolume && newValue < lastKnownVolume && newValue > target)
                if movingTowardTarget {
                    lastKnownVolume = newValue
                    return
                }
            }
            pendingResetTarget = nil
            suppressResetUntil = .distantPast
        }

        let delta = newValue - lastKnownVolume
        let direction: Direction?
        if abs(delta) < volumeEpsilon {
            if newValue >= 0.99 {
                direction = .up
            } else if newValue <= 0.01 {
                direction = .down
            } else {
                direction = nil
            }
        } else {
            direction = delta > 0 ? .up : .down
        }

        lastKnownVolume = newValue
        guard let direction else { return }

        didMutateSystemVolume = true
        onVolumeStep?(direction)

        resetWorkItem?.cancel()
        resetWorkItem = nil

        if newValue < safeMinVolume || newValue > safeMaxVolume {
            // Reached the edge of the safe window (~6–11 consecutive steps); recenter once so
            // continuous holding never pins against 0.0 or 1.0.
            scheduleSilentReset(to: anchorVolume, delay: boundaryResetDelay)
        } else if abs(newValue - anchorVolume) > 0.04 {
            // Stay completely write-free while actively adjusting; recenter once after user stops.
            scheduleSilentReset(to: anchorVolume, delay: idleResetDelay)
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
                self.lastKnownVolume = current
                return
            }
            self.pendingResetTarget = target
            self.suppressResetUntil = Date().addingTimeInterval(self.resetSuppressWindow)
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
