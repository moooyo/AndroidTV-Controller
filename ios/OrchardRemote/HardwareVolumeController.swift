import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// Intercepts iPhone hardware side volume buttons while the app is active in the foreground
/// and suppresses the iOS system volume HUD by embedding a hidden MPVolumeView.
@MainActor
final class HardwareVolumeController: NSObject {
    enum Direction {
        case up
        case down
    }

    var onVolumeStep: ((Direction) -> Void)?

    private var isActive = false
    private var observation: NSKeyValueObservation?
    private weak var volumeSlider: UISlider?
    private var suppressNextEvent = false
    private let anchorVolume: Float = 0.5
    private var lastKnownVolume: Float = 0.5
    private var resetWorkItem: DispatchWorkItem?
    private var clearSuppressWorkItem: DispatchWorkItem?

    func attach(volumeView: MPVolumeView) {
        guard volumeSlider == nil else { return }
        volumeSlider = volumeView.subviews.compactMap { $0 as? UISlider }.first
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

        lastKnownVolume = session.outputVolume
        resetSliderToAnchorIfNeeded(current: lastKnownVolume)

        observation = session.observe(\.outputVolume, options: [.new, .old]) { [weak self] _, change in
            guard let newVal = change.newValue else { return }
            Task { @MainActor [weak self] in
                self?.handleOutputVolumeChange(newVal)
            }
        }
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        resetWorkItem?.cancel()
        resetWorkItem = nil
        clearSuppressWorkItem?.cancel()
        clearSuppressWorkItem = nil
        suppressNextEvent = false
        observation?.invalidate()
        observation = nil
    }

    private func handleOutputVolumeChange(_ newValue: Float) {
        if suppressNextEvent {
            suppressNextEvent = false
            lastKnownVolume = newValue
            return
        }

        let delta = newValue - lastKnownVolume
        if abs(delta) < 0.001 {
            // Handle edge presses when already pinned near 0.0 or 1.0.
            if newValue >= 0.99 {
                onVolumeStep?(.up)
            } else if newValue <= 0.01 {
                onVolumeStep?(.down)
            }
        } else if delta > 0 {
            onVolumeStep?(.up)
        } else {
            onVolumeStep?(.down)
        }

        lastKnownVolume = newValue
        resetSliderToAnchorIfNeeded(current: newValue)
    }

    private func resetSliderToAnchorIfNeeded(current: Float) {
        guard let slider = volumeSlider else { return }
        guard abs(current - anchorVolume) > 0.04 else { return }
        resetWorkItem?.cancel()
        clearSuppressWorkItem?.cancel()
        suppressNextEvent = true

        let resetWork = DispatchWorkItem { [weak self, weak slider] in
            guard let self, let slider, self.isActive else { return }
            slider.value = self.anchorVolume
            self.lastKnownVolume = self.anchorVolume
            let clearWork = DispatchWorkItem { [weak self] in
                self?.suppressNextEvent = false
            }
            self.clearSuppressWorkItem = clearWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: clearWork)
        }
        resetWorkItem = resetWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: resetWork)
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
