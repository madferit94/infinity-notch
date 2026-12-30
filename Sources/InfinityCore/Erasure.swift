import Foundation

/// What erasing one project would remove. Read-only: computing it changes nothing.
public struct ErasePlan: Equatable, Sendable {
    public var projectId: String
    public var root: String
    public var slug: String?
    public var sessions = 0
    public var events = 0
    /// Records received but not in any snapshot yet. They are erased as well.
    public var unsnapped = 0
    public var snapshots = 0
    public var decisions = 0
    public var todos = 0
    /// Brain-relative paths that exist now and will be moved out (single files and whole folders).
    public var paths: [String] = []
    public var files = 0
    public var bytes = 0
    /// The user's own notes page holds more than the line the app wrote when it created the file.
    public var notesWritten = false
    /// Past snapshot generations of other projects whose copy of the index names this project. Not rewritten.
    public var mentionedIn = 0

    public var isEmpty: Bool { sessions == 0 && events == 0 && snapshots == 0 && paths.isEmpty }
}

public struct EraseResult: Equatable, Sendable {
    public var plan: ErasePlan
    /// Where the gathered files ended up (the Trash). Nil when there were none, or when `keptAt` is set.
    public var movedTo: URL?
    /// The files were gathered but could not be handed over; they wait in this folder inside the Brain.
    public var keptAt: URL?
    /// Paths that could not be moved out or rewritten.
    public var leftovers: [String] = []
    /// index.md / log.md that the user took over earlier ("keep my file"). Left exactly as they are.
    public var pagesLeftToUser: [String] = []
    /// index.md / log.md had been edited by hand. The page was replaced, and the edited text waits at these
    /// Brain-relative paths for seven days, like any page a snap replaces.
    public var editsKept: [String] = []
    /// Finished at a later start, after an interruption: the counts come from the ledger's note of the erase.
    public var resumed = false
}

/// A project the ledger holds records for, and how much.
public struct RecordedProject: Equatable, Sendable {
    public var projectId: String
    public var root: String
    public var snapshots: Int
    public var events: Int
    public init(projectId: String, root: String, snapshots: Int, events: Int) {
        self.projectId = projectId; self.root = root; self.snapshots = snapshots; self.events = events
    }
}

public extension ErasePlan {
    /// What will go, in the words shown before anything is erased (the app's confirmation, `inotch erase`).
    var lines: [String] {
        var out = ["스냅 \(snapshots)개 · 기록 \(events)건" + (unsnapped > 0 ? "(스냅하지 않은 \(unsnapped)건 포함)" : "")
                   + " · 세션 \(sessions)개 · 결정 \(decisions)개 · 남은 작업 \(todos)개"]
        if files > 0 {
            let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            out.append("파일 \(files)개(\(size))를 휴지통으로 옮깁니다: 위키 문서, 인계 문서, 스냅 세대, 원본 기록"
                       + (notesWritten ? ", 직접 쓴 메모" : ""))
        } else {
            out.append("옮길 파일은 없습니다(스냅한 적이 없습니다). 받아 둔 기록만 지웁니다.")
        }
        out.append("되돌릴 수 없습니다. 파일은 휴지통을 비우기 전까지 남지만, 앱으로 다시 불러올 수는 없습니다.")
        out.append("연결(허용·훅)은 그대로입니다. 에이전트를 쓰면 새 기록이 다시 쌓입니다.")
        if mentionedIn > 0 {
            out.append("다른 프로젝트의 지난 스냅 \(mentionedIn)개에 들어 있는 색인 사본에는 이 프로젝트의 이름과 경로가 남습니다(내용은 남지 않습니다).")
        }
        return out
    }
}

public extension EraseResult {
    /// One line for the panel and the terminal after the erase.
    var summary: String {
        var s = (resumed ? "중단됐던 기록 지우기를 마쳤습니다" : "기록을 지웠습니다") + " · 스냅 \(plan.snapshots)개 · 기록 \(plan.events)건"
        if let movedTo {
            s += " · " + (plan.files > 0 ? "파일 \(plan.files)개는" : "파일은")
                + " 휴지통에 있습니다(\(movedTo.lastPathComponent.precomposedStringWithCanonicalMapping))"
        }
        if let keptAt { s += " · 파일을 휴지통으로 옮기지 못해 \(keptAt.path.precomposedStringWithCanonicalMapping) 에 두었습니다. 직접 지우세요" }
        if !leftovers.isEmpty { s += " · 옮기거나 고치지 못한 항목 \(leftovers.count)개: " + leftovers.joined(separator: ", ") }
        if !pagesLeftToUser.isEmpty { s += " · 직접 관리하는 \(pagesLeftToUser.joined(separator: ", "))는 고치지 않았습니다" }
        if !editsKept.isEmpty { s += " · 손으로 고친 색인·로그의 이전 내용은 7일 동안 \(editsKept.joined(separator: ", ")) 에 둡니다" }
        return s
    }
}

public enum EraseError: Error, Equatable {
    case unknownProject
    /// 다른 프로젝트의 공개가 끝나야 한다. 권한이 적용되는 앱에서는 그 경로를 반환하지 않는다.
    case waiting(String?)
}

/// Removing one project's knowledge from the Brain (USER_BRIEF §18 "삭제 기능").
///
/// Order: the ledger first, in one transaction, and only then the files. From that commit on no reader finds the
/// project, and nothing in the ledger points at a file that is about to move. What is left to do — move the files
/// out, rewrite the index and the log — is written down in the same transaction and finished at the next start if
/// the process dies in between (`finishErasures`, called by `recover`).
///
/// Files are not unlinked here. They are gathered in one folder and handed to `disposeErased`; the app moves that
/// folder to the Trash, so a mistake can still be looked at until the Trash is emptied.
///
/// What stays, on purpose: the project's permission and hooks (it is still connected, so new records arrive
/// again), and the past snapshot generations of *other* projects, whose copies of the index and the log name this
/// project (its folder name and path, nothing else). `ErasePlan.mentionedIn` counts them.
public extension SnapCoordinator {
    func erasePlan(projectId: String) throws -> ErasePlan {
        try store.locked { try plan(projectId) }
    }

    func erase(projectId: String) throws -> EraseResult {
        lock.lock(); defer { lock.unlock() }
        return try store.locked {
            // The index and the log have one pending publication each. A generation of another project that is
            // still waiting was rendered before this erase and would publish the old list afterwards.
            for row in try store.db.query("""
                SELECT n.snap_id, p.root_path FROM snapshots n JOIN projects p ON p.project_id=n.project_id
                WHERE n.status IN ('committed','needs_attention') AND n.project_id != ? ORDER BY n.rowid
                """, [.text(projectId)]) {
                guard let pending = row.str("snap_id"), let root = row.str("root_path") else { throw CocoaError(.fileReadCorruptFile) }
                let status: SnapStatus?
                do { status = try publishAndVerify(snapId: pending).status }
                catch ContextError.denied {
                    // 권한 때문에 보류된 세대는 공용 문서에 들어가지 않으며 공개될 때 스스로 다시 추가한다.
                    // 이 프로젝트의 삭제를 그 권한이 돌아올 때까지 묶어 두지 않는다.
                    continue
                } catch { status = nil }
                if status != .verified {
                    throw EraseError.waiting(publicationPolicyReader == nil ? root : nil)
                }
            }
            let plan = try self.plan(projectId)
            let at = now()
            let eraseId = "e_" + String(Hashing.sha256Hex(projectId + "|" + ISOTime.string(at)).prefix(16))
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyyMMdd-HHmmss"; stamp.locale = Locale(identifier: "en_US_POSIX")
            let staging = "InfinityNotch-지운기록-\(plan.slug ?? projectId)-\(stamp.string(from: at))"
            let project: [SQLValue] = [.text(projectId)]
            let snaps = "(SELECT snap_id FROM snapshots WHERE project_id=?)"
            let shared = "('wiki/index.md','wiki/log.md')"
            try store.db.transaction {
                try store.db.run("DELETE FROM event_stones WHERE seq IN (SELECT seq FROM events WHERE project_id=?)", project)
                try store.db.run("DELETE FROM item_sources WHERE item_id IN (SELECT item_id FROM knowledge_items WHERE project_id=?)", project)
                try store.db.run("DELETE FROM knowledge_items WHERE project_id=?", project)
                try store.db.run("DELETE FROM semantic_batches WHERE project_id=?", project)
                try store.db.run("DELETE FROM decision_versions WHERE project_id=?", project)
                try store.db.run("DELETE FROM edit_repairs WHERE snap_id IN \(snaps)", project)
                // The project's own fixed paths, also when the user took one over (no snapshot named on the row).
                var owned: [SQLValue] = []
                if let slug = plan.slug { owned = [.text("wiki/projects/\(slug).md"), .text("handoffs/\(slug)/latest.md")] }
                try store.db.run("""
                    DELETE FROM publications WHERE path NOT IN \(shared)
                      AND (pending_snap IN \(snaps) OR published_snap IN \(snaps)\(owned.isEmpty ? "" : " OR path IN (?,?)"))
                    """, project + project + owned)
                // Brain-wide pages: drop this project's claim on them. They are rewritten right after the commit.
                try store.db.run("""
                    UPDATE publications SET pending_snap=NULL, pending_sha=NULL, detail=NULL, state='done'
                    WHERE path IN \(shared) AND state!='local_only'
                      AND (pending_snap IN \(snaps) OR (state='conflict' AND published_snap IN \(snaps)))
                    """, project + project)
                try store.db.run("DELETE FROM publications WHERE path IN \(shared) AND state='done' AND published_sha IS NULL")
                try store.db.run("DELETE FROM snapshot_ranges WHERE snap_id IN \(snaps)", project)
                try store.db.run("DELETE FROM snapshots WHERE project_id=?", project)
                try store.db.run("DELETE FROM events WHERE project_id=?", project)
                try store.db.run("DELETE FROM paseo_links WHERE session_key IN (SELECT session_key FROM sessions WHERE project_id=?)", project)
                try store.db.run("DELETE FROM sessions WHERE project_id=?", project)
                try store.db.run("DELETE FROM projects WHERE project_id=?", project)
                try store.db.run("""
                    INSERT INTO erasures(erase_id, erased_at, snapshots, events, state, staging, paths_json) VALUES (?,?,?,?,'pending',?,?)
                    """, [.text(eraseId), .text(ISOTime.string(at)), .int(Int64(plan.snapshots)), .int(Int64(plan.events)),
                          .text(staging), .text(String(decoding: try JSONEncoder().encode(plan.paths), as: UTF8.self))])
            }
            try hooks.fault?(.afterEraseCommit)
            var result = EraseResult(plan: plan)
            try finish(eraseId, into: &result)
            store.scrub()
            return result
        }
    }

    /// Finishes erasures whose ledger part was committed but whose files or pages were not done (a crash, a disk
    /// error), then offers the Trash any folder an earlier erase had to keep. Called at startup before anything
    /// else looks at the generations. Returns what the person should be told; empty in the normal case.
    @discardableResult
    func finishErasures() throws -> [String] {
        try store.locked {
            var notes: [String] = [], told = Set<String>()
            for row in try store.db.query("SELECT erase_id, snapshots, events FROM erasures WHERE state='pending' ORDER BY erased_at") {
                var result = EraseResult(plan: ErasePlan(projectId: "", root: ""), resumed: true)
                result.plan.snapshots = Int(row.int("snapshots") ?? 0)
                result.plan.events = Int(row.int("events") ?? 0)
                try finish(row.str("erase_id")!, into: &result)
                if let kept = result.keptAt { told.insert(kept.lastPathComponent) }
                notes.append(result.summary)
            }
            var stuck = 0
            for folder in ErasedFiles.kept(brain: brain) where !told.contains(folder.lastPathComponent) {
                do { _ = try disposeErased(folder) } catch { stuck += 1 }
            }
            let dir = brain.appendingPathComponent(".inotch/erased")
            rmdir(dir.path)
            if stuck > 0 { notes.append(ErasedFiles.keptNote(count: stuck, in: dir)) }
            return notes
        }
    }
}

extension SnapCoordinator {
    static let notesTemplate = "# 메모 (사용자 소유 — Infinity Notch는 이 파일을 수정하지 않습니다)\n"

    /// One path component taken from the ledger and used to build a path: never empty, hidden, or a way out.
    static func safeComponent(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0")
    }

    /// A Brain-relative path recorded for an erasure. Only `.inotch` may be hidden, and nothing climbs out.
    static func safeRelative(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, ["wiki", "handoffs", "snapshots", "raw", ".inotch"].contains(first), parts.count >= 2 else { return false }
        return parts.dropFirst().allSatisfy(safeComponent)
    }

    func plan(_ id: String) throws -> ErasePlan {
        guard let project = try store.project(id) else { throw EraseError.unknownProject }
        var plan = ErasePlan(projectId: id, root: project.root, slug: project.slug)
        func count(_ sql: String) throws -> Int { Int(try store.db.query(sql, [.text(id)]).first?.int("n") ?? 0) }
        plan.sessions = try count("SELECT count(*) AS n FROM sessions WHERE project_id=?")
        plan.events = try count("SELECT count(*) AS n FROM events WHERE project_id=?")
        plan.unsnapped = try count("""
            SELECT count(*) AS n FROM events e JOIN sessions s ON s.session_key=e.session_key
            WHERE e.project_id=? AND e.seq>s.last_snapped_seq
            """)
        plan.snapshots = try count("SELECT count(*) AS n FROM snapshots WHERE project_id=?")
        plan.decisions = try count("SELECT count(*) AS n FROM decision_versions WHERE project_id=? AND kind='decision' AND status='current'")
        // The same count as `inotch status` ("남은 작업"): open ones, not those done or claimed done.
        plan.todos = try count("SELECT count(*) AS n FROM decision_versions WHERE project_id=? AND kind='todo' AND status='open'")

        let fm = FileManager.default
        var candidates: [String] = []
        if let slug = project.slug, Self.safeComponent(slug) {
            candidates += ["wiki/projects/\(slug).md", "wiki/projects/\(slug).notes.md", "handoffs/\(slug)"]
            // Earlier versions of the page that the user asked to keep ("편집본 보존").
            for name in (try? fm.contentsOfDirectory(atPath: brain.appendingPathComponent("wiki/projects").path)) ?? []
            where name.hasPrefix(slug + ".edited-") { candidates.append("wiki/projects/" + name) }
            let notes = brain.appendingPathComponent("wiki/projects/\(slug).notes.md")
            if let text = try? String(contentsOf: notes, encoding: .utf8) { plan.notesWritten = text != Self.notesTemplate }
            else { plan.notesWritten = fm.fileExists(atPath: notes.path) }
        }
        // 공용 문서를 원장에서 만들어 공개할 때 이전 파일은 "<스냅>+<해시>" 폴더에 보존된다. 그것도 이 스냅의 것이다.
        let aside = [".inotch/displaced", ".inotch/kept-edits"].map { folder in
            (folder, (try? fm.contentsOfDirectory(atPath: brain.appendingPathComponent(folder).path)) ?? [])
        }
        for row in try store.db.query("SELECT snap_id, gen_dir FROM snapshots WHERE project_id=?", [.text(id)]) {
            guard let snap = row.str("snap_id"), let gen = row.str("gen_dir"),
                  CommonEvent.safeIdentifier(snap), CommonEvent.safeIdentifier(gen) else { continue }
            candidates += ["snapshots/" + gen, ".inotch/displaced/" + snap, ".inotch/kept-edits/" + snap]
            for (folder, names) in aside {
                for name in names where name.hasPrefix(snap + "+") && name.dropFirst(snap.count + 1).allSatisfy(\.isHexDigit) {
                    candidates.append(folder + "/" + name)
                }
            }
        }
        for row in try store.db.query("""
            SELECT r.snap_id, s.agent_type, s.session_id FROM snapshot_ranges r JOIN snapshots n ON n.snap_id=r.snap_id
            JOIN sessions s ON s.session_key=r.session_key WHERE n.project_id=?
            """, [.text(id)]) {
            guard let snap = row.str("snap_id"), let agent = row.str("agent_type"), let session = row.str("session_id") else { continue }
            candidates.append("raw/\(agent)/\(session)/\(snap).jsonl")
        }
        var info = stat()
        plan.paths = Array(Set(candidates)).sorted().filter { Self.safeRelative($0) && lstat(brain.appendingPathComponent($0).path, &info) == 0 }
        for rel in plan.paths {
            let url = brain.appendingPathComponent(rel)
            guard lstat(url.path, &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR, let walker = fm.enumerator(atPath: url.path) {
                for case let item as String in walker {
                    var entry = stat()
                    if lstat(url.appendingPathComponent(item).path, &entry) == 0, entry.st_mode & S_IFMT == S_IFREG {
                        plan.files += 1; plan.bytes += Int(entry.st_size)
                    }
                }
            } else if info.st_mode & S_IFMT != S_IFDIR { plan.files += 1; plan.bytes += Int(info.st_size) }
        }
        if let slug = project.slug {
            let link = "](projects/\(slug).md)"
            for row in try store.db.query("SELECT gen_dir FROM snapshots WHERE project_id!=?", [.text(id)]) {
                guard let gen = row.str("gen_dir"), CommonEvent.safeIdentifier(gen),
                      let text = try? String(contentsOf: snapshotsDir.appendingPathComponent(gen).appendingPathComponent("index.md"), encoding: .utf8)
                else { continue }
                if text.contains(link) { plan.mentionedIn += 1 }
            }
        }
        return plan
    }

    /// Moves the recorded paths out and rewrites the brain-wide pages. Safe to repeat: each step skips what is done.
    func finish(_ eraseId: String, into result: inout EraseResult) throws {
        guard let row = try store.db.query("SELECT staging, paths_json FROM erasures WHERE erase_id=? AND state='pending'", [.text(eraseId)]).first
        else { return }
        let fm = FileManager.default
        let paths = (row.str("paths_json").flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []).filter(Self.safeRelative)
        if let staging = row.str("staging"), Self.safeComponent(staging) {
            let folder = brain.appendingPathComponent(".inotch/erased").appendingPathComponent(staging)
            var info = stat()
            for rel in paths {
                let from = brain.appendingPathComponent(rel)
                guard lstat(from.path, &info) == 0 else { continue }       // moved already, or never there
                let to = folder.appendingPathComponent(rel)
                do {
                    try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true,
                                           attributes: [.posixPermissions: 0o700])
                    guard rename(from.path, to.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                } catch { result.leftovers.append(rel) }
            }
            // A session folder under raw/ that held only this project's files is empty now (rmdir refuses otherwise).
            for rel in paths where rel.hasPrefix("raw/") { rmdir(brain.appendingPathComponent(rel).deletingLastPathComponent().path) }
            if fm.fileExists(atPath: folder.path) {
                do { result.movedTo = try disposeErased(folder) ?? result.movedTo }
                catch { result.keptAt = folder }
            }
            rmdir(brain.appendingPathComponent(".inotch/erased").path)
        }

        let pages = try sharedPages(generation: eraseId)
        for (rel, data) in [("wiki/index.md", pages.index), ("wiki/log.md", pages.log)] {
            // A brain that never published these pages gets none now.
            guard let pub = try store.db.query("SELECT state, published_sha FROM publications WHERE path=?", [.text(rel)]).first else { continue }
            if pub.str("state") == "local_only" { result.pagesLeftToUser.append(rel); continue }
            let target = brain.appendingPathComponent(rel), sha = Hashing.sha256Hex(data)
            // The erase was asked for by the user, and the old page names the project: replace whatever is there.
            // The swap leaves the previous bytes under .inotch/displaced/<erase id>/.
            // A page that cannot be replaced (an edit landing this instant, a folder that refuses writes) is reported,
            // not thrown: startup must not fail over it, and the next snap of any project writes the page again
            // from the ledger.
            if Publisher.sha(target) != sha {
                _ = try? Publisher(brain: brain).publish(rel: rel, data: data, expected: Publisher.sha(target), snapId: eraseId)
            }
            guard Publisher.sha(target) == sha else { result.leftovers.append(rel); continue }
            try store.db.run("""
                UPDATE publications SET published_sha=?, published_snap=?, pending_snap=NULL, pending_sha=NULL, state='done', detail=NULL
                WHERE path=?
                """, [.text(sha), .text(eraseId), .text(rel)])
            // Keep the displaced copy only if it is not a page this app wrote (then it is somebody's edit).
            let aside = ".inotch/displaced/\(eraseId)/\(rel)", displaced = brain.appendingPathComponent(aside)
            if let old = Publisher.sha(displaced) {
                if old == pub.str("published_sha") || old == sha { try? fm.removeItem(at: displaced) } else { result.editsKept.append(aside) }
            }
        }
        rmdir(brain.appendingPathComponent(".inotch/displaced/\(eraseId)/wiki").path)
        rmdir(brain.appendingPathComponent(".inotch/displaced/\(eraseId)").path)
        // Done even with leftovers: repeating would not move what could not be moved, and they were reported.
        // The folder name and the paths (which contain the project's name) are not kept.
        try store.db.run("UPDATE erasures SET state='done', staging=NULL, paths_json=NULL WHERE erase_id=?", [.text(eraseId)])
    }

    /// The brain-wide pages (index, log) as the ledger describes them, plus a snapshot that is being prepared.
    func sharedPages(generation: String,
                     adding new: (slug: String, root: String, createdAt: Date, snapId: String, hasMock: Bool)? = nil) throws -> (index: Data, log: Data) {
        // 다른 세대가 아직 공개를 마치지 못했다면(권한 철회로 보류 등) 그 세대와, 그것밖에 없는 프로젝트는
        // 이 색인·로그에 넣지 않는다. 그 세대는 공개될 때 원장에서 공용 문서를 다시 만들어 자신을 추가한다.
        var entries = try store.db.query("""
            SELECT s.created_at, s.snap_id, p.slug, s.counts_json FROM snapshots s JOIN projects p ON p.project_id = s.project_id
            WHERE p.slug IS NOT NULL AND (s.status NOT IN ('committed','needs_attention') OR s.snap_id = ?)
            """, [.text(generation)]).map { (ts: ISOTime.date($0.str("created_at")!) ?? .distantPast, slug: $0.str("slug")!, snapId: $0.str("snap_id")!,
                        hasMock: $0.str("counts_json")?.contains("\"mock\":true") ?? false) }
        let listed = Set(entries.map(\.slug))
        var projects = try store.projectSlugs().filter { listed.contains($0.slug) }.map { (slug: $0.slug, root: $0.root) }
        if let new, !projects.contains(where: { $0.slug == new.slug }) { projects.append((new.slug, new.root)) }
        if let new { entries.append((new.createdAt, new.slug, new.snapId, new.hasMock)) }
        let erasures = try store.db.query("SELECT erased_at, snapshots, events FROM erasures").map {
            (ts: ISOTime.date($0.str("erased_at")!) ?? .distantPast, snapshots: Int($0.int("snapshots") ?? 0), events: Int($0.int("events") ?? 0))
        }
        return (Data(Renderer.index(projects: projects, snapId: generation).utf8),
                Data(Renderer.log(entries: entries, erasures: erasures, snapId: generation).utf8))
    }
}

public extension Store {
    /// The ledger's project for a folder, or nil. Compared as text, never by hashing a spelling: a Hangul path
    /// typed in composed form and the same path as the file system reports it (decomposed) are one folder.
    func projectId(root: String) throws -> String? {
        try locked {
            try db.query("SELECT project_id, root_path FROM projects").first { $0.str("root_path") == root }?.str("project_id")
        }
    }

    /// Every project with something recorded, by folder.
    func recordedProjects() throws -> [RecordedProject] {
        try locked {
            try db.query("""
                SELECT p.project_id, p.root_path,
                       (SELECT count(*) FROM snapshots n WHERE n.project_id=p.project_id) AS snaps,
                       (SELECT count(*) FROM events e WHERE e.project_id=p.project_id) AS records
                FROM projects p ORDER BY p.root_path
                """).compactMap { row in
                guard let id = row.str("project_id"), let root = row.str("root_path") else { return nil }
                let item = RecordedProject(projectId: id, root: root, snapshots: Int(row.int("snaps") ?? 0), events: Int(row.int("records") ?? 0))
                return item.snapshots > 0 || item.events > 0 ? item : nil
            }
        }
    }
}

public extension Policy {
    /// Recorded projects that have no line of their own in the settings list: folders that were disconnected, and
    /// the development example. Their records can still be exported and erased.
    func unlisted(_ recorded: [RecordedProject]) -> [RecordedProject] {
        recorded.filter { item in !projects.contains { $0.root == item.root } }
    }
}

public enum ErasedFiles {
    /// Default for `SnapCoordinator.disposeErased`: the folder goes to the Trash of its volume.
    public static func trash(_ folder: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: folder, resultingItemURL: &resulting)
        return resulting as URL?
    }

    /// Folders an erase gathered but could not hand over; they wait inside the Brain. Empty in the normal case.
    public static func kept(brain: URL) -> [URL] {
        let dir = brain.appendingPathComponent(".inotch/erased")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
            .map { dir.appendingPathComponent($0) }
    }

    public static func keptNote(count: Int, in directory: URL) -> String {
        "지운 기록 \(count)개를 휴지통으로 옮기지 못해 Brain 안에 남아 있습니다 · \(directory.path.precomposedStringWithCanonicalMapping) · 직접 지우세요."
    }

    /// For isolated runs (`INOTCH_TRASH`): the folder goes into `directory` instead of the person's Trash.
    public static func move(into directory: URL) -> (URL) throws -> URL? {
        { folder in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let to = directory.appendingPathComponent(folder.lastPathComponent)
            try FileManager.default.moveItem(at: folder, to: to)
            return to
        }
    }
}
