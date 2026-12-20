import CoreHaptics
import UIKit

@MainActor
final class HapticsEngine {
    static let shared = HapticsEngine()

    var isEnabled: Bool = true

    private var engine: CHHapticEngine?
    private var isEngineRunning: Bool = false
    private var isEngineStarting: Bool = false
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
            startEngineAsync()
        }
        selectionGenerator.prepare()
        lightImpact.prepare()
    }

    private func prepareEngine() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let newEngine = try CHHapticEngine()
            newEngine.isAutoShutdownEnabled = true
            newEngine.stoppedHandler = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isEngineRunning = false
                    self?.isEngineStarting = false
                }
            }
            newEngine.resetHandler = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isEngineRunning = false
                    self.isEngineStarting = false
                    self.cachedPlayers.removeAll()
                    self.startEngineAsync()
                }
            }
            engine = newEngine
            cachedPlayers.removeAll()
            startEngineAsync()
        } catch {
            engine = nil
            isEngineRunning = false
            isEngineStarting = false
            cachedPlayers.removeAll()
        }
    }

    /// Starts CoreHaptics asynchronously so the main thread is never blocked by synchronous
    /// `CHHapticEngine.start()` IPC after auto-shutdown.
    private func startEngineAsync() {
        guard let engine, !isEngineRunning, !isEngineStarting else { return }
        isEngineStarting = true
        engine.start { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isEngineStarting = false
                self.isEngineRunning = (error == nil)
            }
        }
    }

    /// Subtle mechanical notch for touchpad navigation, volume steps, and blind-scrub ticks.
    func navigationTick(intensity: Float = 0.55) {
        guard isEnabled else { return }
        let preset: PlayerPreset = intensity <= 0.45 ? .fastTick : .navTick
        if playPresetIfReady(preset) { return }
        selectionGenerator.selectionChanged()
    }

    /// Crisp tactile confirmation for Select / Play-Pause / action buttons.
    func buttonClick() {
        guard isEnabled else { return }
        if playPresetIfReady(.buttonClick) { return }
        lightImpact.impactOccurred()
    }

    /// Deeper pulse for long-press / power / mute.
    func heavyPulse() {
        guard isEnabled else { return }
        if playPresetIfReady(.heavyPulse) { return }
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

    private func playPresetIfReady(_ preset: PlayerPreset) -> Bool {
        guard let engine else { return false }
        guard isEngineRunning else {
            // Warm CoreHaptics asynchronously while falling back immediately to UIKit haptics
            // so the first tap after idle never hitches the main thread.
            startEngineAsync()
            return false
        }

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
            // Engine auto-shut down before stoppedHandler fired; restart asynchronously and
            // let the caller fall back to UIKit haptics with zero main-thread block.
            isEngineRunning = false
            cachedPlayers.removeValue(forKey: preset)
            startEngineAsync()
            return false
        }
    }
}
