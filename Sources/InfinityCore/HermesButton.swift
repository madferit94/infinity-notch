import Foundation
import Darwin

/// A click authorizes one selection. Pairing, viewing the selection and running
/// Quick Snap never create a process. All I/O here belongs off the main queue.
public enum HermesButton {
    public enum Failure: Error { case unpaired, invalidLink, changed, unavailable, uncertain, notStarted, cancelled }

    public final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        public init() {}
        public func cancel() { lock.withLock { stopped = true } }
        var requested: Bool { lock.withLock { stopped } }
    }

    public struct Selection: Equatable, Sendable {
        public let root, project, snapshot, task: String
        public let decisions: [String]
        public let watch: PaseoReceipt.Watch

        public init?(page: ContextResult, root: String, task: String, decisions: [String]) {
            let ordered = decisions.sorted()
            guard let snapshot = page.snapshot,
                  let watch = BrainMCP.paseoReceiptWatch(page, root: root, task: task, decisions: ordered)
            else { return nil }
            self.root = root
            self.project = page.project
            self.snapshot = snapshot
            self.task = task
            self.decisions = ordered
            self.watch = watch
        }
    }

    /// The project-local registration is made by hermes_handoff.py --connect-app.
    /// Never look for executables, settings, or a shell command in the task itself.
    public struct Link: Decodable, Equatable, Sendable {
        let version: Int
        let project, root, support, brain, python, node, hermesRoot, scripts: String
        let hashes: [String: String]
        /// Hermes installs that keep their packages outside the interpreter (no
        /// venv/bin/python) record that folder at pairing time. Absent otherwise.
        let site: String?
        public let model: String
        public let port: Int

        /// The only command the button ever runs. Nothing here comes from the task text.
        var arguments: [String] {
            ["-I", "-B", "-X", "utf8", scripts + "/hermes_handoff.py", hermesRoot]
                + (site.map { ["--site", $0] } ?? [])
                + ["--model", model, "--port", String(port), "--from-notch", "--dispatch"]
        }

        /// The pairing script records the folder as the shell resolves it (/private/tmp/x),
        /// the app as Foundation does (/tmp/x). Both must be the one registered folder.
        static func sameFolder(_ a: String, _ b: String) -> Bool {
            guard a.hasPrefix("/"), b.hasPrefix("/") else { return false }
            func real(_ path: String) -> String? {
                guard let resolved = realpath(path, nil) else { return nil }
                defer { free(resolved) }
                return String(cString: resolved)
            }
            if a == b { return true }
            guard let left = real(a), let right = real(b) else { return false }
            return left == right
        }

        static let files = ["hermes_handoff.py", "paseo-handoff.mjs", "handoff/dispatch.mjs", "handoff/receiver.mjs"]

        public static func load(paths: RuntimePaths, root: String) throws -> Self {
            let project = ProjectIdentity.projectId(root: root)
            let dir = paths.support.appendingPathComponent("hermes-buttons-v1")
            let file = dir.appendingPathComponent(project + ".json")
            var info = stat()
            guard lstat(dir.path, &info) == 0 else { throw Failure.unpaired }
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0
            else { throw Failure.invalidLink }
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw errno == ENOENT ? Failure.unpaired : Failure.invalidLink }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                  info.st_mode & 0o077 == 0, info.st_nlink == 1, (1...32768).contains(info.st_size),
                  let data = try handle.read(upToCount: 32769), data.count == Int(info.st_size),
                  let link = try? JSONDecoder().decode(Self.self, from: data),
                  link.version == 1, link.project == project, Self.sameFolder(link.root, root),
                  link.support == paths.support.path, link.brain == paths.brain.path,
                  (1...65535).contains(link.port),
                  link.model.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}$"#, options: .regularExpression)
                      == (link.model.startIndex..<link.model.endIndex),
                  [link.python, link.node, link.hermesRoot, link.scripts].allSatisfy({
                      $0.hasPrefix("/") && $0.rangeOfCharacter(from: .controlCharacters) == nil
                  }), !link.node.contains(":"),
                  URL(fileURLWithPath: link.node).lastPathComponent == "node",
                  URL(fileURLWithPath: link.python).lastPathComponent.hasPrefix("python"),
                  FileManager.default.isExecutableFile(atPath: link.python),
                  FileManager.default.isExecutableFile(atPath: link.node),
                  FileManager.default.fileExists(atPath: link.hermesRoot + "/tools/mcp/manager.py"),
                  link.site.map({ site in
                      var isDir: ObjCBool = false
                      return site.hasPrefix("/") && site.rangeOfCharacter(from: .controlCharacters) == nil
                          && URL(fileURLWithPath: site).lastPathComponent == "site-packages"
                          && FileManager.default.fileExists(atPath: site, isDirectory: &isDir) && isDir.boolValue
                  }) ?? true,
                  Set(link.hashes.keys) == Set(files) else { throw Failure.invalidLink }
            for name in files {
                let url = URL(fileURLWithPath: link.scripts).appendingPathComponent(name)
                guard url.resolvingSymlinksInPath().path == url.path,
                      lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_size > 0, info.st_size <= 1_048_576,
                      let raw = try? Data(contentsOf: url), Hashing.sha256Hex(raw) == link.hashes[name]
                else { throw Failure.changed }
            }
            return link
        }
    }

    public enum AgentState: String, Decodable, Sendable {
        case initializing, running, idle, closed, error, unknown, unavailable
        case approvalRequired = "approval_required"
    }

    public struct Report: Sendable {
        public let receipt: PaseoReceipt
        public let agent: AgentState?
        public let duplicate: Bool
    }

    struct Response: Decodable {
        let mode, reference, session_title: String
        let selection_matches, duplicate: Bool
        let agent_state: AgentState?
    }

    struct Invocation {
        let executable, cwd: String
        let args: [String]
        let environment: [String: String]
        let input: Data
    }

    /// Revalidate on click and independently in the receiver. An existing
    /// receipt, even one whose fate is unclear, prevents a second launch.
    public static func send(_ selection: Selection, paired link: Link, paths: RuntimePaths,
                            password: String = "", cancellation: Cancellation = Cancellation()) throws -> Report {
        try send(selection, paired: link, paths: paths, password: password) {
            try execute($0, cancellation: cancellation)
        }
    }

    static func send(_ selected: Selection, paired link: Link, paths: RuntimePaths, password: String,
                     run: (Invocation) throws -> Data) throws -> Report {
        guard try Link.load(paths: paths, root: selected.root) == link else { throw Failure.changed }
        let prompt = try BrainMCP.handoffPrompt(paths: paths, cwd: selected.root, project: selected.project,
                                               snapshot: selected.snapshot, task: selected.task,
                                               decisions: selected.decisions, viaPaseo: true)
        guard prompt.utf8.count <= 8192, password.utf8.count <= 4096, !password.utf8.contains(0) else {
            throw Failure.unavailable
        }
        func read() throws -> PaseoReceipt? {
            let policy = try Policy.current(at: paths.policy)
            guard !policy.paused, let scope = policy.project(containing: selected.root),
                  scope.root == selected.root, scope.canEnablePaseoHandoff, scope.paseoHandoffAllowed == true
            else { throw Failure.changed }
            return selected.watch.read(paths: paths, policy: policy)
        }
        if let stored = try read() { return Report(receipt: stored, agent: nil, duplicate: true) }
        let nodeBin = URL(fileURLWithPath: link.node).deletingLastPathComponent().path
        var environment = ["INOTCH_SUPPORT": link.support, "INOTCH_BRAIN": link.brain,
                           "PATH": nodeBin + ":/usr/bin:/bin:/usr/sbin:/sbin",
                           "HOME": FileManager.default.homeDirectoryForCurrentUser.path]
        if !password.isEmpty { environment["INOTCH_PASEO_PASSWORD"] = password }
        let data = try run(Invocation(executable: link.python, cwd: link.root, args: link.arguments,
                                      environment: environment, input: Data(prompt.utf8)))
        // The local receipt is authoritative. Neither stdout nor a process exit
        // code is enough to claim the selected task reached the worker.
        guard let stored = try read() else {
            if let reply = try? JSONDecoder().decode([String: String].self, from: data),
               reply.count == 2, reply["mode"] == "not_started",
               ["paseo_unavailable", "codex_unavailable"].contains(reply["reason"] ?? "") {
                throw Failure.notStarted
            }
            throw Failure.uncertain
        }
        guard let reply = try? JSONDecoder().decode(Response.self, from: data), reply.mode == "dispatch",
              reply.reference == selected.watch.reference, reply.session_title == stored.sessionTitle,
              reply.selection_matches == stored.matchesSelection else {
            return Report(receipt: stored, agent: nil, duplicate: false)
        }
        return Report(receipt: stored, agent: stored.matchesSelection ? reply.agent_state : nil,
                      duplicate: reply.duplicate)
    }

    /// No shell, user clipboard, inherited profile, file output or raw stderr in the UI.
    /// The trusted runner consumes a small stdin and emits a single receipt as JSON.
    static func execute(_ request: Invocation, timeout: TimeInterval = 150,
                        cancellation: Cancellation = Cancellation()) throws -> Data {
        guard !cancellation.requested else { throw Failure.cancelled }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: request.executable)
        process.currentDirectoryURL = URL(fileURLWithPath: request.cwd, isDirectory: true)
        process.arguments = request.args
        process.environment = request.environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let fd = output.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.unavailable }
        try input.fileHandleForWriting.write(contentsOf: request.input)
        try input.fileHandleForWriting.close()
        do { try process.run() } catch { throw Failure.unavailable }
        // Foundation starts a separate process group on macOS. Check ownership
        // before signalling a group. Never target the app's or the daemon's group.
        let pid = process.processIdentifier
        let ownsGroup = pid > 1 && getpgid(pid) == pid && pid != getpgrp()
        func stop() {
            if ownsGroup {
                kill(-pid, SIGTERM)
                for _ in 0..<15 {
                    if kill(-pid, 0) != 0 { return }
                    Thread.sleep(forTimeInterval: 0.02)
                }
                kill(-pid, SIGKILL)
            } else if process.isRunning {
                process.terminate()
                Thread.sleep(forTimeInterval: 0.2)
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            if cancellation.requested { stop(); throw Failure.cancelled }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                stop()
                throw Failure.uncertain
            }
            // Read once more after observing exit, including when the process
            // wrote its reply between our last nonblocking read and exiting.
            let exited = !process.isRunning
            let length = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if length > 0 {
                guard result.count + length <= 16384 else {
                    stop()
                    throw Failure.uncertain
                }
                result.append(contentsOf: buffer.prefix(length))
            } else {
                if length < 0 && errno == EINTR { continue }
                if length < 0 && errno != EAGAIN {
                    stop()
                    throw Failure.uncertain
                }
                if exited { break }
                Thread.sleep(forTimeInterval: 0.04)
            }
        }
        return result
    }
}
