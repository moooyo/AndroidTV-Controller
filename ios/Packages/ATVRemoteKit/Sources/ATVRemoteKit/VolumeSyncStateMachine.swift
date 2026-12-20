import Foundation

public enum VolumeStepDirection: Sendable, Equatable {
    case up
    case down

    public var keyCode: RemoteKeyCode {
        switch self {
        case .up: return .volumeUp
        case .down: return .volumeDown
        }
    }
}

/// Pure ACK-driven single-flight target-volume synchronizer for Android TV Remote v2.
/// Decouples 120Hz UI / hardware button input from network transmission so at most one
/// volume command is in flight at any instant, newer inputs overwrite the target, and
/// direction reversals immediately discard unexecuted overshoot.
public struct VolumeSyncStateMachine: Sendable {
    public private(set) var confirmedLevel: Int = 0
    public private(set) var maxLevel: Int = 0
    public private(set) var isMuted: Bool = false
    public private(set) var targetLevel: Int?
    public private(set) var isCommandInFlight: Bool = false
    public private(set) var inFlightDirection: VolumeStepDirection?
    public var isDragging: Bool = false

    private var lastStepDirection: VolumeStepDirection?
    private var preDispatchLevel: Int = 0
    private var preDispatchMuted: Bool = false
    private var consecutiveStalls: Int = 0
    private var pendingUnconfirmedKey: VolumeStepDirection?

    /// Caps how far hardware key repeats may race ahead of TV confirmations so releasing
    /// a held button during a brief network hiccup never coasts for many extra steps.
    public let maxHardwareLead: Int
    public let maxConsecutiveStalls: Int

    public init(maxHardwareLead: Int = 3, maxConsecutiveStalls: Int = 2) {
        self.maxHardwareLead = max(1, maxHardwareLead)
        self.maxConsecutiveStalls = max(1, maxConsecutiveStalls)
    }

    public var displayedLevel: Int {
        targetLevel ?? confirmedLevel
    }

    public var displayedMuted: Bool {
        if let targetLevel, targetLevel > 0, isMuted {
            return false
        }
        return isMuted
    }

    public mutating func syncBaseline(level: Int, max: Int, muted: Bool) {
        confirmedLevel = level
        maxLevel = max
        isMuted = muted
        if !isCommandInFlight && !isDragging {
            targetLevel = nil
        }
    }

    /// Records a single hardware volume step and returns the key to dispatch immediately
    /// if the single-flight channel is idle.
    public mutating func applyHardwareStep(_ direction: VolumeStepDirection) -> RemoteKeyCode? {
        if maxLevel <= 0 {
            lastStepDirection = direction
            if !isCommandInFlight {
                isCommandInFlight = true
                inFlightDirection = direction
                preDispatchLevel = confirmedLevel
                preDispatchMuted = isMuted
                pendingUnconfirmedKey = nil
                return direction.keyCode
            } else {
                pendingUnconfirmedKey = direction
                return nil
            }
        }

        let base: Int
        if let existingTarget = targetLevel,
           let prevDir = lastStepDirection,
           prevDir != direction {
            // Reversing direction immediately discards any unexecuted overshoot ahead of TV confirmation.
            if (direction == .down && existingTarget > confirmedLevel) ||
                (direction == .up && existingTarget < confirmedLevel) {
                base = confirmedLevel
            } else {
                base = existingTarget
            }
        } else {
            base = targetLevel ?? confirmedLevel
        }

        lastStepDirection = direction
        let rawNext = base + (direction == .up ? 1 : -1)
        var nextTarget: Int
        if direction == .up {
            let upperBound = min(maxLevel, confirmedLevel + maxHardwareLead)
            nextTarget = min(upperBound, max(0, rawNext))
            if isMuted && confirmedLevel == 0 {
                nextTarget = min(maxLevel, max(1, nextTarget))
            }
        } else {
            let lowerBound = max(0, confirmedLevel - maxHardwareLead)
            nextTarget = max(lowerBound, min(maxLevel, rawNext))
        }

        targetLevel = nextTarget
        consecutiveStalls = 0
        return nextDispatchIfIdle()
    }

    /// Sets an exact target volume (e.g. from dragging the side volume slider) and returns
    /// the next step to send immediately if idle.
    public mutating func applyAbsoluteTarget(_ level: Int, isDragging: Bool) -> RemoteKeyCode? {
        self.isDragging = isDragging
        guard maxLevel > 0 else { return nil }
        let clamped = min(maxLevel, max(0, level))
        targetLevel = clamped
        lastStepDirection = nil
        consecutiveStalls = 0
        return nextDispatchIfIdle()
    }

    public mutating func endDragging() -> RemoteKeyCode? {
        isDragging = false
        if let target = targetLevel, target == confirmedLevel, !isCommandInFlight {
            targetLevel = nil
            return nil
        }
        return nextDispatchIfIdle()
    }

    /// Handles a `RemoteSetVolumeLevel` confirmation from the TV and returns the next key
    /// to send if the latest target still differs from the confirmed TV volume.
    public mutating func receiveConfirmation(level: Int, max: Int, muted: Bool) -> RemoteKeyCode? {
        confirmedLevel = level
        maxLevel = max
        isMuted = muted

        guard isCommandInFlight else {
            if !isDragging {
                targetLevel = nil
            }
            return nil
        }

        let sentDir = inFlightDirection
        isCommandInFlight = false
        inFlightDirection = nil

        if maxLevel <= 0 {
            if let pending = pendingUnconfirmedKey {
                pendingUnconfirmedKey = nil
                isCommandInFlight = true
                inFlightDirection = pending
                preDispatchLevel = confirmedLevel
                preDispatchMuted = isMuted
                return pending.keyCode
            }
            return nil
        }

        let madeProgress: Bool
        switch sentDir {
        case .up:
            madeProgress = (level > preDispatchLevel) || (preDispatchMuted && !muted)
        case .down:
            madeProgress = (level < preDispatchLevel) || (preDispatchMuted && !muted)
        case nil:
            madeProgress = false
        }

        if madeProgress {
            consecutiveStalls = 0
        } else {
            consecutiveStalls += 1
            if consecutiveStalls >= maxConsecutiveStalls {
                if !isDragging {
                    targetLevel = nil
                }
                consecutiveStalls = 0
                return nil
            }
        }

        return nextDispatchIfIdle()
    }

    /// Fallback when the TV does not echo a confirmation within the expected timeout window.
    public mutating func handleInFlightTimeout() -> RemoteKeyCode? {
        guard isCommandInFlight else { return nil }
        isCommandInFlight = false
        inFlightDirection = nil

        if maxLevel <= 0 {
            pendingUnconfirmedKey = nil
            consecutiveStalls = 0
            return nil
        }

        consecutiveStalls += 1
        if consecutiveStalls >= maxConsecutiveStalls {
            if !isDragging {
                targetLevel = nil
            }
            consecutiveStalls = 0
            return nil
        }

        return nextDispatchIfIdle()
    }

    public mutating func reset() {
        targetLevel = nil
        isCommandInFlight = false
        inFlightDirection = nil
        isDragging = false
        lastStepDirection = nil
        consecutiveStalls = 0
        pendingUnconfirmedKey = nil
    }

    private mutating func nextDispatchIfIdle() -> RemoteKeyCode? {
        guard !isCommandInFlight else { return nil }
        guard let target = targetLevel else { return nil }

        if target > confirmedLevel {
            isCommandInFlight = true
            inFlightDirection = .up
            preDispatchLevel = confirmedLevel
            preDispatchMuted = isMuted
            return .volumeUp
        }

        if target < confirmedLevel {
            isCommandInFlight = true
            inFlightDirection = .down
            preDispatchLevel = confirmedLevel
            preDispatchMuted = isMuted
            return .volumeDown
        }

        // Handle unmute when already pinned at maxLevel and user presses Volume Up.
        if isMuted && target > 0 && lastStepDirection == .up {
            isCommandInFlight = true
            inFlightDirection = .up
            preDispatchLevel = confirmedLevel
            preDispatchMuted = isMuted
            return .volumeUp
        }

        if !isDragging {
            targetLevel = nil
        }
        return nil
    }
}
