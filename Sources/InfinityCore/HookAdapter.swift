import Foundation

/// Project-scoped configuration preview only. Never reads agent settings or installs a hook.
public enum HookAdapter: String, CaseIterable {
    case codex, claude, antigravity, hermes

    public var events: [String: EventType] {
        switch self {
        case .antigravity:
            return ["SessionStart": .sessionStarted, "PreInvocation": .promptSubmitted,
                    "PreToolUse": .toolStarted, "PostToolUse": .toolCompleted, "Stop": .turnStopped]
        case .hermes:
            return ["on_session_start": .sessionStarted, "pre_llm_call": .promptSubmitted,
                    "on_tool_start": .toolStarted, "post_tool_call": .toolCompleted, "post_llm_call": .turnStopped]
        case .codex, .claude: break
        }
        var map: [String: EventType] = [
            "SessionStart": .sessionStarted, "SessionEnd": .sessionEnded, "UserPromptSubmit": .promptSubmitted,
            "PreToolUse": .toolStarted, "PostToolUse": .toolCompleted, "PermissionRequest": .approvalRequested,
            "Stop": .turnStopped, "PreCompact": .compactStarted, "PostCompact": .compactCompleted,
            "SubagentStart": .subagentStarted, "SubagentStop": .subagentStopped
        ]
        if self == .codex { map["Interrupt"] = .turnInterrupted }
        else { map["PostToolUseFailure"] = .toolFailed }
        return map
    }

    public func template(helper: String, support: String) throws -> Data {
        guard [helper, support].allSatisfy({ $0.hasPrefix("/") && !$0.contains(where: { $0.isNewline || $0 == "\0" }) }) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let command = "/usr/bin/env " + shellArgument("INOTCH_SUPPORT=" + support) + " " + shellArgument(helper) + " ingest --agent " + rawValue
        if self == .antigravity {
            var subscriptions: [String: Any] = [:]
            for name in events.keys {
                let tool = name == "PreToolUse" || name == "PostToolUse"
                // A neutral result leaves subsequent hooks and native permission rules in charge.
                let reply = name == "PreToolUse" ? #"{"decision":"allow"}"# : name == "Stop" ? #"{"decision":"stop"}"# : "{}"
                let script = command + "; printf '%s' " + shellArgument(reply)
                let handler: [String: Any] = ["type": "command", "command": "/bin/sh -c " + shellArgument(script), "timeout": 1]
                subscriptions[name] = tool ? [["matcher": "*", "hooks": [handler]]] : [handler]
            }
            return try JSONSerialization.data(withJSONObject: ["infinity-notch": subscriptions], options: [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        }
        if self == .hermes {
            // JSON is also a YAML mapping. Hermes runs this command via shlex.split.
            let handler: [String: Any] = ["command": command, "timeout": 1]
            return try JSONSerialization.data(withJSONObject: ["hooks": events.mapValues { _ in [handler] }], options: [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        }
        let group: [[String: Any]] = [["hooks": [["type": "command", "command": command, "timeout": 1]]]]
        return try JSONSerialization.data(withJSONObject: ["hooks": events.mapValues { _ in group }], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

func shellArgument(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
