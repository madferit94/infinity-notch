import Foundation
import Darwin

/// Status-only telemetry. No transcript, workspace path or native id crosses the pipe.
/// The hash binds a sample to a *native* session in exactly one allowed project.
public struct ContextSample: Codable, Equatable, Sendable {
    public let key: String
    /// Optional, display-only lookup for an existing Paseo listing without a matching native hook.
    /// A placeholder is never allowed to trigger a save.
    public let listingKey: String?
    /// Set only by the isolated app check. Raw input cannot mark itself as an example.
    fileprivate let example: Bool?
    public let source: AgentType
    public let percent: Double?
    public let measuredAt: Date
    /// The recent Codex call is only a display estimate, not a window measurement.
    public var measuredForSnap: Double? { source == .codex ? nil : percent }
    public static let lifetime: TimeInterval = 120
    /// A session waiting for its user does not change its context. The value reported after
    /// its last turn stays true until the next request, compaction or ending clears it, so it
    /// is kept while the session waits (as long as a waiting session is shown as live at all).
    public static let settledLifetime: TimeInterval = 12 * 60 * 60
    public static let warning: Double = 80

    public static func key(root: String, agent: AgentType, session: String) -> String {
        Hashing.sha256Hex(root + "\0" + agent.rawValue + "\0" + session)
    }

    public func fresh(at now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(measuredAt)
        return elapsed >= 0 && elapsed < Self.lifetime
    }

    /// Still worth keeping: fresh, or possibly the standing value of a waiting session.
    public func kept(at now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(measuredAt)
        return elapsed >= 0 && elapsed < Self.settledLifetime
    }

    // Decode identity strictly. A provider can omit a window or change a numeric
    // field's type mid-session. That must clear a prior high sample, not prolong it.
    private struct UsageField<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    private struct Claude: Decodable {
        struct Window: Decodable { let used_percentage: Double? }
        struct Workspace: Decodable { let current_dir: String? }
        let session_id: String
        let cwd: String?
        let workspace: Workspace?
        let context_window: UsageField<Window>?
    }

    private struct Codex: Decodable {
        struct Last: Decodable { let totalTokens: Int }
        struct Usage: Decodable { let last: Last; let modelContextWindow: Int? }
        struct Params: Decodable { let threadId: String; let tokenUsage: UsageField<Usage>? }
        let method: String
        let params: Params
    }

    private struct Paseo: Decodable {
        let provider: AgentType
        let sessionId, cwd: String
        let paseoId: String?
        let contextWindowUsedTokens, contextWindowMaxTokens: UsageField<Int>?
    }

    /// One statusLine input or one app-server notification forwarded by a client in the project.
    /// Missing usage clears the previous measurement. Never substitute cumulative totals.
    public static func parse(_ bytes: Data, agent: AgentType, cwd: String, policy: Policy?,
                             now: Date = Date(), example: Bool = false) -> Self? {
        guard let policy, !policy.paused, bytes.count <= IngestGate.maxInputBytes else { return nil }
        let id: String, folder: String, value: Double?
        var paseoID: String?
        var native = agent
        let decoder = JSONDecoder()
        switch agent {
        case .claude:
            guard let input = try? decoder.decode(Claude.self, from: bytes) else { return nil }
            id = input.session_id
            folder = input.cwd ?? input.workspace?.current_dir ?? ""
            value = input.context_window?.value?.used_percentage
        case .codex:
            guard let input = try? decoder.decode(Codex.self, from: bytes),
                  input.method == "thread/tokenUsage/updated" else { return nil }
            id = input.params.threadId
            folder = cwd
            if let usage = input.params.tokenUsage?.value, let limit = usage.modelContextWindow,
               limit > 0, usage.last.totalTokens >= 0 {
                value = 100 * Double(usage.last.totalTokens) / Double(limit)
            } else { value = nil }
        case .paseo:
            guard let input = try? decoder.decode(Paseo.self, from: bytes), input.provider != .paseo else { return nil }
            paseoID = input.paseoId
            native = input.provider
            id = input.sessionId
            folder = input.cwd
            if let limit = input.contextWindowMaxTokens?.value, let used = input.contextWindowUsedTokens?.value,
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
        var listingKey: String?
        if let paseoID {
            let placeholder = PaseoLink.placeholderPrefix + paseoID
            guard CommonEvent.safeIdentifier(paseoID), SecretScanner.redact(paseoID).count == 0,
                  CommonEvent.safeIdentifier(placeholder) else { return nil }
            if policy.showsSession(agent: native, sessionId: placeholder, projectRoot: path) {
                listingKey = key(root: project.root, agent: native, session: placeholder)
            }
        }
        return Self(key: key(root: project.root, agent: native, session: id), listingKey: listingKey,
                    example: example ? true : nil, source: agent,
                    percent: value.flatMap { (0...100).contains($0) ? $0 : nil }, measuredAt: now)
    }

    public static func label(_ percent: Double?) -> String {
        guard let percent, (0...100).contains(percent) else { return "컨텍스트 Unknown" }
        return "컨텍스트 \(Int(percent))%"
    }

    /// The short gauge of a session row. A Codex value is "recent call ÷ model window",
    /// an approximation, and must not read like a measurement.
    public static func short(_ percent: Double, source: AgentType?) -> String {
        (source == .codex ? "약 " : "") + "\(Int(percent))%"
    }

    public static func originLabel(_ source: AgentType?) -> String {
        switch source {
        case .claude: return "Claude 상태 줄"
        case .codex: return "Codex 최근 호출 추정"
        case .paseo: return "Paseo 제공값"
        default: return ""
        }
    }
}

/// When each source last delivered a usage report, for `inotch doctor`. The gauge itself lives
/// only in the app's memory; without this note nobody can tell "never connected" from "connected,
/// but the provider sent no number". Holds no session, project, text or percentage.
public struct MeterReceipts: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var at: Date
        /// The report carried a usable percentage (otherwise the gauge shows Unknown).
        public var measured: Bool
    }
    public private(set) var sources: [String: Entry] = [:]
    public init() {}

    private static func file(_ support: URL) -> URL { support.appendingPathComponent("meter-receipts.json") }

    /// Returns whether anything a reader would notice changed (a new source, or measured ↔ Unknown).
    @discardableResult
    public mutating func note(_ samples: [ContextSample]) -> Bool {
        var noticed = false
        for sample in samples {
            var entry = Entry(at: sample.measuredAt, measured: sample.percent != nil)
            let old = sources[sample.source.rawValue]
            if let old, old.at > entry.at { continue }
            // Several sessions share one source. One of them without a number must not
            // flip the line back and forth: a number seen in the last two minutes stands.
            if let old, old.measured, !entry.measured, entry.at.timeIntervalSince(old.at) < ContextSample.lifetime {
                entry = Entry(at: old.at, measured: true)
            }
            if old == nil || old?.measured != entry.measured { noticed = true }
            sources[sample.source.rawValue] = entry
        }
        return noticed
    }

    public static func load(from support: URL) -> MeterReceipts {
        guard let data = try? Data(contentsOf: file(support)), data.count <= 4096,
              let value = try? JSONDecoder().decode(MeterReceipts.self, from: data) else { return MeterReceipts() }
        return value
    }

    public func save(to support: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        let url = Self.file(support)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// One line per source that has ever reported, newest first.
    public func lines(now: Date = Date()) -> [String] {
        sources.sorted { ($0.value.at, $0.key) > ($1.value.at, $1.key) }.compactMap { name, entry in
            guard let agent = AgentType(rawValue: name) else { return nil }
            let label = ContextSample.originLabel(agent)
            guard !label.isEmpty else { return nil }
            let seconds = max(0, Int(now.timeIntervalSince(entry.at)))
            let ago = seconds < 120 ? "\(seconds)초 전" : seconds < 7200 ? "\(seconds / 60)분 전" : "\(seconds / 3600)시간 전"
            return label + " · " + ago + " · " + (entry.measured ? "수치 있음" : "수치 없음(Unknown)")
        }
    }
}

/// A bounded, in-memory mailbox. A status update must not create a session, mark it live,
/// contribute to the wiki, or reset the quiet-turn timer.
public struct ContextMeter {
    private var latest: [String: ContextSample] = [:]
    /// The last fresh value of a session at the moment it ended. Ending clears the live
    /// value, yet the save scheduled by that same ending still has to know how full it was.
    private var parting: [String: ContextSample] = [:]
    // A provider may replay its last window after a compaction. Do not treat
    // the wall-clock arrival of that same value as a new observation.
    private var compacted: [String: ContextSample] = [:]
    // 입력 대기 중 유지하는 제공값은 보존한다. 작업 중에만 보여 줄 최신 추정치는 별도로 둔다.
    private var workingEstimates: [String: ContextSample] = [:]
    private var swept: Date?
    /// The end-of-session save runs after the quiet moment, so the value outlives it by a little.
    public static let partingLifetime: TimeInterval = 300
    public init() {}
    public var isEmpty: Bool { latest.isEmpty && parting.isEmpty }
    @discardableResult
    public mutating func receive(_ samples: [ContextSample], now: Date, paseoEnabled: Bool = false) -> Bool {
        var changed = false
        compacted = compacted.filter { paseoEnabled && $0.value.kept(at: now) }
        let count = latest.count
        latest = latest.filter { $0.value.kept(at: now) && (paseoEnabled || $0.value.source != .paseo) }
        let estimateCount = workingEstimates.count
        workingEstimates = workingEstimates.filter { latest[$0.key]?.source == .paseo && $0.value.fresh(at: now) }
        if workingEstimates.count != estimateCount { changed = true }
        // A value that stopped being fresh since the last look changes what a working session shows.
        if let before = swept, latest.values.contains(where: { $0.fresh(at: before) && !$0.fresh(at: now) }) {
            changed = true
        }
        swept = now
        parting = parting.filter {
            now.timeIntervalSince($0.value.measuredAt) < Self.partingLifetime && (paseoEnabled || $0.value.source != .paseo)
        }
        if count != latest.count { changed = true }
        for sample in samples where sample.fresh(at: now) && sample.key.utf8.count == 64 {
            guard sample.source == .claude || sample.source == .codex || (sample.source == .paseo && paseoEnabled),
                  sample.listingKey == nil || sample.source == .paseo else { continue }
            if let old = latest[sample.key], old.measuredAt > sample.measuredAt { continue }
            if let prior = compacted[sample.key], sample.source == .paseo, sample.percent != nil {
                guard sample.measuredAt > prior.measuredAt, sample.percent != prior.percent else { continue }
                compacted[sample.key] = nil
            }
            if sample.source == .codex, let old = latest[sample.key], old.source == .paseo,
               old.percent != nil {
                if let prior = workingEstimates[sample.key], prior.measuredAt > sample.measuredAt { continue }
                if old.example == sample.example {
                    if !old.fresh(at: now), workingEstimates[sample.key]?.percent != sample.percent { changed = true }
                    workingEstimates[sample.key] = sample
                }
                continue
            }
            if let alias = sample.listingKey,
               let prior = latest.values.first(where: { $0.listingKey == alias && $0.key != sample.key }) {
                guard prior.measuredAt <= sample.measuredAt else { continue }
                latest[prior.key] = nil
                workingEstimates[prior.key] = nil
                changed = true
            }
            guard latest.count < 512 || latest[sample.key] != nil else { continue }
            let old = latest[sample.key]
            if let old, sample.source == .paseo {
                // Direct Claude reports win while fresh. A late clear from a
                // previous bridge must not erase a different live listing.
                if old.source == .claude && old.percent != nil && old.fresh(at: now) { continue }
                if sample.percent == nil && old.listingKey != sample.listingKey { continue }
            }
            if old?.percent != sample.percent || old?.source != sample.source ||
                old?.listingKey != sample.listingKey || old?.example != sample.example {
                changed = true
            }
            workingEstimates[sample.key] = nil
            latest[sample.key] = sample
        }
        return changed
    }

    public mutating func invalidate(_ event: CommonEvent) {
        switch event.eventType {
        case .promptSubmitted, .sessionStarted, .compactStarted, .compactCompleted, .sessionEnded, .sessionDisconnected:
            let key = ContextSample.key(root: event.projectRoot, agent: event.agentType, session: event.sessionId)
            // A repeated or late ending must not erase the value the first ending kept.
            if event.eventType != .sessionEnded, let kept = parting[key], kept.measuredAt <= event.timestamp {
                parting[key] = nil
            }
            if let sample = latest[key], sample.measuredAt <= event.timestamp {
                if event.eventType == .compactStarted || event.eventType == .compactCompleted,
                   sample.source == .paseo, sample.percent != nil {
                    if compacted.count >= 512, let oldest = compacted.min(by: { $0.value.measuredAt < $1.value.measuredAt }) {
                        compacted.removeValue(forKey: oldest.key)
                    }
                    compacted[key] = sample
                }
                workingEstimates[key] = nil
                latest[key] = nil
                if event.eventType == .sessionEnded, sample.percent != nil, sample.kept(at: event.timestamp),
                   parting.count < 64 || parting[key] != nil {
                    // Counted from the ending: the session may have waited a long time at this value.
                    parting[key] = ContextSample(key: sample.key, listingKey: sample.listingKey, example: sample.example,
                                                 source: sample.source, percent: sample.percent, measuredAt: event.timestamp)
                }
            }
        default: break
        }
    }

    public func reading(for session: SessionInfo, now: Date, allowListing: Bool = false) -> ContextSample? {
        guard !latest.isEmpty, !session.unconfirmed, SessionFreshness.limit(for: session.status) != nil,
              !SessionFreshness.stale(session, now: now) else { return nil }
        let key = ContextSample.key(root: session.projectRoot, agent: session.agentType, session: session.sessionId)
        let candidate: ContextSample?
        if session.viaPaseo && session.sessionId.hasPrefix(PaseoLink.placeholderPrefix) {
            guard allowListing else { return nil }
            candidate = latest.values.first { $0.listingKey == key }
        } else {
            if let provider = latest[key], provider.source == .paseo, !provider.fresh(at: now),
               !Self.waits(session.status), let estimate = workingEstimates[key], estimate.fresh(at: now) {
                candidate = estimate
            } else {
                candidate = latest[key]
            }
        }
        guard let sample = candidate, (sample.example == true) == session.hasMockEvents,
              sample.fresh(at: now) || (Self.waits(session.status) && sample.kept(at: now)),
              let value = sample.percent,
              (0...100).contains(value) else { return nil }
        return sample
    }

    private static func waits(_ status: SessionStatus) -> Bool { status == .waitingInput || status == .idle }

    /// What an ended session last reported, for the one save its ending scheduled.
    /// Never shown as a live gauge: only a completed, exactly matching session gets it.
    public func partingReading(for session: SessionInfo, now: Date) -> ContextSample? {
        guard session.status == .completed, !session.unconfirmed else { return nil }
        let key = ContextSample.key(root: session.projectRoot, agent: session.agentType, session: session.sessionId)
        guard let sample = parting[key], (sample.example == true) == session.hasMockEvents,
              let value = sample.percent, (0...100).contains(value),
              (0..<Self.partingLifetime).contains(now.timeIntervalSince(sample.measuredAt)) else { return nil }
        return sample
    }

    /// Only an exact native session match may inform the quiet-turn save gate.
    public func percent(for session: SessionInfo, now: Date) -> Double? {
        reading(for: session, now: now)?.percent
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
