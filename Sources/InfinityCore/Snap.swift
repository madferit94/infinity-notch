import Foundation

/// Thrown by test fault hooks to emulate a process crash: the coordinator performs NO cleanup.
public struct SimulatedCrash: Error {}

public enum FaultPoint: String, Sendable {
    case prepareMidWrite, afterPrepareBeforeCommit, afterCommitBeforePublish,
         betweenPublishFiles, afterPublishRenameBeforeRecord, beforeVerified, afterEditArchive,
         afterEraseCommit, afterErasePageRecord
}

public struct SnapHooks {
    /// 격리 성능 검사에서만 사용한다. 단계 이름과 구간별 소요 초 외의 정보는 전달하지 않는다.
    public var stageTiming: ((String, TimeInterval) -> Void)?
    public var fault: ((FaultPoint) throws -> Void)?
    /// Called after the publisher read the current file and before the atomic swap (race tests).
    public var beforeSwap: ((URL) -> Void)?
    public init(fault: ((FaultPoint) throws -> Void)? = nil, beforeSwap: ((URL) -> Void)? = nil) {
        self.fault = fault; self.beforeSwap = beforeSwap
    }
}

public enum SnapStatus: String, Sendable { case noop, failed, verified, waiting, needsAttention = "needs_attention" }

public struct SnapResult: Sendable {
    public var status: SnapStatus
    public var snapId: String?
    public var genDir: URL?
    public var handoff: URL?
    public var eventCount: Int = 0
    public var newItems: Int = 0
    public var generationOnly: [String] = []
    public var conflicts: [String] = []
    public var error: String?
    public var hasMock: Bool = false
    /// Set only when another project's publication must finish before this request can start.
    public var waitingForProject: String?
}

/// Conditional publisher for app-owned fixed paths (DATA_MODEL v2 §7).
/// Invariant: never deletes bytes whose hash was not confirmed to equal an app-published version;
/// a swapped-out file always lands in `.inotch/displaced/` (kept 7 days).
public struct Publisher {
    public let brain: URL
    public init(brain: URL) { self.brain = brain }

    public enum Outcome: Equatable { case done(String), conflict(String) }

    static func sha(_ url: URL) -> String? { (try? Data(contentsOf: url)).map(Hashing.sha256Hex) }

    public func publish(rel: String, data: Data, expected: String?, snapId: String, beforeSwap: ((URL) throws -> Void)? = nil) throws -> Outcome {
        let target = brain.appendingPathComponent(rel)
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let newSha = Hashing.sha256Hex(data)
        let cur = Self.sha(target)
        let displaced = brain.appendingPathComponent(".inotch/displaced/\(snapId)/\(rel)")
        // Stage directly at the preservation path. A swap leaves the old inode here even on process death.
        try fm.createDirectory(at: displaced.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = displaced
        if cur == newSha {
            if let old = Self.sha(displaced), old != expected {
                return .conflict("external_edit_preserved:\(displaced.path)")
            }
            return .done(newSha)
        }
        if cur != expected {
            return .conflict(cur == nil ? "missing_or_unreadable" : (expected == nil ? "unregistered_existing_file" : "external_edit_before_publish"))
        }
        if fm.fileExists(atPath: tmp.path) {
            guard Self.sha(tmp) == newSha else { return .conflict("preserved_copy_exists:\(tmp.path)") }
        } else {
            try AtomicFile.write(data, to: tmp)
        }
        try beforeSwap?(target)
        if cur == nil {
            if renamex_np(tmp.path, target.path, UInt32(RENAME_EXCL)) != 0 {
                let e = errno; try? fm.removeItem(at: tmp)
                if e == EEXIST { return .conflict("created_concurrently") }
                throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EIO)
            }
            return .done(newSha)
        }
        if renamex_np(tmp.path, target.path, UInt32(RENAME_SWAP)) != 0 {
            let e = errno; try? fm.removeItem(at: tmp)
            if e == ENOTSUP || e == EINVAL { return .conflict("swap_unsupported_no_overwrite") }
            if e == ENOENT { return .conflict("removed_concurrently") }
            throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EIO)
        }
        if Self.sha(displaced) != expected { return .conflict("external_edit_preserved:\(displaced.path)") }
        return .done(newSha)
    }

    /// Removes displaced copies older than `days`.
    public func pruneDisplaced(olderThan days: Double = 7, now: Date = Date(), protecting: Set<String> = []) {
        let root = brain.appendingPathComponent(".inotch/displaced")
        let fm = FileManager.default
        for d in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let m = (try? d.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            let name = d.lastPathComponent
            // 공용 문서를 다시 만들어 공개할 때는 "<스냅>+<해시>" 폴더에 이전 파일을 보존한다.
            let kept = protecting.contains { name == $0 || name.hasPrefix($0 + "+") }
            if !kept, now.timeIntervalSince(m) > days * 86400 { try? fm.removeItem(at: d) }
        }
    }
}

struct Manifest: Codable {
    struct File: Codable { var gen: String; var target: String?; var sha: String }
    var snapId: String
    var projectId: String
    var files: [File]
    var access: PublicationAccess?
}

/// Prepare → single DB commit → conditional publish → verified (DATA_MODEL v2 §6).
public final class SnapCoordinator {
    public let store: Store
    public let brain: URL
    public var hooks: SnapHooks
    /// 실제 앱은 원장 복구 전부터 이 조회 함수를 지정한다.
    public var publicationPolicyReader: (() throws -> Policy)?
    public var semanticProvider: SemanticDecisionProvider? = LocalDecisionProvider()
    public var extractors: [KnowledgeExtractor]
    public var now: () -> Date
    /// What happens to the folder of files gathered by an erase. The app's default moves it to the Trash and
    /// returns where it went.
    public var disposeErased: (URL) throws -> URL? = ErasedFiles.trash
    /// What the last `recover()` did that the person should hear about (an erase finished after an interruption,
    /// erased files that still wait inside the Brain). Empty in the normal case.
    public private(set) var recoveryNotes: [String] = []
    let lock = NSLock()
    var history = SnapHistory()

    public func invalidateHistory() {
        lock.lock(); defer { lock.unlock() }
        history = SnapHistory()
    }

    public init(store: Store, brain: URL, hooks: SnapHooks = SnapHooks(),
                extractors: [KnowledgeExtractor] = [RuleFactsExtractor(), ExplicitMarkerExtractor()],
                now: @escaping () -> Date = Date.init) {
        self.store = store; self.brain = brain; self.hooks = hooks; self.extractors = extractors; self.now = now
    }

    var snapshotsDir: URL { brain.appendingPathComponent("snapshots") }

    // MARK: recovery

    /// Call on startup: drops uncommitted generations, resumes publishing of committed ones.
    public func recover() throws {
        lock.lock(); defer { lock.unlock() }
        history = SnapHistory()
        // An erase that committed but did not finish moves its files out first; the sweep below would delete them.
        recoveryNotes = try finishErasures()
        let fm = FileManager.default
        let known = Set(try store.db.query("SELECT gen_dir FROM snapshots").compactMap { $0.str("gen_dir") })
        // A snap interrupted before its commit leaves its folder behind: a ".tmp-" one, or at most one finished
        // folder the ledger never heard of. Those go. Several unknown finished folders mean something else: the
        // ledger lost rows (the database was replaced or restored from an older copy). Those folders may be the only
        // copy of that work, so they stay and the person is told.
        let pattern = #"^(?:\.tmp-)?\d{8}-\d{6}-[0-9a-f]{8}$"#
        let unknown = ((try? fm.contentsOfDirectory(atPath: snapshotsDir.path)) ?? [])
            .filter { !known.contains($0) && $0.range(of: pattern, options: .regularExpression) != nil }
        let finished = unknown.filter { !$0.hasPrefix(".tmp-") }
        for d in unknown where d.hasPrefix(".tmp-") || finished.count == 1 {
            try? fm.removeItem(at: snapshotsDir.appendingPathComponent(d))
        }
        if finished.count > 1 {
            recoveryNotes.append("원장에 없는 스냅 폴더 \(finished.count)개를 그대로 두었습니다(snapshots/ 아래). 데이터베이스가 바뀌었거나 옛 사본으로 돌아간 것으로 보입니다.")
        }
        try store.locked {
            for r in try store.db.query("SELECT snap_id FROM snapshots WHERE status IN ('committed','needs_attention') ORDER BY created_at") {
                let id = r.str("snap_id")!
                do { _ = try publishAndVerify(snapId: id) }
                catch let crash as SimulatedCrash { throw crash }
                catch ContextError.denied {
                    _ = try reconcileHeldSharedPages(id)
                    recoveryNotes.append(Self.publicationDenied)
                }
                catch { recoveryNotes.append(try setAside(id, after: error)) }
            }
            do { try repairLegacyLog() }
            catch let crash as SimulatedCrash { throw crash }
            catch ContextError.denied { recoveryNotes.append(Self.publicationDenied) }
            catch { recoveryNotes.append("구버전 공개 로그를 복구하지 못했습니다. 다음 시작 때 다시 확인합니다.") }
        }
        Publisher(brain: brain).pruneDisplaced(now: now(), protecting: Set(try publicationConflicts().map(\.snap)))
    }

    /// 구버전이 최신 세대의 한 줄짜리 사본을 전체 로그로 검증한 경우만 복구한다.
    /// 다른 공개 경로나 이미 검증된 스냅의 상태를 다시 쓰지 않는다.
    private func repairLegacyLog() throws {
        let path = "wiki/log.md"
        guard let row = try store.db.query("""
            SELECT n.snap_id,n.gen_dir,n.manifest_sha,n.project_id,p.published_sha
            FROM publications p JOIN snapshots n ON n.snap_id=p.published_snap
            WHERE p.path='wiki/log.md' AND p.state='done' AND p.pending_snap IS NULL AND n.status='verified'
            """).first, let id = row.str("snap_id"), let old = row.str("published_sha"),
            let dir = row.str("gen_dir"), CommonEvent.safeIdentifier(dir),
            let project = row.str("project_id") else { return }
        let folder = snapshotsDir.appendingPathComponent(dir)
        guard let manifest = try? verifiedManifest(at: folder.appendingPathComponent("manifest.json"), row: row, project: project),
              let file = manifest.files.first(where: { $0.target == path }), file.gen == "log.md", file.sha == old,
              let line = try? Data(contentsOf: folder.appendingPathComponent(file.gen)), Hashing.sha256Hex(line) == old,
              String(decoding: line, as: UTF8.self).components(separatedBy: "\n## [").count == 2 else { return }
        let full = try sharedPages(generation: id).log
        let sha = Hashing.sha256Hex(full)
        guard sha != old else { return }
        let current = Publisher.sha(brain.appendingPathComponent(path))
        guard current == old || current == sha else {
            recoveryNotes.append("공개 로그가 원장과 다릅니다. 직접 고친 파일일 수 있어 그대로 두었습니다.")
            return
        }
        let (_, _, access, root) = try authorizedGeneration(id)
        let slot = Self.republicationSlot(id, sha, previous: old)
        let result = try Publisher(brain: brain).publish(rel: path, data: full, expected: old, snapId: slot) { url in
            self.hooks.beforeSwap?(url)
            try self.checkPublication(access, root: root, fallback: nil)
        }
        try hooks.fault?(.afterPublishRenameBeforeRecord)
        switch result {
        case .done:
            guard Publisher.sha(brain.appendingPathComponent(path)) == sha else { throw CocoaError(.fileWriteUnknown) }
            try store.db.run("UPDATE publications SET published_sha=? WHERE path=?", [.text(sha), .text(path)])
            recoveryNotes.append("구버전에서 짧아진 공개 로그를 원장으로 복구했습니다.")
        case .conflict(let detail):
            if detail.hasPrefix("external_edit_preserved:") {
                try store.db.run("UPDATE publications SET published_sha=?,state='conflict',detail=? WHERE path=?",
                                 [.text(sha), .text(detail), .text(path)])
            }
            recoveryNotes.append("로그 복구 중 편집을 감지했습니다. 보존된 파일을 확인하세요.")
        }
    }

    /// A committed snapshot whose publish throws must not keep the storage from opening. Before 2026-12-30 the error
    /// left `recover()`, the app never became ready, the hooks filled the spool to its limit and then dropped
    /// records, and "저장소 다시 열기" failed the same way.
    ///
    /// Two cases. Its own files are whole and something outside stopped the publish (a locked page, a full disk):
    /// it stays waiting with the reason recorded, and the next snap or start tries again. Its own files are gone or
    /// altered: it can never be published, and while it waits no project can snap. It is marked failed and gives up
    /// its claim on the pages. Its records are still in the ledger and are in every page a later snap writes; what
    /// is lost is the raw copy of that one range.
    private func setAside(_ snapId: String, after error: Error) throws -> String {
        let row = try store.db.query("SELECT gen_dir, manifest_sha FROM snapshots WHERE snap_id=?", [.text(snapId)]).first
        let reason = (error as NSError).localizedDescription
        var whole = false
        if let name = row?.str("gen_dir"), let expected = row?.str("manifest_sha") {
            let dir = snapshotsDir.appendingPathComponent(name)
            if let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")), Hashing.sha256Hex(data) == expected,
               let manifest = try? JSONDecoder().decode(Manifest.self, from: data) {
                whole = manifest.files.allSatisfy { Publisher.sha(dir.appendingPathComponent($0.gen)) == $0.sha }
            }
        }
        if whole {
            try store.db.run("UPDATE snapshots SET status='needs_attention', error=? WHERE snap_id=?",
                             [.text("publish_failed: " + reason), .text(snapId)])
            return "스냅 하나를 위키에 내보내지 못했습니다(\(reason)). 저장소는 열었습니다. 원인을 해결한 뒤 스냅을 다시 실행하세요."
        }
        try store.db.transaction {
            try store.db.run("""
                UPDATE publications SET pending_snap=NULL, pending_sha=NULL, detail=NULL, state='done'
                WHERE pending_snap=? AND state!='local_only'
                """, [.text(snapId)])
            try store.db.run("DELETE FROM publications WHERE state='done' AND published_sha IS NULL")
            try store.db.run("UPDATE snapshots SET status='failed', error=? WHERE snap_id=?",
                             [.text("generation_lost: " + reason), .text(snapId)])
        }
        return "저장하다 만 스냅 하나의 파일이 없어지거나 바뀌어 그 스냅을 취소했습니다. 기록은 원장에 남아 있고 다음 스냅의 문서에 들어갑니다(그 구간의 원본 사본만 없습니다)."
    }

    // MARK: snap

    public func snap(projectId: String, sessionKeys only: [String]? = nil, kind: String = "quick",
                     publicationPolicy: Policy? = nil) throws -> SnapResult {
        lock.lock(); defer { lock.unlock() }
        do {
            let result = try store.locked { try snapLocked(projectId: projectId, only: only, kind: kind, policy: publicationPolicy) }
            if result.status != .verified && result.status != .noop { history = SnapHistory() }
            return result
        } catch {
            history = SnapHistory()
            if let crash = error as? SimulatedCrash { throw crash }
            if error as? ContextError == .denied { return SnapResult(status: .failed, error: Self.publicationDenied) }
            return SnapResult(status: .failed, error: String(describing: error))
        }
    }

    private func snapLocked(projectId: String, only: [String]?, kind: String, policy: Policy?) throws -> SnapResult {
        var stageStart = hooks.stageTiming == nil ? 0 : ProcessInfo.processInfo.systemUptime
        func stage(_ name: String) {
            guard let report = hooks.stageTiming else { return }
            let now = ProcessInfo.processInfo.systemUptime
            report(name, now - stageStart)
            stageStart = now
        }
        let store = self.store
        guard let proj = try store.project(projectId) else { return SnapResult(status: .failed, error: "unknown project") }
        let current = try currentPublicationPolicy(fallback: policy)
        let publication = try PublicationScope(policy: current, root: proj.root)
        let scope = current?.project(containing: proj.root)
        let reuse = scope?.textMode == .scanned && scope?.mode == .allSessions && current?.sessionsDeny.isEmpty == true
        if !reuse || history.project != projectId { history = SnapHistory(project: projectId) }
        let memo = reuse ? history : nil
        var ranges: [(session: String, from: Int64, to: Int64)] = []
        for s in try store.sessionKeys(project: projectId) where only == nil || only!.contains(s) {
            let from = try store.watermark(session: s), to = try store.maxSeq(session: s)
            if to > from { ranges.append((s, from, to)) }
        }
        // Shared index/log paths have one pending publication each. Finish that generation before replacing its journal.
        for row in try store.db.query("""
            SELECT n.snap_id,n.project_id,p.root_path FROM snapshots n JOIN projects p ON p.project_id=n.project_id
            WHERE n.status IN ('committed','needs_attention') ORDER BY n.rowid
            """) {
            guard let pending = row.str("snap_id"), let owner = row.str("project_id"),
                  let root = row.str("root_path") else { throw CocoaError(.fileReadCorruptFile) }
            if owner == projectId {
                let result = try publishAndVerify(snapId: pending, policy: policy)
                if result.status != .verified { return result }
            } else if !ranges.isEmpty {
                // 다른 프로젝트의 편집 결정은 그대로 둔다. 공용 파일도 충돌 주체를 바꾸지 않는다.
                if try publicationConflicts().contains(where: { $0.snap == pending }) { continue }
                let status: SnapStatus?
                do { status = try publishAndVerify(snapId: pending, policy: policy).status }
                catch let crash as SimulatedCrash { throw crash }
                catch ContextError.denied {
                    // 공개 도중 중단된 공용 파일도 재대조한다.
                    if try reconcileHeldSharedPages(pending) { continue }
                    status = .needsAttention
                } catch { status = nil }
                if status == .needsAttention, try publicationConflicts().contains(where: { $0.snap == pending }) { continue }
                if status != .verified {
                    // 다른 프로젝트의 터미널과 노치에 보류 중인 프로젝트의 경로를 전달하지 않는다.
                    let unscoped = policy == nil && publicationPolicyReader == nil
                    return SnapResult(status: .waiting, waitingForProject: unscoped ? root : nil)
                }
            }
        }
        guard !ranges.isEmpty else { return SnapResult(status: .noop) }
        let snapId = "s_" + String(Hashing.sha256Hex(ranges.map { "\($0.session):\($0.from):\($0.to)" }.joined(separator: "|")).prefix(16))
        if let existing = try store.db.query("SELECT status FROM snapshots WHERE snap_id = ?", [.text(snapId)]).first {
            if existing.str("status") == "verified" { return SnapResult(status: .noop, snapId: snapId) }
            return try publishAndVerify(snapId: snapId, policy: policy)
        }

        // 2. plan (memory only)
        var rangeEvents: [StoredEvent] = []
        var chunks: [String: (from: Int64, indices: Range<Int>)] = [:]
        var rangeInfo: [(session: String, from: Int64, to: Int64, count: Int)] = []
        for r in ranges {
            let evs = try store.events(session: r.session, after: r.from, upTo: r.to, history: memo)
            guard !evs.isEmpty, evs.allSatisfy({ $0.event.projectId == projectId }) else { throw CocoaError(.fileReadCorruptFile) }
            // 새 원본은 원장과 바이트 단위로 대조한다. 다시 마스킹해 다른 원본을 만들지 않는다.
            guard evs.allSatisfy(publication.permits) else {
                return SnapResult(status: .failed, error: Self.heldBeforeSaving)
            }
            let start = rangeEvents.endIndex
            rangeEvents += evs
            chunks[r.session] = (r.from, start..<rangeEvents.endIndex)
            rangeInfo.append((r.session, r.from, r.to, evs.count))
        }
        stage("new_read")
        let newCandidates = extractors.flatMap { $0.extract(rangeEvents) }
        stage("new_extract")
        // Decisions are a pure function of ALL committed + this range's events of the project.
        var decisionEvents: [StoredEvent] = []
        for s in try store.sessionKeys(project: projectId) {
            let chunk = chunks[s]
            let watermark = try chunk?.from ?? store.watermark(session: s)
            let history = try store.events(session: s, after: 0, upTo: watermark, history: memo)
            guard history.allSatisfy({ $0.event.projectId == projectId }) else { throw CocoaError(.fileReadCorruptFile) }
            decisionEvents += history
            if let chunk { decisionEvents += rangeEvents[chunk.indices] }
        }
        stage("history_read")
        let proposals = try semanticCandidates(for: rangeEvents)
        let previous = try store.db.query("SELECT candidates FROM semantic_batches WHERE project_id=? ORDER BY rowid", [.text(projectId)])
        let priorProposals = try previous.flatMap { row -> [KnowledgeCandidate] in
            guard let json = row.str("candidates") else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode([KnowledgeCandidate].self, from: Data(json.utf8))
        }
        let allCandidates = extractors.flatMap { $0.decisionCandidates(decisionEvents) } + priorProposals + proposals
        var generations: [String: Int64] = [:]
        var previousDirs: [String: String] = [:]
        try store.db.forEachRow("""
            SELECT e.delivery_id, n.gen_dir, n.rowid AS generation FROM events e JOIN snapshot_ranges r
              ON e.session_key = r.session_key AND e.seq > r.from_seq AND e.seq <= r.to_seq
            JOIN snapshots n ON n.snap_id = r.snap_id WHERE e.project_id = ?
            """, [.text(projectId)]) { row in
            guard let id = row.str("delivery_id"), let dir = row.str("gen_dir"), let generation = row.int("generation"),
                  generations[id] == nil else { throw CocoaError(.fileReadCorruptFile) }
            generations[id] = generation
            previousDirs[id] = dir
        }
        stage("decision_inputs")
        let decisions = DecisionResolver.resolve(projectId: projectId, allCandidates, generations: generations)
        stage("resolve")
        var items = try loadItems(projectId: projectId)
        // The Markdown view still needs all items. Persist only items and
        // source links contributed by this range in the commit below.
        stage("items_read")
        var itemChanges: [String: [String]] = [:]
        var newItemCount = 0
        for c in newCandidates where ![.decision, .todo, .todoDone].contains(c.kind) {
            let itemID = c.itemId(project: projectId)
            itemChanges[itemID, default: []] += c.sourceDeliveryIds
            if var it = items[itemID] {
                it.sources = Array(Set(it.sources + c.sourceDeliveryIds)).sorted()
                it.lastTs = max(it.lastTs, c.timestamp); it.isMock = it.isMock || c.isMock
                items[itemID] = it
            } else {
                newItemCount += 1
                items[itemID] = KnowledgeItem(itemId: itemID, kind: c.kind, stone: c.stone, content: c.content, attrs: c.attrs,
                                                verification: c.verification, firstTs: c.timestamp, lastTs: c.timestamp,
                                                sources: c.sourceDeliveryIds, isMock: c.isMock)
            }
        }
        stage("items_merge")
        let slug = try proj.slug ?? allocateSlug(root: proj.root)
        let createdAt = now()
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd-HHmmss"; df.timeZone = TimeZone(identifier: "UTC")
        let genName = "\(df.string(from: createdAt))-\(snapId.dropFirst(2).prefix(8))"
        let hasMock = decisionEvents.contains { $0.event.origin == .devMock } || items.values.contains { $0.isMock }
        var view = ProjectSnapshotView(slug: slug, root: proj.root, projectId: projectId, snapId: snapId, genDirName: genName,
                                       createdAt: createdAt, items: Array(items.values), decisions: decisions,
                                       ranges: rangeInfo, hasMock: hasMock,
                                       redactions: rangeEvents.reduce(0) { $0 + $1.event.redactionCount })
        // 원장과 기존 스냅은 보존한다. 새 파일은 현재 허용된 근거만으로 만든다.
        let visibleEvents = publication.limit(&view, events: decisionEvents, generations: generations)
        view.fileAgents = try fileAgents(view.items.filter { $0.kind == .fileChanged }, project: projectId)
        view.sessions = SessionDigest.digests(visibleEvents)
        var files: [(gen: String, target: String?, data: Data)] = []
        let projectRel = "wiki/projects/\(slug).md", handoffRel = "handoffs/\(slug)/latest.md"
        files.append(("project.md", projectRel, Data(Renderer.projectPage(view, path: projectRel).utf8)))
        files.append(("handoff.md", handoffRel, Data(Renderer.handoff(view, path: handoffRel, events: visibleEvents).utf8)))
        let pages = try sharedPages(generation: snapId, adding: (slug, proj.root, createdAt, snapId, hasMock))
        files.append(("index.md", "wiki/index.md", pages.index))
        // 세대에는 이 스냅의 로그 줄만 남긴다. 전체 로그 사본을 세대마다 넣으면 디스크 사용이 스냅 수의 제곱으로
        // 늘어난다(300개에서 16MB). 공개하는 wiki/log.md는 항상 원장에서 만든 전체 로그(pages.log)다.
        let ownLine = Renderer.log(entries: [(createdAt, slug, snapId, hasMock)], snapId: snapId)
        files.append(("log.md", "wiki/log.md", Data(ownLine.utf8)))
        for r in ranges {
            guard let chunk = chunks[r.session] else { throw CocoaError(.fileReadCorruptFile) }
            let evs = rangeEvents[chunk.indices]
            guard let first = evs.first else { throw CocoaError(.fileReadCorruptFile) }
            let lines = try evs.map { String(decoding: try Spool.encoder.encode($0.event), as: UTF8.self) }.joined(separator: "\n") + "\n"
            let agent = first.event.agentType.rawValue, sid = first.event.sessionId
            files.append(("raw/\(agent)/\(sid).jsonl", "raw/\(agent)/\(sid)/\(snapId).jsonl", Data(lines.utf8)))
        }
        let context = try ContextIndex(decisions: view.decisions, events: visibleEvents, previous: previousDirs, generation: genName, ordinals: generations)
        files.append(("context.json", nil, try JSONEncoder().encode(context)))
        let snapshotMd = Renderer.snapshotRecord(view, files: files.map { ($0.gen, Hashing.sha256Hex($0.data)) })
        files.append(("snapshot.md", nil, Data(snapshotMd.utf8)))

        // 3. prepare immutable generation
        let fm = FileManager.default
        try fm.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
        stage("render")
        let tmpDir = snapshotsDir.appendingPathComponent(".tmp-\(genName)")
        let genDir = snapshotsDir.appendingPathComponent(genName)
        do {
            try? fm.removeItem(at: tmpDir)
            try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            let access = PublicationAccess(events: visibleEvents)
            var manifest = Manifest(snapId: snapId, projectId: projectId, files: [], access: access)
            for (i, f) in files.enumerated() {
                let url = tmpDir.appendingPathComponent(f.gen)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try AtomicFile.write(f.data, to: url)
                manifest.files.append(.init(gen: f.gen, target: f.target, sha: Hashing.sha256Hex(f.data)))
                if i == 1 { try hooks.fault?(.prepareMidWrite) }
            }
            let mdata = try JSONEncoder().encode(manifest)
            try AtomicFile.write(mdata, to: tmpDir.appendingPathComponent("manifest.json"))
            for f in manifest.files where Publisher.sha(tmpDir.appendingPathComponent(f.gen)) != f.sha {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: f.gen])
            }
            try fm.moveItem(at: tmpDir, to: genDir)
            stage("prepare")
            try hooks.fault?(.afterPrepareBeforeCommit)
            try checkPublication(access, root: proj.root, fallback: policy)

            // 4. single DB commit point
            let counts = "{\"events\":\(rangeEvents.count),\"new_items\":\(newItemCount),\"mock\":\(hasMock)}"
            try store.locked {
                try store.db.transaction {
                    let ts = ISOTime.string(createdAt)
                    if !proposals.isEmpty {
                        let encoded = String(decoding: try JSONEncoder().encode(proposals), as: UTF8.self)
                        try store.db.run("INSERT INTO semantic_batches VALUES (?,?,?)", [.text(snapId), .text(projectId), .text(encoded)])
                    }
                    try store.db.run("UPDATE projects SET slug = ? WHERE project_id = ? AND slug IS NULL", [.text(slug), .text(projectId)])
                    for (itemID, sources) in itemChanges {
                        guard let it = items[itemID] else { throw CocoaError(.fileReadCorruptFile) }
                        try store.db.run("""
                            INSERT INTO knowledge_items(item_id, project_id, kind, stone, content, attrs_json, verification, first_ts, last_ts, first_snap)
                            VALUES (?,?,?,?,?,?,?,?,?,?)
                            ON CONFLICT(item_id) DO UPDATE SET last_ts = excluded.last_ts
                            """, [.text(it.itemId), .text(projectId), .text(it.kind.rawValue), .text(it.stone.rawValue), .text(it.content),
                                  .text(String(decoding: try JSONEncoder().encode(it.attrs), as: UTF8.self)), .text(it.verification.rawValue),
                                  .text(ISOTime.string(it.firstTs)), .text(ISOTime.string(it.lastTs)), .text(snapId)])
                        for d in sources {
                            try store.db.run("INSERT OR IGNORE INTO item_sources(item_id, delivery_id) VALUES (?,?)", [.text(it.itemId), .text(d)])
                        }
                    }
                    try store.db.run("DELETE FROM decision_versions WHERE project_id = ?", [.text(projectId)])
                    for d in decisions {
                        try store.db.run("""
                            INSERT INTO decision_versions(version_id, project_id, kind, topic_key, statement, reason, status, superseded_by,
                              pending_reason, first_ts, sources_json, computed_in_snap) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                            """, [.text(d.versionId), .text(projectId), .text(d.kind), .text(d.topicKey), .text(d.statement), .opt(d.reason),
                                  .text(d.status.rawValue), .opt(d.supersededBy), .opt(d.pendingReason), .text(ISOTime.string(d.firstTs)),
                                  .text(String(decoding: try JSONEncoder().encode(d.sources), as: UTF8.self)), .text(snapId)])
                    }
                    try store.db.run("""
                        INSERT INTO snapshots(snap_id, project_id, kind, status, gen_dir, manifest_sha, counts_json, created_at, committed_at)
                        VALUES (?,?,?,'committed',?,?,?,?,?)
                        """, [.text(snapId), .text(projectId), .text(kind), .text(genName), .text(Hashing.sha256Hex(mdata)),
                              .text(counts), .text(ts), .text(ISOTime.string(now()))])
                    for r in ranges {
                        try store.db.run("INSERT INTO snapshot_ranges(snap_id, session_key, from_seq, to_seq) VALUES (?,?,?,?)",
                                         [.text(snapId), .text(r.session), .int(r.from), .int(r.to)])
                        let changed = try store.db.run("UPDATE sessions SET last_snapped_seq = ? WHERE session_key = ? AND last_snapped_seq = ?",
                                                       [.int(r.to), .text(r.session), .int(r.from)])
                        guard changed == 1 else { throw CocoaError(.coderInvalidValue, userInfo: [NSDebugDescriptionErrorKey: "watermark moved"]) }
                    }
                    for f in manifest.files {
                        guard let t = f.target else { continue }
                        try store.db.run("""
                            INSERT INTO publications(path, pending_snap, pending_sha, state) VALUES (?,?,?,'pending')
                            ON CONFLICT(path) DO UPDATE SET pending_snap = excluded.pending_snap, pending_sha = excluded.pending_sha, state = 'pending'
                            WHERE publications.state != 'local_only'
                              AND NOT (publications.state='conflict' AND publications.path IN ('wiki/index.md','wiki/log.md'))
                            """, [.text(t), .text(snapId), .text(f.sha)])
                    }
                }
            }
        } catch let e as SimulatedCrash {
            throw e
        } catch {
            // Before commit: nothing public changed and watermarks are untouched → remove our generation.
            try? fm.removeItem(at: tmpDir)
            if try store.db.query("SELECT 1 FROM snapshots WHERE snap_id = ?", [.text(snapId)]).isEmpty {
                try? fm.removeItem(at: genDir)
            }
            if error as? ContextError == .denied { throw ContextError.denied }
            return SnapResult(status: .failed, snapId: snapId, eventCount: rangeEvents.count, error: String(describing: error), hasMock: hasMock)
        }
        stage("commit")
        try hooks.fault?(.afterCommitBeforePublish)
        // 방금 같은 잠금 안에서 이 원장으로 만든 공용 문서다. 다시 만들지 않는다(스냅이 많을수록 비싸다).
        var r = try publishAndVerify(snapId: snapId, policy: policy, shared: pages)
        stage("publish")
        r.eventCount = rangeEvents.count; r.newItems = newItemCount; r.hasMock = hasMock
        return r
    }

    // MARK: publish + verify (idempotent; also used by recovery)

    /// 충돌 처리도 편집 파일을 옮기거나 처리 방식을 기록하기 전에 같은 검사를 거친다.
    func authorizedGeneration(_ snapId: String, policy: Policy? = nil) throws
        -> (directory: URL, manifest: Manifest, access: PublicationAccess, root: String) {
        guard let row = try store.db.query("SELECT * FROM snapshots WHERE snap_id = ?", [.text(snapId)]).first,
              let genName = row.str("gen_dir"), CommonEvent.safeIdentifier(genName), genName != ".", genName != "..",
              let project = row.str("project_id"), let root = try store.project(project)?.root
        else { throw CocoaError(.fileReadCorruptFile) }
        let genDir = snapshotsDir.appendingPathComponent(genName)
        let manifest = try verifiedManifest(at: genDir.appendingPathComponent("manifest.json"), row: row, project: project)
        let access = try previousAccess(manifest)
        try checkPublication(access, root: root, fallback: policy)
        return (genDir, manifest, access, root)
    }

    private static func republicationSlot(_ snap: String, _ sha: String, previous: String?) -> String {
        snap + "+" + String(Hashing.sha256Hex(sha + "|" + (previous ?? "")).prefix(12))
    }

    /// 파일 교체 직후 중단되고 권한이 철회된 경우 실제 바이트가 그 세대의 공용 문서와
    /// 일치할 때만 교체 기록을 맞춘다. 어떤 파일도 쓰지 않고, 세대 자체는 계속 보류한다.
    func reconcileHeldSharedPages(_ snap: String) throws -> Bool {
        var shared: (index: Data, log: Data)?
        var clear = true
        for row in try store.db.query("SELECT * FROM publications WHERE path IN ('wiki/index.md','wiki/log.md')") {
            guard let path = row.str("path"), row.str("state") != "local_only" else { continue }
            if row.str("state") == "conflict" {
                clear = false
                continue
            }
            guard let bytes = try? Data(contentsOf: brain.appendingPathComponent(path)),
                  String(decoding: bytes.prefix(256), as: UTF8.self).contains("inotch_generation: \(snap)\n") else { continue }
            let sha = Hashing.sha256Hex(bytes)
            guard sha != row.str("published_sha") else { continue }
            if shared == nil { shared = try sharedPages(generation: snap) }
            guard let pages = shared, bytes == (path == "wiki/log.md" ? pages.log : pages.index) else { continue }
            // 도중에 편집한 원본이 교체 위치에 남았다면 그 사실까지 기록하고 다음 공개를 차단한다.
            let slots = row.str("pending_snap") == snap ? [snap, snap + "+" + String(sha.prefix(12))]
                : [Self.republicationSlot(snap, sha, previous: row.str("published_sha"))]
            let displaced = slots.map {
                brain.appendingPathComponent(".inotch/displaced/\($0)/\(path)")
            }.first { url in
                guard let old = Publisher.sha(url) else { return false }
                return old != row.str("published_sha")
            }
            if let displaced {
                clear = false
                try store.db.run("""
                    UPDATE publications SET state='conflict', published_sha=?, published_snap=?, pending_snap=NULL,
                        pending_sha=NULL, detail=? WHERE path=?
                    """, [.text(sha), .text(snap), .text("external_edit_preserved:" + displaced.path), .text(path)])
            } else {
                try store.db.run("UPDATE publications SET published_sha=?, published_snap=? WHERE path=?",
                                 [.text(sha), .text(snap), .text(path)])
            }
        }
        return clear
    }

    func publishAndVerify(snapId: String, policy: Policy? = nil, shared: (index: Data, log: Data)? = nil) throws -> SnapResult {
        let (genDir, manifest, access, root) = try authorizedGeneration(snapId, policy: policy)
        // 복구한 세대는 공용 문서를 다시 만들더라도 원본 전체가 온전해야 한다.
        // 첫 공개는 방금 준비한 파일을 사용한다. 대체되는 공용 사본도 별도로 대조한다.
        for file in manifest.files where shared == nil || file.target == "wiki/log.md" || file.target == "wiki/index.md" {
            guard Publisher.sha(genDir.appendingPathComponent(file.gen)) == file.sha else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        try finishEditRepairs(manifest: manifest, generation: genDir)
        let publisher = Publisher(brain: brain)
        var conflicts: [String] = []
        var first = true
        // 색인과 로그는 원장의 함수다. 이 세대가 만들어진 뒤 다른 프로젝트가 저장·삭제했다면(이 세대가 권한 때문에
        // 보류된 사이 등) 매니페스트의 사본은 낡았고, 그대로 공개하면 그 프로젝트가 공용 문서에서 사라진다.
        // 그때는 지금의 원장으로 다시 만든 문서를 공개하고 그 해시로 검증한다. 평소에는 두 바이트열이 같다.
        let current = try shared ?? sharedPages(generation: snapId)
        var wanted: [String: String] = [:]
        for f in manifest.files {
            guard let target = f.target else { continue }
            if target == "wiki/index.md" || target == "wiki/log.md" {
                // 아직 한 번도 공개하지 않은 두 세대 중 마지막 예약자가 지워지면 경로의 행도 사라진다.
                // 행만 복원한다. 디스크에 사용자가 만든 파일이 있으면 통상적인 충돌 처리를 거친다.
                try store.db.run("""
                    INSERT OR IGNORE INTO publications(path,pending_snap,pending_sha,state) VALUES (?,?,?,'pending')
                    """, [.text(target), .text(snapId), .text(f.sha)])
            }
            guard let pub = try store.db.query("SELECT * FROM publications WHERE path = ?", [.text(target)]).first else { continue }
            // 편집 중인 공용 문서는 예약·파일을 모두 유지한다. 해결할 때 최신 원장으로 다시 만든다.
            if (target == "wiki/index.md" || target == "wiki/log.md"), pub.str("state") == "conflict" { continue }
            let mine = pub.str("pending_snap") == snapId
            var refreshed: Data?
            if let page = target == "wiki/index.md" ? current.index : target == "wiki/log.md" ? current.log : nil {
                let sha = Hashing.sha256Hex(page)
                wanted[target] = sha
                // 로그는 세대 파일(이 스냅의 줄만 있음)이 아니라 항상 원장에서 만든 전체를 공개한다.
                // 이전 버전이 만든 세대는 전체 사본을 갖고 있고, 내용이 지금의 원장과 같으면 그대로 쓴다.
                if sha != f.sha { refreshed = page }
                // 다른 세대나 삭제가 이 경로를 가져갔다. 문서와 기록이 모두 이 내용이면 할 일이 없다. 문서만 같고 기록이
                // 다르면 바꿔 놓은 직후 기록 전에 중단된 것이므로, 아래에서 기록을 맞춘다(그대로 두면 다음 저장이
                // 이 문서를 외부 편집으로 본다).
                if !mine, pub.str("state") == "local_only"
                    || (pub.str("published_sha") == sha && Publisher.sha(brain.appendingPathComponent(target)) == sha) { continue }
            } else if !mine {
                continue
            }
            if !first { try hooks.fault?(.betweenPublishFiles) }
            first = false
            let data: Data
            var staging = snapId
            if let refreshed {
                data = refreshed
                // 같은 세대가 이 경로에 이미 남긴 보존 사본과 겹치지 않도록 내용별 자리를 쓴다.
                staging = snapId + "+" + String(Hashing.sha256Hex(refreshed).prefix(12))
            } else {
                data = try Data(contentsOf: genDir.appendingPathComponent(f.gen))
                guard Hashing.sha256Hex(data) == f.sha else { throw CocoaError(.fileReadCorruptFile) }
            }
            // 같은 스냅의 색인이 같아도 사이에 다른 세대가 공개됐다면 보존할 이전 파일은 다르다.
            // 복구 중 같은 이름을 재사용해 첫 보존본과 부딪히지 않도록 이전 공개 해시도 구분한다.
            if !mine, let sha = wanted[target] {
                staging = Self.republicationSlot(snapId, sha, previous: pub.str("published_sha"))
            }
            // A prior crash may have happened after rename but before recording: target == pending → done.
            let outcome = try publisher.publish(rel: target, data: data, expected: pub.str("published_sha"), snapId: staging) { [self] url in
                hooks.beforeSwap?(url)
                try checkPublication(access, root: root, fallback: policy)
            }
            try hooks.fault?(.afterPublishRenameBeforeRecord)
            switch outcome {
            case .done(let sha) where !mine:
                // 다른 세대의 대기 중인 공개는 건드리지 않는다. 그 세대도 공개될 때 원장에서 다시 만든다.
                try store.db.run("""
                    UPDATE publications SET published_sha = ?, published_snap = ?, detail = NULL,
                        state = CASE WHEN pending_snap IS NULL THEN 'done' ELSE 'pending' END
                    WHERE path = ?
                    """, [.text(sha), .text(snapId), .text(target)])
            case .done(let sha):
                try store.db.run("""
                    UPDATE publications SET published_sha = ?, published_snap = ?, pending_snap = NULL, pending_sha = NULL, state = 'done', detail = NULL
                    WHERE path = ?
                    """, [.text(sha), .text(snapId), .text(target)])
                if target.hasPrefix("wiki/projects/"), target.hasSuffix(".md") {
                    let notes = brain.appendingPathComponent(String(target.dropLast(3)) + ".notes.md")
                    // User-owned: created once if absent (O_EXCL), never written again.
                    let fd = open(notes.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                    if fd >= 0 { _ = "# 메모 (사용자 소유 — Infinity Notch는 이 파일을 수정하지 않습니다)\n".withCString { Darwin.write(fd, $0, strlen($0)) }; close(fd) }
                }
            case .conflict(let detail):
                // A conflicting newer write may have landed (swap) — record what is now at target as published.
                let nowSha = Publisher.sha(brain.appendingPathComponent(target))
                if detail.hasPrefix("external_edit_preserved") {
                    try store.db.run("UPDATE publications SET published_sha = ?, published_snap = ?, state = 'conflict', detail = ?, pending_snap = NULL WHERE path = ?",
                                     [.opt(nowSha), .text(snapId), .text(detail), .text(target)])
                } else {
                    // 이전에 공개한 쪽과 지금 복구 중인 쪽은 다를 수 있다. 사용자의 선택은 이 세대를 마쳐야 한다.
                    try store.db.run("""
                        UPDATE publications SET state='conflict', detail=?, pending_snap=?, pending_sha=? WHERE path=?
                        """, [.text(detail), .text(snapId), .text(Hashing.sha256Hex(data)), .text(target)])
                }
                conflicts.append("\(target): \(detail)")
            }
        }
        // Conflicts recorded in earlier attempts for this snap.
        for r in try store.db.query("SELECT path, detail FROM publications WHERE state = 'conflict' AND (pending_snap = ? OR published_snap = ?)", [.text(snapId), .text(snapId)]) {
            let line = "\(r.str("path")!): \(r.str("detail") ?? "")"
            if !conflicts.contains(line) { conflicts.append(line) }
        }
        // Verify: every target of this snap that is 'done' must match the manifest.
        var generationOnly: [String] = []
        var allGood = conflicts.isEmpty
        for f in manifest.files {
            guard let t = f.target else { continue }
            let pub = try store.db.query("SELECT state, published_sha, published_snap, pending_snap FROM publications WHERE path = ?", [.text(t)]).first
            if pub?.str("state") == "local_only" { generationOnly.append(t); continue }
            if (t == "wiki/index.md" || t == "wiki/log.md"), pub?.str("state") == "conflict",
               let owner = pub?.str("pending_snap") ?? pub?.str("published_snap"), owner != snapId {
                generationOnly.append(t)
                continue
            }
            if let sha = wanted[t] {
                // 공용 문서: 지금의 원장으로 만든 내용과 같아야 한다. 뒤에 온 다른 세대가 대기 중이거나
                // 같은 내용을 이미 기록했을 수 있으므로 기록의 소유자는 따지지 않는다.
                let held = pub?.str("state") == "pending" && pub?.str("pending_snap") != nil && pub?.str("pending_snap") != snapId
                if (pub?.str("state") != "done" && !held) || pub?.str("published_sha") != sha ||
                    Publisher.sha(brain.appendingPathComponent(t)) != sha {
                    allGood = false; conflicts.append("\(t): verify_mismatch")
                }
                continue
            }
            if pub?.str("state") != "done" || pub?.str("published_snap") != snapId ||
               Publisher.sha(brain.appendingPathComponent(t)) != f.sha { allGood = false; conflicts.append("\(t): verify_mismatch") }
        }
        for f in manifest.files where Publisher.sha(genDir.appendingPathComponent(f.gen)) != f.sha {
            allGood = false; conflicts.append("generation:\(f.gen): verify_mismatch")
        }
        try hooks.fault?(.beforeVerified)
        try checkPublication(access, root: root, fallback: policy)
        let status: SnapStatus = allGood ? .verified : .needsAttention
        try store.db.run("UPDATE snapshots SET status = ?, verified_at = ?, error = ? WHERE snap_id = ?",
                         [.text(status.rawValue), allGood ? .text(ISOTime.string(now())) : .null,
                          conflicts.isEmpty ? .null : .text(conflicts.joined(separator: "\n")), .text(snapId)])
        // The ontology's definitions sit next to the wiki they describe (schema.yaml, rules.yaml). They are written
        // once there is a verified snapshot, never before: a brain that only shows session status holds no documents.
        if allGood { try? Ontology.publishFiles(brain: brain) }
        return SnapResult(status: status, snapId: snapId, genDir: genDir, handoff: genDir.appendingPathComponent("handoff.md"),
                          generationOnly: generationOnly, conflicts: conflicts)
    }

    // MARK: helpers

    /// Who changed each file, read from the events the file items cite (the new range is already in the ledger).
    func fileAgents(_ files: [KnowledgeItem], project: String) throws -> [String: String] {
        guard !files.isEmpty else { return [:] }
        var owner: [String: (agent: AgentType, session: String)] = [:]
        for row in try store.db.query("""
            SELECT e.delivery_id, e.session_key, s.agent_type FROM events e JOIN sessions s ON s.session_key=e.session_key
            WHERE e.project_id=? AND e.event_type='tool.completed'
            """, [.text(project)]) {
            guard let id = row.str("delivery_id"), let key = row.str("session_key"),
                  let agent = row.str("agent_type").flatMap(AgentType.init(rawValue:)) else { continue }
            owner[id] = (agent, key)
        }
        var out: [String: String] = [:]
        for file in files {
            let seen = file.sources.compactMap { owner[$0] }
            out[file.content] = Dictionary(grouping: seen, by: \.agent).map { ($0.key.title, Set($0.value.map(\.session)).count) }
                .sorted { ($1.1, $0.0) < ($0.1, $1.0) }.map { "\($0.0) \($0.1)세션" }.joined(separator: " · ")
        }
        return out
    }

    func loadItems(projectId: String) throws -> [String: KnowledgeItem] {
        var out: [String: KnowledgeItem] = [:]
        // Read source links once per project, preserving ordering and the MOCK flag.
        var links: [String: [String]] = [:]
        var examples = Set<String>()
        try store.db.forEachRow("""
            SELECT s.item_id, s.delivery_id, e.origin, e.project_id
            FROM knowledge_items k JOIN item_sources s ON s.item_id = k.item_id
            LEFT JOIN events e ON e.delivery_id = s.delivery_id WHERE k.project_id = ?
            """, [.text(projectId)]) { row in
            guard let id = row.str("item_id"), let source = row.str("delivery_id"),
                  row.str("project_id") == projectId else { throw CocoaError(.fileReadCorruptFile) }
            links[id, default: []].append(source)
            if row.str("origin") == "dev_mock" { examples.insert(id) }
        }
        let decoder = JSONDecoder()
        try store.db.forEachRow("""
            SELECT item_id,kind,stone,content,attrs_json,verification,first_ts,last_ts
            FROM knowledge_items WHERE project_id = ?
            """, [.text(projectId)]) { r in
            guard let id = r.str("item_id"), let kind = r.str("kind"), let content = r.str("content"),
                  let stone = r.str("stone"), let verification = r.str("verification"),
                  let first = r.str("first_ts"), let last = r.str("last_ts") else { throw CocoaError(.fileReadCorruptFile) }
            let json = r.str("attrs_json") ?? "{}"
            let attrs = json == "{}" ? [:] : (try? decoder.decode([String: String].self, from: Data(json.utf8))) ?? [:]
            if (kind == "command" || kind == "error"), EditCapture.excludesCommand(tool: attrs["tool"], command: content) {
                return
            }
            let firstDate = ISOTime.date(first) ?? .distantPast
            out[id] = KnowledgeItem(itemId: id, kind: KnowledgeCandidate.Kind(rawValue: kind) ?? .requirement,
                                    stone: Stone(rawValue: stone) ?? .mind, content: content, attrs: attrs,
                                    verification: VerificationStatus(rawValue: verification) ?? .unknown,
                                    firstTs: firstDate, lastTs: first == last ? firstDate : ISOTime.date(last) ?? .distantPast,
                                    sources: (links.removeValue(forKey: id) ?? []).sorted(),
                                    isMock: examples.contains(id))
        }
        return out
    }

    func allocateSlug(root: String) throws -> String {
        let base = ProjectIdentity.slugBase(root: root)
        var n = 1
        while true {
            let s = n == 1 ? base : "\(base)-\(n)"
            let exists = FileManager.default.fileExists(atPath: brain.appendingPathComponent("wiki/projects/\(s).md").path)
            if try !store.slugTaken(s) && !exists { return s }
            n += 1
        }
    }

    func verifiedSnapshot(_ id: String, includes session: String) throws -> Bool {
        try verifiedSnapshot(id, includesAll: [session])
    }

    public func verifiedSnapshot(_ id: String, includesAll sessions: Set<String>) throws -> Bool {
        guard !sessions.isEmpty else { return false }
        let rows = try store.db.query("""
            SELECT r.session_key FROM snapshots n JOIN snapshot_ranges r ON r.snap_id=n.snap_id
            WHERE n.snap_id=? AND n.status='verified'
            """, [.text(id)])
        return sessions.isSubset(of: Set(rows.compactMap { $0.str("session_key") }))
    }

    public func snapshotStatus(_ snapId: String) throws -> String? {
        try store.db.query("SELECT status FROM snapshots WHERE snap_id = ?", [.text(snapId)]).first?.str("status")
    }
}
