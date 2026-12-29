import Foundation

/// `inotch snap` / `inotch erase … --yes` → running app. The app is the only writer of the ledger, so the terminal
/// leaves a small request file and the app performs the same action as its button, then leaves a reply.
/// A request names only a folder; the app decides from its own policy whether that folder may be saved.
public struct SnapRequest: Codable, Equatable, Sendable {
    /// Which action is asked for. The file name says it (`snap-<id>.json`, `erase-<id>.json`), not the contents,
    /// so an app that does not know a kind never mistakes it for another.
    public enum Kind: String, Sendable, CaseIterable { case snap, erase }
    /// A request nobody picked up (app not running) must not fire when the app starts later.
    public static let maxAge: TimeInterval = 60

    public struct Reply: Codable, Equatable, Sendable {
        public var status: String      // verified | noop | waiting | needs_attention | failed | denied
        public var message: String
        public var snapshot: String?
        public init(status: String, message: String, snapshot: String? = nil) {
            self.status = status; self.message = message; self.snapshot = snapshot
        }
        public var succeeded: Bool { [SnapStatus.verified.rawValue, SnapStatus.noop.rawValue, Self.erased].contains(status) }
        /// The status an erase request is answered with when the project's records are gone.
        public static let erased = "erased"
    }

    public var id: String
    public var projectRoot: String
    public var requestedAt: Date
    public var kind = Kind.snap
    private enum CodingKeys: String, CodingKey { case id, projectRoot, requestedAt }

    public static func directory(support: URL) -> URL { support.appendingPathComponent("requests") }
    private func requestURL(_ support: URL) -> URL {
        Self.directory(support: support).appendingPathComponent("\(kind.rawValue)-\(id).json")
    }
    private func replyURL(_ support: URL) -> URL {
        Self.directory(support: support).appendingPathComponent("\(kind.rawValue)-\(id).reply.json")
    }
    private static let coder: (JSONEncoder, JSONDecoder) = {
        let e = JSONEncoder(), d = JSONDecoder()
        e.dateEncodingStrategy = .iso8601; d.dateDecodingStrategy = .iso8601
        return (e, d)
    }()

    public static func submit(projectRoot: String, support: URL, now: Date = Date(), kind: Kind = .snap) throws -> SnapRequest {
        let dir = directory(support: support)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Whole seconds, as the file stores it, so the value handed back equals the one read later.
        let request = SnapRequest(id: UUID().uuidString.lowercased(), projectRoot: projectRoot,
                                  requestedAt: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)), kind: kind)
        try AtomicFile.write(try coder.0.encode(request), to: request.requestURL(support), permissions: 0o600)
        return request
    }

    /// Oldest first. Expired, future-dated or unreadable requests and stale replies are removed.
    public static func pending(support: URL, now: Date = Date()) -> [SnapRequest] {
        let dir = directory(support: support), fm = FileManager.default
        var found: [SnapRequest] = []
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".json") {
            guard let kind = Kind.allCases.first(where: { name.hasPrefix($0.rawValue + "-") }) else { continue }
            let url = dir.appendingPathComponent(name)
            if name.hasSuffix(".reply.json") {
                let written = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
                if written.map({ now.timeIntervalSince($0) > maxAge * 5 }) ?? true { try? fm.removeItem(at: url) }
                continue
            }
            let id = String(name.dropFirst(kind.rawValue.count + 1).dropLast(".json".count))
            guard CommonEvent.safeIdentifier(id), let data = try? Data(contentsOf: url), data.count <= 4096,
                  var request = try? coder.1.decode(SnapRequest.self, from: data), request.id == id,
                  request.projectRoot.hasPrefix("/"), !request.projectRoot.contains("\0"),
                  (0...maxAge).contains(now.timeIntervalSince(request.requestedAt)) else {
                try? fm.removeItem(at: url)
                continue
            }
            request.kind = kind
            found.append(request)
        }
        return found.sorted { ($0.requestedAt, $0.id) < ($1.requestedAt, $1.id) }
    }

    /// The reply is written before the request disappears, so a waiting terminal never sees neither.
    /// `claude -p …; inotch snap`: a record the last hook wrote a moment before the request must reach the ledger
    /// before the request is served. One attempt per request: a file the ledger cannot take stays in the spool
    /// (and other projects keep writing to it), which must not hold the request until the terminal gives up.
    public struct DrainFirst {
        private var attempted: String?
        public init() {}
        public mutating func needed(for request: SnapRequest?, spoolHasFiles: Bool) -> Bool {
            guard let request else { attempted = nil; return false }
            if spoolHasFiles, attempted != request.id { attempted = request.id; return true }
            return false
        }
    }

    /// A terminal that gave up has removed its request; answering it would only leave a file nobody reads.
    public func reply(_ reply: Reply, support: URL) throws {
        guard FileManager.default.fileExists(atPath: requestURL(support).path) else { return }
        try AtomicFile.write(try Self.coder.0.encode(reply), to: replyURL(support), permissions: 0o600)
        try? FileManager.default.removeItem(at: requestURL(support))
    }

    public func cancel(support: URL) {
        try? FileManager.default.removeItem(at: requestURL(support))
    }

    /// Where the waiting request lies, for a caller that must take it back from a signal handler.
    public func requestPath(support: URL) -> String { requestURL(support).path }

    /// Which recorded project `inotch erase <folder>` means. The ledger is asked about the folder exactly as typed
    /// first: a project inside another connected project, or one that was disconnected, is still a project of its
    /// own there. Only when the typed folder has no records does the connected project that contains it count, and
    /// the caller must then not erase without showing that it is a different folder.
    public static func eraseTarget(typed: String, containing: String?, recorded: (String) throws -> String?) rethrows
        -> (root: String, id: String, isTypedFolder: Bool)? {
        if let id = try recorded(typed) { return (typed, id, true) }
        guard let containing, containing.precomposedStringWithCanonicalMapping != typed.precomposedStringWithCanonicalMapping,
              let id = try recorded(containing) else { return nil }
        return (containing, id, false)
    }

    /// Polls for the reply. Nil when the app did not answer in time.
    public func awaitReply(support: URL, timeout: TimeInterval, poll: TimeInterval = 0.1) -> Reply? {
        let url = replyURL(support)
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let data = try? Data(contentsOf: url), let reply = try? Self.coder.1.decode(Reply.self, from: data) {
                try? FileManager.default.removeItem(at: url)
                return reply
            }
            Thread.sleep(forTimeInterval: poll)
        } while Date() < deadline
        return nil
    }
}
