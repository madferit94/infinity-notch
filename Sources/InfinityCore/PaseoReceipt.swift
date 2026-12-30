import Foundation
import Darwin

/// A local receipt records how far the handoff got. It is never evidence of task completion.
public struct PaseoReceipt: Equatable, Sendable {
    public enum Phase: String, Sendable { case reserved, uncertain, created, read, acknowledged }
    public let phase: Phase
    public let sessionTitle: String
    public let matchesSelection: Bool

    /// Values are derived from one permitted, verified page. Keep only hashes and the
    /// project scope for polling, never the text of a task, a decision or a conversation.
    public struct Watch: Equatable, Sendable {
        let root, project, reference, selectionHash: String

        // JSON.stringify in scripts/handoff/dispatch.mjs. All selection fields have
        // already passed the key grammar in BrainMCP. Protocol vectors are in CoreTests.
        init(root: String, project: String, snapshot: String, task: String, decisions: [String],
             taskID: String, source: String) throws {
            self.root = root
            self.project = project
            self.reference = try Self.hash(["notch-dispatch-1", root, project, taskID, source])
            let keys = String(decoding: try Self.json(decisions), as: UTF8.self)
            let canonical = #"{"project":"\#(project)","snapshot":"\#(snapshot)","task_key":"\#(task)","decision_keys":\#(keys)}"#
            self.selectionHash = Hashing.sha256Hex(canonical)
        }

        static func json(_ fields: [String]) throws -> Data {
            try JSONSerialization.data(withJSONObject: fields, options: [.withoutEscapingSlashes])
        }

        static func hash(_ fields: [String]) throws -> String {
            Hashing.sha256Hex(try json(fields))
        }

        /// Run on the storage queue. The app also discards this result if *any*
        /// part of the policy or displayed selection changed during the read.
        public func read(paths: RuntimePaths, policy: Policy) -> PaseoReceipt? {
            guard !policy.paused, let scope = policy.project(containing: root), scope.root == root,
                  scope.canEnablePaseoHandoff, scope.paseoHandoffAllowed == true,
                  ProjectIdentity.projectId(root: root) == project,
                  let folder = try? Self.hash([root, paths.brain.path, project]) else { return nil }
            func privateDirectory(_ url: URL) -> Bool {
                var info = stat()
                return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR &&
                    info.st_uid == getuid() && info.st_mode & 0o077 == 0
            }
            var dir = paths.support
            for component in ["paseo-handoffs-v1", folder, reference] {
                dir.appendPathComponent(component)
                guard privateDirectory(dir) else { return nil }
            }
            func marked(_ name: String) -> Bool { privateDirectory(dir.appendingPathComponent(name)) }
            let progress: [Phase] = [.acknowledged, .read, .created, .uncertain]
            let phase = progress.first { marked($0.rawValue) } ?? .reserved
            return PaseoReceipt(phase: phase, sessionTitle: "Notch " + String(reference.prefix(12)),
                                matchesSelection: marked(selectionHash))
        }
    }
}
