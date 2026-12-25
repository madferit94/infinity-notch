import Foundation

public struct RuntimePaths {
    public let support: URL
    public let brain: URL
    /// Set for isolated runs (checks): files gathered by an erase go here, never to the person's own Trash.
    public let trash: URL?
    public var policy: URL { support.appendingPathComponent("policy.json") }
    public var spool: Spool { Spool(dir: support.appendingPathComponent("spool")) }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let devRoot = (Bundle.main.object(forInfoDictionaryKey: "INotchDevelopmentBundle") as? Bool) == true
            ? Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("dev-runtime") : nil
        support = environment["INOTCH_SUPPORT"].map { URL(fileURLWithPath: $0) }
            ?? devRoot?.appendingPathComponent("Support") ?? home.appendingPathComponent("Library/Application Support/InfinityNotch")
        brain = environment["INOTCH_BRAIN"].map { URL(fileURLWithPath: $0) }
            ?? devRoot?.appendingPathComponent("Brain") ?? home.appendingPathComponent("InfinityBrain")
        trash = environment["INOTCH_TRASH"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
    }
}

