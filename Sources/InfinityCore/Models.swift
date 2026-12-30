import Foundation

public enum AgentType: String, Codable, CaseIterable, Sendable {
    case codex, claude, hermes, paseo, antigravity

    public var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .hermes: return "Hermes"
        case .paseo: return "Paseo"
        case .antigravity: return "Antigravity"
        }
    }
}

/// Normalized event types (DATA_MODEL §1.1).
public enum EventType: String, Codable, CaseIterable, Sendable {
    case orchestratorLinked = "session.orchestrator_linked"
    /// Status-only observation (Paseo agent snapshot, or a hook event while wiki storage is off).
    /// Updates the session row only: never stored in the event ledger, never snapped into the wiki.
    case statusObserved = "session.status_observed"
    case sessionStarted = "session.started"
    case sessionEnded = "session.ended"
    case sessionDisconnected = "session.disconnected"
    case promptSubmitted = "prompt.submitted"
    case toolStarted = "tool.started"
    case toolCompleted = "tool.completed"
    case toolFailed = "tool.failed"
    case approvalRequested = "approval.requested"
    case turnStopped = "turn.stopped"
    case turnInterrupted = "turn.interrupted"
    case compactStarted = "compact.started"
    case compactCompleted = "compact.completed"
    case subagentStarted = "subagent.started"
    case subagentStopped = "subagent.stopped"
}

/// Where an event came from. `devMock` events are development examples only and must never be
/// presented as a real agent integration.
public enum EventOrigin: String, Codable, Sendable {
    case hook          // received by `inotch ingest` from an official agent hook
    case paseoSnapshot = "paseo_snapshot"
    case devMock = "dev_mock"
}

public enum VerificationStatus: String, Codable, Sendable {
    case observed, userStated = "user_stated", agentClaim = "agent_claim",
         userConfirmed = "user_confirmed", unknown
}

public enum SessionStatus: String, Codable, Sendable {
    case idle, running, toolExecuting = "tool_executing", waitingInput = "waiting_input",
         waitingApproval = "waiting_approval", completed, error, disconnected, unknown

    public var label: String {
        switch self {
        case .idle: return "Idle"
        case .running: return "Running"
        case .toolExecuting: return "Tool Executing"
        case .waitingInput: return "Waiting for Input"
        case .waitingApproval: return "Waiting for Approval"
        case .completed: return "Completed"
        case .error: return "Error"
        case .disconnected: return "Disconnected"
        case .unknown: return "Unknown"
        }
    }

    /// Only statuses derivable from an observed event. `nil` → event does not change status.
    public static func derived(from type: EventType) -> SessionStatus? {
        switch type {
        case .sessionStarted: return .idle
        case .promptSubmitted, .toolCompleted, .toolFailed: return .running
        case .toolStarted: return .toolExecuting
        case .approvalRequested: return .waitingApproval
        case .turnStopped, .turnInterrupted: return .waitingInput
        case .sessionEnded: return .completed
        case .sessionDisconnected: return .disconnected
        case .orchestratorLinked, .statusObserved, .compactStarted, .compactCompleted, .subagentStarted, .subagentStopped: return nil
        }
    }
}

public enum Stone: String, Codable, CaseIterable, Sendable, Identifiable {
    case space, mind, reality, time, soul, power
    public var id: String { rawValue }
    /// Asset file stem used by the graphics work area (`assets/graphics/stones/<stem>-micro.png`).
    public var assetStem: String {
        switch self {
        case .space: return "connection"
        case .mind: return "knowledge"
        case .reality: return "verification"
        case .time: return "time"
        case .soul: return "intent"
        case .power: return "execution"
        }
    }
    public var title: String {
        switch self {
        case .space: return "Space"; case .mind: return "Mind"; case .reality: return "Reality"
        case .time: return "Time"; case .soul: return "Soul"; case .power: return "Power"
        }
    }
    /// Which stones an event feeds (PRODUCT_SPEC §5, rule-based, no LLM).
    public static func triggered(by event: CommonEvent) -> [Stone] {
        switch event.eventType {
        case .sessionStarted: return [.space]
        case .promptSubmitted:
            let markers = MarkerParser.parse(event.payload["text"] ?? "")
            guard !markers.isEmpty else { return [.soul] }
            return markers.contains { $0.kind == .todo || $0.kind == .todoDone } ? [.soul, .mind, .power] : [.soul, .mind]
        case .toolStarted: return [.power]
        case .toolCompleted: return event.payload["exit_code"].flatMap(Int.init) == nil ? [.power] : [.power, .reality]
        case .toolFailed: return [.reality]
        case .turnStopped:
            guard let text = event.payload["last_assistant_message"], !text.isEmpty else { return [.time] }
            return MarkerParser.parse(text).contains { $0.kind == .todo || $0.kind == .todoDone } ? [.mind, .time, .power] : [.mind, .time]
        case .sessionEnded, .turnInterrupted: return [.time]
        default: return []
        }
    }
}

public enum StoneState: String, Codable, Sendable {
    case dormant, collecting, active, processing, synced, error
}

/// Common event (DATA_MODEL §1). `payload` only ever contains whitelisted, redacted fields.
public struct CommonEvent: Codable, Sendable, Equatable {
    public var deliveryId: String
    public var agentType: AgentType
    public var sessionId: String
    public var agentId: String
    public var projectId: String
    public var projectRoot: String
    public var eventType: EventType
    public var timestamp: Date
    public var origin: EventOrigin
    public var sourceName: String
    public var providerKeys: [String: String]
    public var payload: [String: String]
    public var verification: VerificationStatus
    public var redactionCount: Int

    public init(deliveryId: String = CommonEvent.newDeliveryId(), agentType: AgentType, sessionId: String,
                agentId: String? = nil, projectId: String, projectRoot: String, eventType: EventType,
                timestamp: Date = Date(), origin: EventOrigin, sourceName: String,
                providerKeys: [String: String] = [:], payload: [String: String] = [:],
                verification: VerificationStatus = .observed, redactionCount: Int = 0) {
        self.deliveryId = deliveryId; self.agentType = agentType; self.sessionId = sessionId
        self.agentId = agentId ?? "\(agentType.rawValue):\(sessionId)"
        self.projectId = projectId; self.projectRoot = projectRoot; self.eventType = eventType
        self.timestamp = timestamp; self.origin = origin; self.sourceName = sourceName
        self.providerKeys = providerKeys; self.payload = payload; self.verification = verification
        self.redactionCount = redactionCount
    }

    public var sessionKey: String { "\(agentType.rawValue):\(sessionId)" }

    /// A prompt record that is Paseo's notice about another agent (it finished, it waits), not a request.
    public var isAgentNotification: Bool {
        eventType == .promptSubmitted && providerKeys["paseo_message"] == PaseoEnvelope.Kind.notification.rawValue
    }

    /// IDs appear as file components in raw provenance paths.
    public static func safeIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 160 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    public static func newDeliveryId() -> String { "d_" + UUID().uuidString.lowercased() }

    public var payloadHash: String {
        let canon = payload.keys.sorted().map { "\($0)=\(payload[$0]!)" }.joined(separator: "\u{1F}")
        return Hashing.sha256Hex(canon)
    }
}

public struct SessionInfo: Sendable, Equatable, Identifiable {
    /// Local display number shared by the rail and the session list.
    public var number: Int64 = 0
    public var id: String { sessionKey }
    public var sessionKey: String
    public var agentType: AgentType
    public var sessionId: String
    public var projectId: String
    public var projectRoot: String
    public var status: SessionStatus
    public var lastEventAt: Date?
    public var lastPrompt: String?
    public var unsnappedCount: Int
    /// Unsnapped records a snap can turn into wiki lines (requests, tool results, agent reports).
    /// Session starts and ends alone are kept as sources by the next snap but add nothing to read.
    public var unsnappedContent: Int = 0
    public var viaPaseo: Bool = false
    public var hasMockEvents: Bool
    /// Display only: the live status cannot be confirmed right now (e.g. Paseo link off or failing). Set by the app.
    public var unconfirmed: Bool = false
    /// Display-only percentage (0...100). Absent or expired measurements are unknown, never zero.
    public var contextUsage: Double?
    public var contextSource: AgentType? = nil
}

public enum ProjectIdentity {
    /// realpath of the git root above `cwd`, else `cwd` (DATA_MODEL §2.2). No git process is spawned.
    public static func root(for cwd: String) -> String {
        let real = (cwd as NSString).resolvingSymlinksInPath
        var url = URL(fileURLWithPath: real)
        let fm = FileManager.default
        while true {
            if fm.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.path }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { return real }
            url = parent
        }
    }
    public static func projectId(root: String) -> String { "p_" + String(Hashing.sha256Hex(root).prefix(8)) }
    public static func slugBase(root: String) -> String {
        // Composed form, so that a page named after a Hangul folder is found by typing its name.
        let name = URL(fileURLWithPath: root).lastPathComponent.lowercased().precomposedStringWithCanonicalMapping
        let allowed = name.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let s = String(allowed).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return s.isEmpty ? "project" : s
    }
}
