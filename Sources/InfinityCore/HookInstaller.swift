import Foundation

/// Project-scoped hook installation for Codex and Claude Code (code path only; the user triggers it).
///
/// - Codex:  `<project>/.codex/hooks.json`  (official: trusted project layer; hooks run only after review in `/hooks`)
/// - Claude: `<project>/.claude/settings.local.json` (official: project-local settings; workspace trust required)
/// Never writes user-level files (~/.codex, ~/.claude): a project at or above the home directory is refused.
/// Existing settings and hooks are preserved; only groups carrying the Infinity Notch marker are added or removed.
public struct HookInstaller {
    /// Said wherever hooks are installed: the hook files sit inside the project folder and name a path of this Mac.
    public static let commitNote = ".claude/settings.local.json 과 .codex/hooks.json 을 저장소에 커밋하지 않으려면 .gitignore를 확인하세요."

    public static let marker = "INOTCH_HOOK=infinity-notch"

    public enum Agent: String, CaseIterable, Codable, Sendable {
        case codex, claude
        public var adapter: HookAdapter { self == .codex ? .codex : .claude }
        public var relativePath: String { self == .codex ? ".codex/hooks.json" : ".claude/settings.local.json" }
        public var title: String { self == .codex ? "Codex" : "Claude Code" }
        /// What the user still has to do in the agent itself (official trust steps).
        public var trustStep: String {
            self == .codex
                ? "Codex: 이 폴더에서 Codex를 열면 \"Hooks need review\"를 묻습니다. \"Trust all and continue\"를 고르세요(나중에는 /hooks). 일부만 신뢰하면 세션 시작만 들어옵니다."
                : "Claude Code에서 이 폴더의 작업공간 신뢰를 수락해야 실행됩니다."
        }
    }

    public enum InstallError: Error, Equatable {
        case projectNotAllowed        // home directory, its ancestors, or not an absolute directory
        case unsafePath               // target escapes the project (symlink) or is not a regular file
        case unreadableSettings       // existing file is not a JSON object; nothing is written
        case changedSincePreview      // file changed between preview and apply
        case invalidHelper

        /// Plain wording for the settings dialog and the terminal.
        public var explanation: String {
            switch self {
            case .projectNotAllowed: return "프로젝트 폴더가 없거나, 홈 폴더 또는 그 상위 폴더입니다(홈에는 설치하지 않습니다. 전역 설정이 되기 때문입니다)"
            case .unsafePath: return "설정 폴더가 링크이거나 파일이 아닙니다"
            case .unreadableSettings: return "기존 설정 파일을 JSON으로 읽을 수 없어 건드리지 않았습니다"
            case .changedSincePreview: return "미리보기 후 파일이 바뀌었습니다. 다시 시도하세요"
            case .invalidHelper: return "수신기 경로가 올바르지 않습니다"
            }
        }
    }

    public struct Plan: Equatable, Sendable {
        public var agent: Agent
        public var project: String
        public var path: String
        public var existed: Bool
        public var beforeSha: String?
        public var after: Data
        public var addedEvents: [String]
        public var preservedHookGroups: Int
        public var alreadyInstalled: Bool
    }

    public struct Record: Codable, Equatable, Sendable {
        public var agent: Agent
        public var project: String
        public var path: String
        public var createdFile: Bool
        public var createdDirectory: Bool
        public var installedAt: Date
        public var afterSha: String
        public var backup: String?
    }

    /// Absolute path of the running executable (symlinks resolved). argv[0] is not used: invoked through PATH or a
    /// symlink it is relative, and resolving it against the current directory points the hook at a wrong file.
    public static func currentExecutablePath() -> String? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let path = URL(fileURLWithPath: String(cString: buffer)).standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// Hooks name this link, not the app. The app can then move or be rebuilt (and its build folder cleaned)
    /// without any hook command changing, which also keeps Codex's per-hook trust, a hash of the command, valid.
    public static func stableHelperPath(support: URL) -> String { support.appendingPathComponent("bin/inotch").path }

    /// Points the link at `helper`, replacing it in one rename. Returns the link path to put in hook commands.
    @discardableResult
    public static func refreshStableHelper(support: URL, pointingAt helper: String) throws -> String {
        guard helper.hasPrefix("/"), !helper.contains("\0") else { throw InstallError.invalidHelper }
        let fm = FileManager.default, link = stableHelperPath(support: support)
        let dir = URL(fileURLWithPath: link).deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if (try? fm.destinationOfSymbolicLink(atPath: link)) == helper { return link }
        let temp = dir.appendingPathComponent(".inotch-" + UUID().uuidString).path
        try fm.createSymbolicLink(atPath: temp, withDestinationPath: helper)
        guard rename(temp, link) == 0 else { try? fm.removeItem(atPath: temp); throw InstallError.unsafePath }
        return link
    }

    public let support: URL
    public let helper: String
    public var home: String
    public init(support: URL, helper: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) {
        self.support = support; self.helper = helper; self.home = home
    }

    /// Fails open: if the app moved, the hook exits 0 without output, so the agent is never blocked or fed text.
    public func command(for agent: Agent) throws -> String {
        guard [helper, support.path].allSatisfy({ $0.hasPrefix("/") && !$0.contains(where: { $0.isNewline || $0 == "\0" }) }) else {
            throw InstallError.invalidHelper
        }
        let inner = "h=" + shellArgument(helper) + "; [ -x \"$h\" ] || exit 0; exec /usr/bin/env " + Self.marker + " "
            + shellArgument("INOTCH_SUPPORT=" + support.path) + " \"$h\" ingest --agent " + agent.rawValue
        return "/bin/sh -c " + shellArgument(inner)
    }

    // MARK: validation

    func validatedProject(_ project: String) throws -> URL {
        let url = URL(fileURLWithPath: project).standardizedFileURL.resolvingSymlinksInPath()
        let path = url.path
        var isDir: ObjCBool = false
        guard project.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            throw InstallError.projectNotAllowed
        }
        let realHome = URL(fileURLWithPath: home).standardizedFileURL.resolvingSymlinksInPath().path
        // The home directory itself (or anything above it) would make these the user-level settings files.
        if path == "/" || realHome == path || realHome.hasPrefix(path.hasSuffix("/") ? path : path + "/") {
            throw InstallError.projectNotAllowed
        }
        return url
    }

    func target(_ agent: Agent, project: URL) throws -> URL {
        let file = project.appendingPathComponent(agent.relativePath)
        let dir = file.deletingLastPathComponent()
        var info = stat()
        for candidate in [dir, file] where lstat(candidate.path, &info) == 0 {
            let type = info.st_mode & S_IFMT
            guard candidate == dir ? type == S_IFDIR : type == S_IFREG else { throw InstallError.unsafePath }
        }
        return file
    }

    static func load(_ url: URL) throws -> (object: [String: Any], data: Data?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([:], nil) }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return ([:], data) }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw InstallError.unreadableSettings
        }
        if let hooks = object["hooks"] {
            // Every event must hold an array of groups; otherwise rewriting `hooks` could drop the user's value.
            guard let events = hooks as? [String: Any], events.values.allSatisfy({ $0 is [Any] }) else {
                throw InstallError.unreadableSettings
            }
        }
        return (object, data)
    }

    static func isOurs(_ group: Any) -> Bool {
        guard let group = group as? [String: Any], let handlers = group["hooks"] as? [[String: Any]], !handlers.isEmpty else { return false }
        return handlers.allSatisfy { ($0["command"] as? String)?.contains(marker) == true }
    }

    static func encode(_ object: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }

    // MARK: plan / apply / remove

    public func plan(_ agent: Agent, project: String) throws -> Plan {
        let root = try validatedProject(project)
        let file = try target(agent, project: root)
        let (object, data) = try Self.load(file)
        var settings = object
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        let command = try command(for: agent)
        var alreadyInstalled = true
        let preserved = hooks.values.reduce(0) { $0 + ($1 as? [Any] ?? []).filter { !Self.isOurs($0) }.count }
        for name in agent.adapter.events.keys.sorted() {
            var groups = (hooks[name] as? [Any] ?? []).filter { !Self.isOurs($0) }
            let ours: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": 1]]]
            let existingOurs = (hooks[name] as? [Any] ?? []).filter(Self.isOurs)
            if existingOurs.count != 1 || ((existingOurs.first as? [String: Any])?["hooks"] as? [[String: Any]])?.first?["command"] as? String != command {
                alreadyInstalled = false
            }
            groups.append(ours)
            hooks[name] = groups
        }
        settings["hooks"] = hooks
        return Plan(agent: agent, project: root.path, path: file.path, existed: data != nil, beforeSha: data.map(Hashing.sha256Hex),
                    after: try Self.encode(settings), addedEvents: agent.adapter.events.keys.sorted(),
                    preservedHookGroups: preserved, alreadyInstalled: alreadyInstalled)
    }

    /// Applies a plan only if the file is still exactly what the preview saw. Backs up the previous bytes.
    @discardableResult
    public func apply(_ plan: Plan, now: Date = Date()) throws -> Record {
        let root = try validatedProject(plan.project)
        let file = try target(plan.agent, project: root)
        guard file.path == plan.path else { throw InstallError.unsafePath }
        let current = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        guard current.map(Hashing.sha256Hex) == plan.beforeSha else { throw InstallError.changedSincePreview }
        let dir = file.deletingLastPathComponent()
        let createdDirectory = !FileManager.default.fileExists(atPath: dir.path)
        var backup: String?
        if let current {
            let stamp = String(Int(now.timeIntervalSince1970 * 1000))
            let backups = support.appendingPathComponent("hook-backups/\(stamp)")
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let copy = backups.appendingPathComponent(plan.agent.rawValue + "-" + file.lastPathComponent)
            try AtomicFile.write(current, to: copy, permissions: 0o600)
            backup = copy.path
        }
        if createdDirectory { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false) }
        let permissions = (try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
        try AtomicFile.write(plan.after, to: file, permissions: permissions)
        var records = try loadRecords().filter { !($0.agent == plan.agent && $0.path == file.path) }
        let previous = try loadRecords().first { $0.agent == plan.agent && $0.path == file.path }
        let record = Record(agent: plan.agent, project: root.path, path: file.path,
                            createdFile: previous?.createdFile ?? (current == nil), createdDirectory: previous?.createdDirectory ?? createdDirectory,
                            installedAt: now, afterSha: Hashing.sha256Hex(plan.after), backup: backup ?? previous?.backup)
        records.append(record)
        try saveRecords(records)
        return record
    }

    /// Removes only marker groups. Deletes the file (and the directory) only if the installer created them and
    /// nothing else remains. User edits made after installation are kept.
    public func remove(_ agent: Agent, project: String) throws {
        let root = try validatedProject(project)
        let file = try target(agent, project: root)
        let record = try loadRecords().first { $0.agent == agent && $0.path == file.path }
        if FileManager.default.fileExists(atPath: file.path) {
            var (settings, _) = try Self.load(file)
            if var hooks = settings["hooks"] as? [String: Any] {
                for (name, value) in hooks {
                    let kept = (value as? [Any] ?? []).filter { !Self.isOurs($0) }
                    hooks[name] = kept.isEmpty ? nil : kept
                }
                settings["hooks"] = hooks.isEmpty ? nil : hooks
            }
            if settings.isEmpty, record?.createdFile == true {
                try FileManager.default.removeItem(at: file)
                let dir = file.deletingLastPathComponent()
                if record?.createdDirectory == true, (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.isEmpty == true {
                    try FileManager.default.removeItem(at: dir)
                }
            } else {
                let permissions = (try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
                try AtomicFile.write(try Self.encode(settings), to: file, permissions: permissions)
            }
        }
        try saveRecords(try loadRecords().filter { !($0.agent == agent && $0.path == file.path) })
    }

    /// True when the project's settings file for this agent exists but cannot be read as settings, so nobody can say
    /// whether it holds our hooks (the agent cannot read it either).
    public func unreadable(_ agent: Agent, project: String) -> Bool {
        guard let root = try? validatedProject(project), let file = try? target(agent, project: root),
              FileManager.default.fileExists(atPath: file.path) else { return false }
        return (try? Self.load(file)) == nil
    }

    /// Whether the project file currently holds Infinity Notch groups (read-only).
    public func installed(_ agent: Agent, project: String) -> Bool {
        guard let root = try? validatedProject(project), let file = try? target(agent, project: root),
              let loaded = try? Self.load(file), let hooks = loaded.object["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { ($0 as? [Any] ?? []).contains(where: Self.isOurs) }
    }

    // MARK: records (Support/hook-installs.json, 0600)

    var recordsURL: URL { support.appendingPathComponent("hook-installs.json") }

    public func loadRecords() throws -> [Record] {
        guard FileManager.default.fileExists(atPath: recordsURL.path) else { return [] }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([Record].self, from: Data(contentsOf: recordsURL))
    }

    func saveRecords(_ records: [Record]) throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AtomicFile.write(try encoder.encode(records), to: recordsURL, permissions: 0o600)
    }
}
