import Foundation

/// Copies one project's knowledge out of the Brain into a new folder (USER_BRIEF §18 "데이터 내보내기").
/// Read-only for the Brain and the ledger. Only this project's files are copied: its wiki page, the user's notes,
/// preserved edit archives, handoffs, every snapshot generation and the raw event files those generations published.
/// Note: each generation holds the index/log as they were at that snap, which name other projects (slug and path).
public enum ProjectExport {
    public enum ExportError: Error, Equatable { case unknownProject, nothingToExport, badDestination, destinationExists }

    public struct Result: Equatable, Sendable {
        public var folder: URL
        public var files: Int
        public var bytes: Int
        public var snapshots: Int
        /// Brain-relative paths that were expected but missing or not regular files.
        public var skipped: [String]
    }

    struct Listing: Codable {
        struct File: Codable { var path: String; var sha256: String; var bytes: Int }
        var projectId: String
        var projectRoot: String
        var slug: String
        var exportedAt: String
        var snapshots: [String]
        var containsMock: Bool
        var files: [File]
        var skipped: [String]
    }

    public static func export(store: Store, brain: URL, projectId: String, to parent: URL, now: Date = Date()) throws -> Result {
        guard let project = try store.project(projectId) else { throw ExportError.unknownProject }
        let snaps = try store.locked {
            try store.db.query("SELECT snap_id, gen_dir, manifest_sha FROM snapshots WHERE project_id=? ORDER BY created_at", [.text(projectId)])
        }
        guard let slug = project.slug, !snaps.isEmpty else { throw ExportError.nothingToExport }
        let fm = FileManager.default
        let brainPath = brain.standardizedFileURL.resolvingSymlinksInPath().path
        let parentPath = parent.standardizedFileURL.resolvingSymlinksInPath().path
        var isDir: ObjCBool = false
        // Never export into the Brain itself (the copy would be mistaken for app-owned files).
        guard parentPath.hasPrefix("/"), fm.fileExists(atPath: parentPath, isDirectory: &isDir), isDir.boolValue,
              parentPath != brainPath, !parentPath.hasPrefix(brainPath + "/") else { throw ExportError.badDestination }
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"; stamp.locale = Locale(identifier: "en_US_POSIX")
        let folder = URL(fileURLWithPath: parentPath).appendingPathComponent("InfinityNotch-\(slug)-\(stamp.string(from: now))")
        guard !fm.fileExists(atPath: folder.path) else { throw ExportError.destinationExists }

        // Collect Brain-relative paths first; nothing is created if the project has no readable file.
        var relatives: [String] = []
        var skipped: [String] = []
        func regular(_ rel: String) -> Bool {
            var info = stat()
            return lstat(brain.appendingPathComponent(rel).path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }
        func add(_ rel: String, required: Bool = true) {
            if regular(rel) { relatives.append(rel) } else if required { skipped.append(rel) }
        }
        func addTree(_ rel: String) {
            guard let walker = fm.enumerator(atPath: brain.appendingPathComponent(rel).path) else { return }
            for case let item as String in walker { add(rel + "/" + item, required: false) }
        }
        add("wiki/projects/\(slug).md")
        add("wiki/projects/\(slug).notes.md", required: false)
        for name in (try? fm.contentsOfDirectory(atPath: brain.appendingPathComponent("wiki/projects").path)) ?? []
        where name.hasPrefix(slug + ".edited-") { add("wiki/projects/" + name, required: false) }
        addTree("handoffs/\(slug)")
        var containsMock = false
        let reader = SnapCoordinator(store: store, brain: brain)
        var expected: [String: String] = [:]
        for snap in snaps {
            guard let gen = snap.str("gen_dir"), CommonEvent.safeIdentifier(gen) else { throw CocoaError(.fileReadCorruptFile) }
            let genRel = "snapshots/" + gen
            let meta = genRel + "/manifest.json"
            guard regular(meta) else { skipped.append(genRel); continue }
            let manifest = try reader.verifiedManifest(at: brain.appendingPathComponent(meta), row: snap, project: projectId)
            relatives.append(meta)
            expected[meta] = snap.str("manifest_sha")
            // 다른 프로젝트의 이름이 포함된 이전 형식도 검증한 원본 그대로 내보낸다.
            for file in manifest.files {
                let rel = genRel + "/" + file.gen
                guard SnapCoordinator.safeRelative(rel), regular(rel),
                      Publisher.sha(brain.appendingPathComponent(rel)) == file.sha else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                relatives.append(rel)
                expected[rel] = file.sha
                if let target = file.target, target.hasPrefix("raw/"), SnapCoordinator.safeRelative(target) { add(target) }
            }
        }
        containsMock = try store.locked {
            try !store.db.query("SELECT 1 FROM events WHERE project_id=? AND origin='dev_mock' LIMIT 1", [.text(projectId)]).isEmpty
        }
        relatives = Array(Set(relatives)).sorted()
        guard !relatives.isEmpty else { throw ExportError.nothingToExport }

        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var listed: [Listing.File] = []
        var total = 0
        for rel in relatives {
            let data = try Data(contentsOf: brain.appendingPathComponent(rel))
            if let sha = expected[rel], Hashing.sha256Hex(data) != sha { throw CocoaError(.fileReadCorruptFile) }
            let target = folder.appendingPathComponent(rel)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AtomicFile.write(data, to: target, permissions: 0o600)
            listed.append(.init(path: rel, sha256: Hashing.sha256Hex(data), bytes: data.count))
            total += data.count
        }
        let listing = Listing(projectId: projectId, projectRoot: project.root, slug: slug, exportedAt: ISOTime.string(now),
                              snapshots: snaps.compactMap { $0.str("snap_id") }, containsMock: containsMock,
                              files: listed, skipped: skipped.sorted())
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try AtomicFile.write(try encoder.encode(listing), to: folder.appendingPathComponent("export.json"), permissions: 0o600)
        let note = """
        Infinity Notch 내보내기 · \(slug)
        이 폴더는 한 프로젝트의 지식 사본입니다. 원본(Brain)은 바뀌지 않았습니다.
        - wiki/projects/\(slug).md: 프로젝트 위키 (같은 이름의 .notes.md는 사용자가 쓴 메모)
        - handoffs/, snapshots/, raw/: 인계 문서, 스냅 세대, 스냅 당시의 원본 이벤트(마스킹됨)
        - export.json: 파일 목록과 SHA-256
        각 스냅 세대의 index.md(이전 버전이 만든 세대는 log.md도)에는 당시의 다른 프로젝트 이름과 경로가 들어 있을 수 있습니다.
        \(containsMock ? "개발용 예시(MOCK) 이벤트가 포함되어 있습니다.\n" : "")
        """
        try AtomicFile.write(Data(note.utf8), to: folder.appendingPathComponent("README.txt"), permissions: 0o600)
        return Result(folder: folder, files: listed.count, bytes: total, snapshots: snaps.count, skipped: skipped.sorted())
    }
}
