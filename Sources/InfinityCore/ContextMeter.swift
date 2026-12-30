import Foundation
import Darwin

/// Status-only telemetry. No transcript, workspace path or native id crosses the pipe.
/// The hash binds a sample to a *native* session in exactly one allowed project.
public struct ContextSample: Codable, Equatable, Sendable {
    public let key: String
    public let source: AgentType
    public let percent: Double?
    public let measuredAt: Date
    public static let lifetime: TimeInterval = 120
    public static let warning: Double = 80

    public static func key(root: String, agent: AgentType, session: String) -> String {
        Hashing.sha256Hex(root + "\0" + agent.rawValue + "\0" + session)
    }

    public func fresh(at now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(measuredAt)
        return elapsed >= 0 && elapsed < Self.lifetime
    }

    private struct Claude: Decodable {
        struct Window: Decodable { let used_percentage: Double? }
        struct Workspace: Decodable { let current_dir: String? }
        let session_id: String
        let cwd: String?
        let workspace: Workspace?
        let context_window: Window
    }

    private struct Codex: Decodable {
        struct Last: Decodable { let totalTokens: Int }
        struct Usage: Decodable { let last: Last; let modelContextWindow: Int? }
        struct Params: Decodable { let threadId: String; let tokenUsage: Usage }
        let method: String
        let params: Params
    }

    private struct Paseo: Decodable {
        let provider: AgentType
        let sessionId, cwd: String
        let contextWindowUsedTokens, contextWindowMaxTokens: Int?
    }

    /// One statusLine input or one app-server notification forwarded by a client in the project.
    /// Missing usage clears the previous measurement. Never substitute cumulative totals.
    public static func parse(_ bytes: Data, agent: AgentType, cwd: String, policy: Policy?,
                             now: Date = Date()) -> Self? {
        guard let policy, !policy.paused, bytes.count <= IngestGate.maxInputBytes else { return nil }
        let id: String, folder: String, value: Double?
        var native = agent
        let decoder = JSONDecoder()
        switch agent {
        case .claude:
            guard let input = try? decoder.decode(Claude.self, from: bytes) else { return nil }
            id = input.session_id
            folder = input.cwd ?? input.workspace?.current_dir ?? ""
            value = input.context_window.used_percentage
        case .codex:
            guard let input = try? decoder.decode(Codex.self, from: bytes),
                  input.method == "thread/tokenUsage/updated" else { return nil }
            id = input.params.threadId
            folder = cwd
            let usage = input.params.tokenUsage
            if let limit = usage.modelContextWindow, limit > 0, usage.last.totalTokens >= 0 {
                value = 100 * Double(usage.last.totalTokens) / Double(limit)
            } else { value = nil }
        case .paseo:
            guard let input = try? decoder.decode(Paseo.self, from: bytes), input.provider != .paseo else { return nil }
            native = input.provider
            id = input.sessionId
            folder = input.cwd
            if let limit = input.contextWindowMaxTokens, let used = input.contextWindowUsedTokens,
               limit > 0, used >= 0, used <= limit {
                value = 100 * Double(used) / Double(limit)
            } else { value = nil }
        default: return nil
        }
        guard CommonEvent.safeIdentifier(id), SecretScanner.redact(id).count == 0,
              folder.hasPrefix("/"), !folder.contains("\0") else { return nil }
        let path = URL(fileURLWithPath: folder).standardizedFileURL.resolvingSymlinksInPath().path
        guard let project = policy.project(containing: path),
              policy.showsSession(agent: native, sessionId: id, projectRoot: path) else { return nil }
        return Self(key: key(root: project.root, agent: native, session: id), source: agent,
                    percent: value.flatMap { (0...100).contains($0) ? $0 : nil }, measuredAt: now)
    }

    public static func label(_ percent: Double?) -> String {
        guard let percent, (0...100).contains(percent) else { return "컨텍스트 Unknown" }
        return "컨텍스트 \(Int(percent))%"
    }
}

/// A bounded, in-memory mailbox. A status update must not create a session, mark it live,
/// contribute to the wiki, or reset the quiet-turn timer.
public struct ContextMeter {
    private var latest: [String: ContextSample] = [:]
    public init() {}
    public var isEmpty: Bool { latest.isEmpty }
    @discardableResult
    public mutating func receive(_ samples: [ContextSample], now: Date, paseoEnabled: Bool = false) -> Bool {
        let previous = latest
        latest = latest.filter { $0.value.fresh(at: now) && (paseoEnabled || $0.value.source != .paseo) }
        for sample in samples where sample.fresh(at: now) && sample.key.utf8.count == 64 {
            guard sample.source != .paseo || paseoEnabled else { continue }
            if let old = latest[sample.key], old.measuredAt > sample.measuredAt { continue }
            guard latest.count < 512 || latest[sample.key] != nil else { continue }
            latest[sample.key] = sample
        }
        return previous.mapValues(\.percent) != latest.mapValues(\.percent)
    }

    public mutating func invalidate(_ event: CommonEvent) {
        switch event.eventType {
        case .promptSubmitted, .sessionStarted, .compactStarted, .compactCompleted, .sessionEnded, .sessionDisconnected:
            let key = ContextSample.key(root: event.projectRoot, agent: event.agentType, session: event.sessionId)
            if let sample = latest[key], sample.measuredAt <= event.timestamp { latest[key] = nil }
        default: break
        }
    }

    public func percent(for session: SessionInfo, now: Date) -> Double? {
        guard !session.hasMockEvents, !session.unconfirmed, SessionFreshness.limit(for: session.status) != nil,
              !SessionFreshness.stale(session, now: now),
              let sample = latest[ContextSample.key(root: session.projectRoot, agent: session.agentType, session: session.sessionId)],
              sample.fresh(at: now), let value = sample.percent, (0...100).contains(value) else { return nil }
        return value
    }
}

/// Local FIFO, one atomic line per write (< POSIX PIPE_BUF). No reader means no delivery,
/// no disk backlog and no waiting for the app. Only the app opens a read end.
public final class ContextPipe {
    private let fd: Int32
    private var buffer = Data()
    private static func path(_ support: URL) -> String { support.appendingPathComponent("context-v1.fifo").path }

    private static func checked(_ fd: Int32) -> Bool {
        var st = stat()
        return fd >= 0 && fstat(fd, &st) == 0 && st.st_uid == getuid()
            && st.st_mode & S_IFMT == S_IFIFO && st.st_mode & 0o077 == 0
    }

    public init?(support: URL) {
        let name = Self.path(support)
        guard mkfifo(name, 0o600) == 0 || errno == EEXIST else { return nil }
        let handle = open(name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard Self.checked(handle) else { if handle >= 0 { close(handle) }; return nil }
        fd = handle
    }
    deinit { close(fd) }

    /// CLI only. The command ignores SIGPIPE in case the app quits between open and write.
    public static func send(_ sample: ContextSample, support: URL) -> Bool {
        guard var bytes = try? JSONEncoder().encode(sample), bytes.count < 512 else { return false }
        bytes.append(10)
        let writer = open(path(support), O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard writer >= 0 else { return false }
        defer { close(writer) }
        guard checked(writer) else { return false }
        return bytes.withUnsafeBytes { Darwin.write(writer, $0.baseAddress!, $0.count) == $0.count }
    }

    public func drain() -> [ContextSample] {
        var bytes = [UInt8](repeating: 0, count: 16384)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
        guard count > 0 else { return [] }
        buffer.append(contentsOf: bytes.prefix(count))
        var samples: [ContextSample] = []
        while let end = buffer.firstIndex(of: 10) {
            let line = buffer[..<end]
            if line.count < 512, let sample = try? JSONDecoder().decode(ContextSample.self, from: line) {
                samples.append(sample)
            }
            buffer.removeSubrange(...end)
        }
        if buffer.count >= 512 { buffer.removeAll() }
        return samples
    }
}
