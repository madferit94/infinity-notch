import Foundation

/// An editing tool can put the entire diff in the same field a shell uses for its command.
enum EditCapture {
    static let tools: Set<String> = ["apply_patch", "Edit", "Write", "MultiEdit"]
    static func excludesCommand(tool: String?, command: String) -> Bool {
        tools.contains(tool ?? "") || command.contains("*** Begin Patch")
    }

    static func paths(in patch: String) -> [String] {
        let lines = patch.split(whereSeparator: \.isNewline)
        guard lines.first == "*** Begin Patch", lines.last == "*** End Patch" else { return [] }
        let headers = ["*** Add File: ", "*** Update File: ", "*** Delete File: ", "*** Move to: "]
        var paths: [String] = [], seen = Set<String>()
        var bytes = 0
        for line in lines {
            guard let header = headers.first(where: { line.hasPrefix($0) }) else { continue }
            let path = String(line.dropFirst(header.count))
            guard !path.isEmpty, path.utf8.count <= 4096,
                  path.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
            let safe = SecretScanner.isSensitivePath(path) ? "«sensitive_path»" : SecretScanner.redact(path).text
            guard seen.insert(safe).inserted else { continue }
            bytes += safe.utf8.count + 1
            if bytes > IngestGate.maxTextBytes { break }
            paths.append(safe)
        }
        return paths
    }

    /// Also used on pending records created by older versions.
    static func sanitized(_ original: CommonEvent) -> CommonEvent {
        guard let command = original.payload["command"],
              excludesCommand(tool: original.payload["tool_name"], command: command) else { return original }
        var event = original
        event.payload.removeValue(forKey: "command")
        event.payload.removeValue(forKey: "command_length")
        if event.payload["files"] == nil, tools.contains(event.payload["tool_name"] ?? "") {
            let files = paths(in: command)
            if !files.isEmpty { event.payload["files"] = files.joined(separator: "\n") }
        }
        return event
    }
}
