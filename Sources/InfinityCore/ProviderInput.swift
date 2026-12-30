import Foundation
import CoreFoundation

/// Reads only the documented stdin fields. Paths to provider transcripts are never opened.
struct ProviderInput {
    let agent: AgentType
    let name: String
    let type: EventType
    let fields: [String: Any]
    var workspaces: [String] = []

    static func decode(agent: AgentType, json: [String: Any]) throws -> Self {
        if agent == .paseo { return try paseo(json) }
        let nameKey = agent == .antigravity ? "hookEventName" : "hook_event_name"
        guard let name = json[nameKey] as? String else { throw DropReason.unidentified }
        guard var type = HookAdapter(rawValue: agent.rawValue)?.events[name] else { throw DropReason.unknownEvent }
        var fields: [String: Any] = [:]
        var workspaces: [String] = []
        switch agent {
        case .codex, .claude:
            fields = json
        case .antigravity:
            guard let paths = json["workspacePaths"] as? [String], !paths.isEmpty else { throw DropReason.unidentified }
            workspaces = paths
            fields["session_id"] = json["conversationId"]
            fields["cwd"] = json["cwd"]
            fields["model"] = json["modelName"]
            if name == "PreInvocation" {
                guard json["invocationNum"] as? Int == 0, let input = json["lastUserInput"] as? String, !input.isEmpty
                else { throw DropReason.ignoredObservation }
                fields["prompt"] = input
            }
            if name == "Stop" {
                guard json["fullyIdle"] as? Bool == true else { throw DropReason.ignoredObservation }
                if json["terminationReason"] as? String == "USER_CANCELED" { type = .turnInterrupted }
            }
            if let call = json["toolCall"] as? [String: Any] {
                fields["tool_name"] = call["name"]
                fields["tool_use_id"] = call["id"]
                if let args = call["args"] as? [String: Any] {
                    var input: [String: Any] = [:]
                    input["command"] = args["CommandLine"] ?? args["command"]
                    input["file_path"] = args["file_path"] ?? args["AbsolutePath"]
                    fields["tool_input"] = input
                }
            }
            if name == "PostToolUse", let error = json["error"] as? String, !error.isEmpty { type = .toolFailed }
        case .hermes:
            let extra = json["extra"] as? [String: Any] ?? [:]
            for key in ["session_id","cwd","tool_name","tool_input"] { fields[key] = json[key] }
            fields["prompt"] = extra["user_message"]
            fields["last_assistant_message"] = extra["assistant_response"]
            fields["tool_use_id"] = extra["tool_call_id"]
            fields["turn_id"] = extra["turn_id"]
            fields["model"] = extra["model"]
            if name == "post_tool_call", ["error","blocked","failed"].contains(extra["status"] as? String ?? "") {
                type = .toolFailed
            }
        case .paseo: throw DropReason.unknownEvent
        }
        return Self(agent: agent, name: name, type: type, fields: fields, workspaces: workspaces)
    }

    private static func paseo(_ json: [String: Any]) throws -> Self {
        let snapshot: [String: Any]
        if let message = json["type"] as? String {
            guard let payload = json["payload"] as? [String: Any],
                  message == "fetch_agent_response" || (message == "agent_update" && payload["kind"] as? String == "upsert"),
                  let agent = payload["agent"] as? [String: Any] else { throw DropReason.ignoredObservation }
            snapshot = agent
        } else { snapshot = json }
        // Native handles identify the provider session. The daemon's own id is an annotation.
        // `paseo ls --json` reports "provider/model"; only the provider part is used.
        guard let rawProvider = snapshot["provider"] as? String,
              let provider = rawProvider.split(separator: "/", maxSplits: 1).first.map(String.init),
              let agent = AgentType(rawValue: provider == "antigravity-cli" ? "antigravity" : provider), agent != .paseo,
              let id = snapshot["id"] as? String, CommonEvent.safeIdentifier(id), SecretScanner.redact(id).count == 0,
              let cwd = snapshot["cwd"] as? String else { throw DropReason.unidentified }
        var ids = Set<String>()
        // The Paseo CLI listing carries no native handle at all. Such rows become a placeholder session keyed by
        // the Paseo agent id; a hook that reports the same PASEO_AGENT_ID later merges it into the native session.
        if snapshot["persistence"] == nil && snapshot["runtimeInfo"] == nil {
            let placeholder = PaseoLink.placeholderPrefix + id
            guard CommonEvent.safeIdentifier(placeholder), let status = PaseoStatus.map(snapshot) else { throw DropReason.unidentified }
            var fields: [String: Any] = ["session_id": placeholder, "cwd": cwd, "paseo_id": id, "observed_status": status.rawValue]
            if let at = snapshot["updatedAt"] as? String { fields["observed_at"] = at }
            return Self(agent: agent, name: "AgentStatus", type: .statusObserved, fields: fields)
        }
        for key in ["persistence","runtimeInfo"] {
            guard let value = snapshot[key], !(value is NSNull) else { continue }
            guard let handle = value as? [String: Any], handle["provider"] as? String == provider else { throw DropReason.unidentified }
            if let session = handle["sessionId"], !(session is NSNull) {
                guard let session = session as? String, CommonEvent.safeIdentifier(session) else { throw DropReason.unidentified }
                ids.insert(session)
            }
        }
        guard ids.count == 1, let session = ids.first else { throw DropReason.unidentified }
        var fields: [String: Any] = ["session_id": session, "cwd": cwd, "paseo_id": id]
        guard let status = PaseoStatus.map(snapshot) else {
            return Self(agent: agent, name: "AgentSnapshot", type: .orchestratorLinked, fields: fields)
        }
        fields["observed_status"] = status.rawValue
        if let at = snapshot["updatedAt"] as? String { fields["observed_at"] = at }
        return Self(agent: agent, name: "AgentStatus", type: .statusObserved, fields: fields)
    }
}

/// Maps a Paseo agent snapshot to an observable session status.
/// Field names (`status`, `pendingPermissions`, `requiresAttention`, `updatedAt`) follow the agent snapshot
/// returned by this Mac's Paseo 0.19.x agent status tool. The daemon wire schema is not yet observed (L3 = 0).
/// Values that are not recognized become `.unknown`; a snapshot without any status field stays a link only.
public enum PaseoStatus {
    public static func map(_ snapshot: [String: Any]) -> SessionStatus? {
        let raw = (snapshot["status"] as? String)?.lowercased()
        // 목록과 승인 조회 시점이 다르더라도 종료된 세션을 승인 대기로 되돌리지 않는다.
        switch raw {
        case "error", "failed": return .error
        case "closed", "archived", "stopped", "exited", "completed": return .completed
        case "disconnected": return .disconnected
        default: break
        }
        if let pending = snapshot["pendingPermissions"] as? [Any], !pending.isEmpty { return .waitingApproval }
        switch raw {
        case "running": return .running
        case "waiting_input": return .waitingInput
        case "waiting_approval": return .waitingApproval
        case "idle":
            if let flag = snapshot["requiresAttention"] as? NSNumber,
               CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue { return .waitingInput }
            return .idle
        case nil: return nil
        default: return .unknown
        }
    }
}
