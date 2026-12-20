import CoreHaptics
import UIKit

@MainActor
final class HapticsEngine {
    static let shared = HapticsEngine()

    var isEnabled: Bool = true

    private var engine: CHHapticEngine?
    private var isEngineRunning: Bool = false
    private var cachedPlayers: [PlayerPreset: CHHapticPatternPlayer] = [:]

    private let selectionGenerator = UISelectionFeedbackGenerator()
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let notificationGenerator = UINotificationFeedbackGenerator()

    private enum PlayerPreset: Hashable {
        case fastTick
        case navTick
        case buttonClick
        case heavyPulse

        var intensity: Float {
            switch self {
            case .fastTick: return 0.38
            case .navTick: return 0.55
            case .buttonClick: return 0.85
            case .heavyPulse: return 1.0
            }
        }

        var sharpness: Float {
            switch self {
            case .fastTick: return 0.72
            case .navTick: return 0.72
            case .buttonClick: return 0.60
            case .heavyPulse: return 0.35
            }
        }
    }

    private init() {
        prepareEngine()
    }

    func prepare() {
        guard isEnabled else { return }
        if engine == nil {
            prepareEngine()
        } else if !isEngineRunning {
            startEngineIfNeeded()
        }
        if engine == nil {
            selectionGenerator.prepare()
            lightImpact.prepare()
        }
    }

    private func prepareEngine() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let newEngine = try CHHapticEngine()
            newEngine.isAutoShutdownEnabled = true
            newEngine.stoppedHandler = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isEngineRunning = false
                }
            }
            newEngine.resetHandler = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isEngineRunning = false
                    self.cachedPlayers.removeAll()
                    self.startEngineIfNeeded()
                }
            }
            engine = newEngine
            cachedPlayers.removeAll()
            startEngineIfNeeded()
        } catch {
            engine = nil
            isEngineRunning = false
            cachedPlayers.removeAll()
        }
    }

    @discardableResult
    private func startEngineIfNeeded() -> Bool {
        guard let engine else { return false }
        if isEngineRunning { return true }
        do {
            try engine.start()
            isEngineRunning = true
            return true
        } catch {
            isEngineRunning = false
            return false
        }
    }

    /// Subtle mechanical notch for touchpad navigation and blind-scrub ticks.
    func navigationTick(intensity: Float = 0.55) {
        guard isEnabled else { return }
        let preset: PlayerPreset = intensity <= 0.45 ? .fastTick : .navTick
        if playPreset(preset) { return }
        selectionGenerator.selectionChanged()
    }

    /// Crisp tactile confirmation for Select / Play-Pause / action buttons.
    func buttonClick() {
        guard isEnabled else { return }
        if playPreset(.buttonClick) { return }
        lightImpact.impactOccurred()
    }

    /// Deeper pulse for long-press / power / mute.
    func heavyPulse() {
        guard isEnabled else { return }
        if playPreset(.heavyPulse) { return }
        mediumImpact.impactOccurred()
    }

    func success() {
        guard isEnabled else { return }
        notificationGenerator.notificationOccurred(.success)
    }

    func error() {
        guard isEnabled else { return }
        notificationGenerator.notificationOccurred(.error)
    }

    private func playPreset(_ preset: PlayerPreset) -> Bool {
        guard let engine else { return false }
        guard startEngineIfNeeded() else { return false }

        do {
            let player: CHHapticPatternPlayer
            if let existing = cachedPlayers[preset] {
                player = existing
            } else {
                let event = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: preset.intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: preset.sharpness)
                    ],
                    relativeTime: 0
                )
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                let created = try engine.makePlayer(with: pattern)
                cachedPlayers[preset] = created
                player = created
            }
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            // Engine may have auto-shutdown before stoppedHandler fired; retry once after restart.
            isEngineRunning = false
            cachedPlayers.removeValue(forKey: preset)
            guard startEngineIfNeeded() else { return false }
            do {
                let event = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: preset.intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: preset.sharpness)
                    ],
                    relativeTime: 0
                )
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                let created = try engine.makePlayer(with: pattern)
                cachedPlayers[preset] = created
                try created.start(atTime: CHHapticTimeImmediate)
                return true
            } catch {
                return false
            }
        }
    }
}
