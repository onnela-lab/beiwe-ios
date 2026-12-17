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

// Short name used at call sites.
public typealias TManager = TimerManagerLogic

public enum TimerManagerLogic {
    /// Whole seconds for TimeGuardLogic, rounded down. A normal run stores now + a whole number of seconds, so
    /// rounding both sides down never makes a sane schedule look far ahead.
    private static func wholeSeconds(_ seconds: Double) -> Int64 {
        guard !seconds.isNaN else {
            return 0
        }
        return Int64(max(min(seconds.rounded(.down), 9e18), -9e18))
    }

    /// Stored time further than one interval ahead can only come from a clock that moved back (CR8, BD27, BD28).
    private static func isFarFuture(now: Double, next: Double, intervalSeconds: Double) -> Bool {
        return TGuard.nextTimeIsFarFuture(
            now: wholeSeconds(now), next: wholeSeconds(next), interval: wholeSeconds(intervalSeconds)
        )
    }

    /// Whether the loop that toggles the data services runs this tick (BD27). The stored check is never more than
    /// one tick (10 s) ahead on a sane clock, so a further one means the clock moved back: run now.
    public static func dataServicesCheckDue(now: Date, nextCheck: Date, tickSeconds: Double) -> Bool {
        return now > nextCheck || isFarFuture(
            now: now.timeIntervalSince1970, next: nextCheck.timeIntervalSince1970, intervalSeconds: tickSeconds
        )
    }

    /// When the data files rotate. Returns the next rotation time if one is due now, nil if not.
    /// Due is strictly after the scheduled time, so a tick exactly on it waits one more tick.
    /// The next time counts from `now`, not from the old schedule, so late ticks shift the schedule (same drift as the service toggle, BD12).
    public static func nextNewFilesTimeIfDue(now: Date, scheduledAt: Date, intervalSeconds: Int) -> Date? {
        return nextPeriodicTimeIfDue(now: now, scheduledAt: scheduledAt, intervalSeconds: Double(intervalSeconds))
    }

    /// When the survey availability refresh (updateActiveSurveys) runs again. Returns the next refresh time if one is due now, nil if not.
    /// Same rule as the file rotation (BD29): due strictly after the scheduled time, or when the schedule is further than one interval ahead.
    public static func nextSurveyAvailabilityTimeIfDue(now: Date, scheduledAt: Date, intervalSeconds: Double) -> Date? {
        return nextPeriodicTimeIfDue(now: now, scheduledAt: scheduledAt, intervalSeconds: intervalSeconds)
    }

    /// Shared by BD28 and BD29: a schedule further than one interval ahead means the clock moved back, run now.
    private static func nextPeriodicTimeIfDue(now: Date, scheduledAt: Date, intervalSeconds: Double) -> Date? {
        let farFuture = isFarFuture(
            now: now.timeIntervalSince1970, next: scheduledAt.timeIntervalSince1970, intervalSeconds: intervalSeconds
        )
        guard now > scheduledAt || farFuture else {
            return nil
        }
        return Date(timeIntervalSince1970: now.timeIntervalSince1970 + intervalSeconds)
    }

    /// Next on/off step of one data service. The new toggle time counts from `now`, not from the old toggle time, so the
    /// schedule drifts by up to one timer tick per toggle (BD12).
    public static func toggleServiceIfDue(_ state: ServiceToggleState, now: TimeInterval) -> ServiceToggleStep {
        guard let toggleTime = state.nextToggleTime else {
            return ServiceToggleStep(state: state, action: .none, wantedCheckTime: nil)
        }
        // BD27: the stored time was set as now + the duration of the current state, so further away means the clock
        // moved back: toggle at once instead of waiting out the jump
        let currentDuration = state.currentlyOn ? state.onDurationSeconds : state.offDurationSeconds
        let farFuture = isFarFuture(now: now, next: toggleTime, intervalSeconds: currentDuration)
        guard toggleTime <= now || farFuture else {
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
