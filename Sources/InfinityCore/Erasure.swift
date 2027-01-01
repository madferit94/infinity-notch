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
    /// 다른 프로젝트의 충돌 사본, 손으로 보존한 편집 등 앱이 임의로 지우지 않는 기록.
    public var preservedMentions = 0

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
    /// 직접 관리하거나 마지막 공개 뒤에 사용자가 편집한 공용 문서. 제자리에 보존한다.
    public var pagesLeftToUser: [String] = []
    /// 파일 교체 순간에 저장된 외부 편집은 임시 사본 정리 대상에서 제외한다.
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
        if preservedMentions > 0 {
            out.append("다른 프로젝트의 편집·충돌 보존 사본 \(preservedMentions)개에 이 이름이나 경로가 남습니다. 원본 보호를 위해 함께 지우지 않습니다.")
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
        if plan.preservedMentions > 0 { s += " · 다른 프로젝트의 보존 사본 \(plan.preservedMentions)개에 이름이나 경로가 남습니다" }
        if !leftovers.isEmpty { s += " · 옮기거나 고치지 못한 항목 \(leftovers.count)개: " + leftovers.joined(separator: ", ") }
        if !pagesLeftToUser.isEmpty { s += " · 직접 편집한 \(pagesLeftToUser.joined(separator: ", "))는 고치지 않았습니다. 지운 프로젝트의 이름이나 경로가 남을 수 있습니다" }
        if !editsKept.isEmpty { s += " · 교체 중 들어온 편집본은 이름·경로를 포함할 수 있어 직접 확인하세요. 보존 위치 \(editsKept.joined(separator: ", "))" }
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
            history = SnapHistory()
            // 권한 보류는 유지하되 편집 충돌을 다른 프로젝트의 삭제로 덮지 않는다.
            for row in try store.db.query("""
                SELECT n.snap_id, p.root_path FROM snapshots n JOIN projects p ON p.project_id=n.project_id
                WHERE n.status IN ('committed','needs_attention') AND n.project_id != ? ORDER BY n.rowid
                """, [.text(projectId)]) {
                guard let pending = row.str("snap_id"), let root = row.str("root_path") else { throw CocoaError(.fileReadCorruptFile) }
                let status: SnapStatus?
                do { status = try publishAndVerify(snapId: pending).status }
                catch ContextError.denied {
                    if try reconcileHeldSharedPages(pending) { continue }
                    status = .needsAttention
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
        if let slug = project.slug {
            // A를 지울 때 B가 바꿔 놓은 이전 공용 페이지도 A를 가리킬 수 있다.
            // 사용자가 보관한 편집과 충돌 사본은 이동하지 않는다. 원장이 만드는 문장만으로
            // 구성된 공용 사본인지 대조하고 삭제 일지에 실제 파일 경로만 추가한다.
            let owned = Set(candidates)
            let protected = Set(try publicationConflicts().map(\.snap))
            let ids = Set(try store.db.query("SELECT snap_id FROM snapshots").compactMap { $0.str("snap_id") })
            let generations = ids.union(try store.db.query("SELECT erase_id FROM erasures").compactMap { $0.str("erase_id") })
            let pages = try sharedPages(generation: "audit")
            for (rel, body, token) in [("wiki/index.md", pages.index, "](projects/\(slug).md)"),
                                      ("wiki/log.md", pages.log, "snap | \(slug) |")] {
                let reference = String(decoding: body, as: UTF8.self).components(separatedBy: "\n")
                let rows = Set(reference.dropFirst(5))
                for (parent, names) in aside {
                    for name in names {
                        let base = parent + "/" + name
                        let path = base + "/" + rel
                        guard !owned.contains(base), Self.safeRelative(path) else { continue }
                        let url = brain.appendingPathComponent(path)
                        guard url.resolvingSymlinksInPath().path == url.path,
                              let text = try? String(contentsOf: url, encoding: .utf8),
                              text.contains(token) else { continue }
                        let owner = String(name.prefix { $0 != "+" })
                        let lines = text.components(separatedBy: "\n")
                        let suffix = name.dropFirst(owner.count)
                        guard parent == ".inotch/displaced", ids.contains(owner), !protected.contains(owner),
                              suffix.isEmpty || (suffix.first == "+" && suffix.count == 13 && suffix.dropFirst().allSatisfy(\.isHexDigit)),
                              lines.count >= 5, lines.prefix(3).elementsEqual(reference.prefix(3)),
                              lines[3].hasPrefix("inotch_generation: "), lines[4] == "---",
                              generations.contains(String(lines[3].dropFirst("inotch_generation: ".count))),
                              lines.dropFirst(5).allSatisfy(rows.contains) else {
                            plan.preservedMentions += 1
                            continue
                        }
                        candidates.append(path)
                    }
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
            // 삭제 요청은 사람이 별도로 편집한 공용 파일까지 바꾸겠다는 뜻이 아니다.
            // 다음 공개에서 사용자가 직접 보관 또는 유지를 선택하도록 소유권을 비운다.
            let existing = Publisher.sha(target)
            if existing != nil, existing != sha, existing != pub.str("published_sha") {
                try store.db.run("""
                    UPDATE publications SET published_sha=NULL, published_snap=NULL WHERE path=?
                    """, [.text(rel)])
                result.pagesLeftToUser.append(rel)
                continue
            }
            if existing != sha {
                _ = try? Publisher(brain: brain).publish(rel: rel, data: data, expected: existing, snapId: eraseId, beforeSwap: hooks.beforeSwap)
            }
            guard Publisher.sha(target) == sha else { result.leftovers.append(rel); continue }
            // 원장의 이전 해시를 잃기 전에 보존본을 정리한다. 여기서 중단돼도 새 문서가 이미
            // 자리 잡았으면 다시 교체하지 않는다. 교체 직전에 끼어든 편집은 기한 없이 보존한다.
            let aside = ".inotch/displaced/\(eraseId)/\(rel)", displaced = brain.appendingPathComponent(aside)
            let archive = ".inotch/kept-edits/\(eraseId)/\(rel)", kept = brain.appendingPathComponent(archive)
            if let old = Publisher.sha(displaced) {
                do {
                    if old == pub.str("published_sha") || old == sha {
                        try fm.removeItem(at: displaced)
                    } else {
                        try fm.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
                        guard renamex_np(displaced.path, kept.path, UInt32(RENAME_EXCL)) == 0 else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                    }
                } catch { result.leftovers.append(aside) }
            }
            if fm.fileExists(atPath: kept.path) { result.editsKept.append(archive) }
            try store.db.run("""
                UPDATE publications SET published_sha=?, published_snap=?, pending_snap=NULL, pending_sha=NULL, state='done', detail=NULL
                WHERE path=?
                """, [.text(sha), .text(eraseId), .text(rel)])
            try hooks.fault?(.afterErasePageRecord)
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
            WHERE p.slug IS NOT NULL AND (s.status = 'verified' OR s.snap_id = ?)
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
