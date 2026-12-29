import Foundation

public struct RuntimePaths {
    public let support: URL
    public let brain: URL
    /// Set for isolated runs (checks): files gathered by an erase go here, never to the person's own Trash.
    public let trash: URL?
    public var policy: URL { support.appendingPathComponent("policy.json") }
    public var spool: Spool { Spool(dir: support.appendingPathComponent("spool")) }

    /// The bundle built for development and checks (scripts/bundle-app.sh). The installed app is not one: it keeps
    /// its data in the person's own folders and offers no development examples.
    public static var isDevelopmentBundle: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "INotchDevelopmentBundle") as? Bool) == true
    }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let devRoot = Self.isDevelopmentBundle
            ? Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("dev-runtime") : nil
        support = environment["INOTCH_SUPPORT"].map { URL(fileURLWithPath: $0) }
            ?? devRoot?.appendingPathComponent("Support") ?? home.appendingPathComponent("Library/Application Support/InfinityNotch")
        brain = environment["INOTCH_BRAIN"].map { URL(fileURLWithPath: $0) }
            ?? devRoot?.appendingPathComponent("Brain") ?? home.appendingPathComponent("InfinityBrain")
        // A development bundle keeps what it erases beside its own data, never in the person's Trash.
        trash = environment["INOTCH_TRASH"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? devRoot?.appendingPathComponent("Trash")
    }
}

/// Whether the app is running, as seen from the terminal. The app holds `<brain>/.writer.lock` for as long as it has
/// the ledger open, so a lock that cannot be shared means it is there. Nothing is stored or shown while it is not:
/// hook records only wait in the spool, up to `Spool.maxPending`, and then they are dropped.
public enum AppPresence {
    public enum State: Equatable { case running, notRunning, unknown }

    public static func state(brain: URL) -> State {
        let fd = open(brain.appendingPathComponent(".writer.lock").path, O_RDONLY)
        guard fd >= 0 else { return errno == ENOENT ? .notRunning : .unknown }     // no lock file: it never ran here
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 { flock(fd, LOCK_UN); return .notRunning }
        return errno == EWOULDBLOCK ? .running : .unknown
    }

    /// The line `inotch status` and `inotch doctor` begin with when the app is not running. Nil when it is.
    public static func warning(brain: URL, waiting: Int) -> String? {
        guard state(brain: brain) == .notRunning else { return nil }
        var line = "⚠️ Infinity Notch 앱이 꺼져 있습니다. 켜기 전까지는 저장도 화면 표시도 되지 않습니다."
        if waiting > 0 {
            line += " 받아 둔 기록 \(waiting)건이 기다리는 중입니다"
            line += waiting >= Spool.maxPending ? "(한도 \(Spool.maxPending)건에 닿아 새 기록은 버려지고 있습니다)." : "(한도 \(Spool.maxPending)건, 넘으면 새 기록은 버려집니다)."
        }
        return line + " 앱을 켜면 기다리던 기록부터 처리합니다."
    }
}
