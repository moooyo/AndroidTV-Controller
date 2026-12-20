import Foundation

/// Pure directional echo filter for `AVAudioSession.outputVolume` KVO events.
/// Prevents programmatic `MPVolumeSlider` anchor resets (which may emit multiple animated
/// KVO frames over 50–250ms) from leaking as reverse volume steps even when the user
/// keeps holding a hardware volume button during the reset.
public struct HardwareVolumeStepFilter: Sendable {
    public struct PendingReset: Sendable, Equatable {
        public let target: Float
        public let direction: VolumeStepDirection
        public let expiresAt: TimeInterval

        public init(target: Float, direction: VolumeStepDirection, expiresAt: TimeInterval) {
            self.target = target
            self.direction = direction
            self.expiresAt = expiresAt
        }
    }

    public private(set) var lastKnownVolume: Float
    public private(set) var pendingReset: PendingReset?

    public let volumeEpsilon: Float
    public let targetTolerance: Float

    public init(
        initialVolume: Float = 0.5,
        volumeEpsilon: Float = 0.001,
        targetTolerance: Float = 0.025
    ) {
        self.lastKnownVolume = initialVolume
        self.volumeEpsilon = volumeEpsilon
        self.targetTolerance = targetTolerance
    }

    public mutating func resetTracking(to volume: Float, clearPendingReset: Bool = true) {
        lastKnownVolume = volume
        if clearPendingReset {
            pendingReset = nil
        }
    }

    public mutating func beginProgrammaticReset(
        from currentVolume: Float,
        to target: Float,
        now: TimeInterval,
        suppressDuration: TimeInterval = 0.40
    ) {
        let delta = target - currentVolume
        guard abs(delta) > volumeEpsilon else { return }
        pendingReset = PendingReset(
            target: target,
            direction: delta > 0 ? .up : .down,
            expiresAt: now + suppressDuration
        )
    }

    public mutating func processOutputVolume(_ newValue: Float, now: TimeInterval) -> VolumeStepDirection? {
        if let reset = pendingReset {
            if now > reset.expiresAt {
                pendingReset = nil
            } else {
                if abs(newValue - reset.target) <= targetTolerance {
                    pendingReset = nil
                    lastKnownVolume = newValue
                    return nil
                }

                let delta = newValue - lastKnownVolume
                if abs(delta) >= volumeEpsilon {
                    let stepDir: VolumeStepDirection = delta > 0 ? .up : .down
                    if stepDir == reset.direction {
                        let withinResetRange: Bool = switch reset.direction {
                        case .up: newValue <= reset.target + targetTolerance
                        case .down: newValue >= reset.target - targetTolerance
                        }
                        if withinResetRange {
                            lastKnownVolume = newValue
                            return nil
                        }
                    }
                    // Real user press moving opposite to the in-flight reset: emit it immediately
                    // while keeping `pendingReset` active so delayed reset echoes are still absorbed.
                    lastKnownVolume = newValue
                    return stepDir
                } else {
                    let edgeDir: VolumeStepDirection?
                    if newValue >= 0.99 {
                        edgeDir = .up
                    } else if newValue <= 0.01 {
                        edgeDir = .down
                    } else {
                        edgeDir = nil
                    }
                    lastKnownVolume = newValue
                    if let edgeDir, edgeDir != reset.direction {
                        return edgeDir
                    }
                    return nil
                }
            }
        }

        let delta = newValue - lastKnownVolume
        let direction: VolumeStepDirection?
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
        return direction
    }
}
