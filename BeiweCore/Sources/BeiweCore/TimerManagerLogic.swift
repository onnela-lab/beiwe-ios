import Foundation

public enum ServiceToggleAction {
    case none
    case pause
    case start
}

public struct ServiceToggleState {
    public var currentlyOn: Bool
    /// nil = never toggles again (a service with no off time runs forever)
    public var nextToggleTime: TimeInterval?
    public let onDurationSeconds: Double
    public let offDurationSeconds: Double

    public init(currentlyOn: Bool, nextToggleTime: TimeInterval?, onDurationSeconds: Double, offDurationSeconds: Double) {
        self.currentlyOn = currentlyOn
        self.nextToggleTime = nextToggleTime
        self.onDurationSeconds = onDurationSeconds
        self.offDurationSeconds = offDurationSeconds
    }
}

public struct ServiceToggleStep {
    public let state: ServiceToggleState
    public let action: ServiceToggleAction
    /// When this service wants the next check; nil when it was never scheduled. A service that now runs forever
    /// reports greatestFiniteMagnitude so it never becomes the soonest.
    public let wantedCheckTime: TimeInterval?
}

public enum TimerManagerLogic {
    /// When the data files rotate. Returns the next rotation time if one is due now, nil if not.
    /// Due is strictly after the scheduled time, so a tick exactly on it waits one more tick.
    /// The next time counts from `now`, not from the old schedule, so late ticks shift the schedule (same drift as the service toggle, BD12).
    public static func nextNewFilesTimeIfDue(now: Date, scheduledAt: Date, intervalSeconds: Int) -> Date? {
        guard now > scheduledAt else {
            return nil
        }
        return Date(timeIntervalSince1970: now.timeIntervalSince1970 + Double(intervalSeconds))
    }

    /// Next on/off step of one data service. The new toggle time counts from `now`, not from the old toggle time, so the
    /// schedule drifts by up to one timer tick per toggle (BD12).
    public static func toggleServiceIfDue(_ state: ServiceToggleState, now: TimeInterval) -> ServiceToggleStep {
        guard let toggleTime = state.nextToggleTime else {
            return ServiceToggleStep(state: state, action: .none, wantedCheckTime: nil)
        }
        guard toggleTime <= now else {
            return ServiceToggleStep(state: state, action: .none, wantedCheckTime: toggleTime)
        }

        var newState = state
        let action: ServiceToggleAction
        if state.currentlyOn {
            action = .pause
            newState.currentlyOn = false
            newState.nextToggleTime = now + state.offDurationSeconds
        } else {
            action = .start
            newState.currentlyOn = true
            newState.nextToggleTime = state.offDurationSeconds == 0 ? nil : now + state.onDurationSeconds
        }
        return ServiceToggleStep(state: newState, action: action,
                                 wantedCheckTime: newState.nextToggleTime ?? Double.greatestFiniteMagnitude)
    }
}
