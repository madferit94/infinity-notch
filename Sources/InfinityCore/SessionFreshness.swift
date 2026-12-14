import Foundation

/// When a live status can no longer be claimed. A hook-observed session reports nothing when its process is
/// killed or its terminal is closed without a SessionEnd, so the last status would otherwise look live forever.
/// After the limit the row is shown as "확인 불가" with its last-seen time; the stored status is not changed.
/// Limits are deliberately generous: a long tool run or a user away from the keyboard is normal.
public enum SessionFreshness {
    public static func limit(for status: SessionStatus,
                             environment: [String: String] = ProcessInfo.processInfo.environment) -> TimeInterval? {
        // Development checks shorten the limits (seconds) with INOTCH_STALE_RUNNING / _TOOL / _WAITING.
        func value(_ key: String, _ fallback: TimeInterval) -> TimeInterval {
            environment[key].flatMap(TimeInterval.init).flatMap { $0 > 0 ? $0 : nil } ?? fallback
        }
        switch status {
        case .running: return value("INOTCH_STALE_RUNNING", 10 * 60)            // a turn normally emits events
        case .toolExecuting: return value("INOTCH_STALE_TOOL", 60 * 60)         // builds, tests, training runs
        case .waitingApproval, .waitingInput, .idle: return value("INOTCH_STALE_WAITING", 12 * 60 * 60)
        case .completed, .error, .disconnected, .unknown: return nil            // not a live claim
        }
    }

    public static func stale(_ session: SessionInfo, now: Date = Date(),
                             environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard let limit = limit(for: session.status, environment: environment) else { return false }
        guard let seen = session.lastEventAt else { return true }
        return now.timeIntervalSince(seen) > limit
    }
}
