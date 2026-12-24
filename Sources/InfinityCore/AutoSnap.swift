import Foundation

/// When a session is saved without a button press (opt-in per project, off by default).
///
/// A session becomes due a quiet moment after its agent stopped a turn or ended. An agent kept open by an
/// orchestrator never ends its session, it only stops turns, so the turn is the trigger. Any sign that the work
/// went on (a new request, a tool) takes the session off the schedule until the next stop.
public struct AutoSnapSchedule {
    /// Long enough for a follow-up request typed right after an answer to arrive first.
    public static let settle: TimeInterval = 20

    private var due: [String: Date] = [:]
    public init() {}

    public var isEmpty: Bool { due.isEmpty }

    public mutating func received(_ event: CommonEvent, enabled: Bool, now: Date) {
        let key = event.sessionKey
        guard enabled else { due[key] = nil; return }
        switch event.eventType {
        case .turnStopped, .sessionEnded:
            due[key] = now.addingTimeInterval(Self.settle)
        case .promptSubmitted, .toolStarted, .toolCompleted, .toolFailed, .approvalRequested, .subagentStarted, .compactStarted:
            due[key] = nil
        default:
            break      // status observations and other lifecycle notes neither start nor cancel a save
        }
    }

    /// One session whose quiet moment has passed (the one waiting longest), removed from the schedule.
    public mutating func next(now: Date) -> String? {
        guard let ready = due.filter({ $0.value <= now }).min(by: { ($0.value, $0.key) < ($1.value, $1.key) }) else { return nil }
        due[ready.key] = nil
        return ready.key
    }

    /// Puts a session back when the app could not save it at that moment (another save had just started).
    public mutating func postpone(_ session: String, until date: Date) { due[session] = date }
}
