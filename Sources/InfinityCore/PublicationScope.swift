import Foundation

/// 새 세대에 공개할 수 있는 근거를 제한한다. 원장에 이미 쌓인 사실과 결정은 지우지 않는다.
struct PublicationScope {
    private let policy: Policy?
    private let scope: Policy.Project?
    private let restricted: Bool

    init(policy: Policy?, root: String) throws {
        self.policy = policy
        guard let policy else {
            // 독립된 원장 검사와 개발용 렌더링에는 앱의 설정 파일이 없다.
            scope = nil
            restricted = false
            return
        }
        guard let project = policy.project(containing: root), project.root == root,
              project.wikiEnabled, project.excluded != true else { throw ContextError.denied }
        scope = project
        restricted = project.textMode == .metadataOnly || project.mode == .listedSessions || !policy.sessionsDeny.isEmpty
    }

    func permits(_ stored: StoredEvent) -> Bool {
        guard let policy, let scope else { return true }
        let event = stored.event
        guard event.projectRoot == scope.root, policy.permits(session: event.sessionKey, in: scope) else { return false }
        return scope.textMode == .scanned || !event.includesPublicationText
    }

    func limit(_ view: inout ProjectSnapshotView, events: [StoredEvent], generations: [String: Int64]) -> [StoredEvent] {
        guard restricted else { return events }
        let visible = events.filter(permits)
        let allowed = Set(visible.map { $0.event.deliveryId })
        view.items.removeAll { item in
            item.sources.isEmpty || !item.sources.allSatisfy(allowed.contains)
        }
        if scope?.textMode == .metadataOnly {
            view.decisions.removeAll()
        } else {
            // 일부 근거만 공개하면 철회한 결정을 다시 현재로 보이게 하거나 완료 상태가 달라진다.
            let links = DeclaredRun.index(decisions: view.decisions, events: events, generations: generations)
            let hidden = Set(view.decisions.filter { record in
                record.sources.isEmpty || !record.sources.allSatisfy(allowed.contains) ||
                links?[record.versionId]?.contains { !allowed.contains($0.run) } == true
            }.map { [$0.kind, $0.topicKey] })
            view.decisions.removeAll { hidden.contains([$0.kind, $0.topicKey]) }
        }
        return visible
    }
}

/// 위키·인계·원본 파일에 반영된 세션 범위. 세션 원문이나 이름을 매니페스트에 추가하지 않는다.
struct PublicationAccess: Codable {
    private let sessionHashes: [String]
    private let includesText: Bool

    init(events: [StoredEvent]) {
        let keys = Set(events.map { $0.event.sessionKey })
        sessionHashes = keys.map { Hashing.sha256Hex($0) }.sorted()
        includesText = events.contains { $0.event.includesPublicationText }
    }

    func allowed(by policy: Policy, root: String) -> Bool {
        guard let project = policy.project(containing: root), project.root == root,
              project.wikiEnabled, project.excluded != true, !sessionHashes.isEmpty,
              !includesText || project.textMode == .scanned else { return false }
        if !policy.sessionsDeny.isEmpty {
            let denied = Set(policy.sessionsDeny.map { Hashing.sha256Hex($0) })
            guard denied.isDisjoint(with: sessionHashes) else { return false }
        }
        if project.mode == .listedSessions {
            let allowed = Set((project.allowedSessions ?? policy.sessionsAllow).map { Hashing.sha256Hex($0) })
            guard sessionHashes.allSatisfy(allowed.contains) else { return false }
        }
        return true
    }
}

extension CommonEvent {
    static let publicationKeys: Set<String> = ["text", "last_assistant_message", "command"]
    var includesPublicationText: Bool {
        !Self.publicationKeys.isDisjoint(with: payload.keys)
    }
}

extension SnapCoordinator {
    /// 범위를 좁히기 전에 받아 둔 기록이 아직 저장되지 않았을 때. 어디에 남아 있고 무엇을 하면 되는지까지 알린다.
    public static let heldBeforeSaving = """
        현재 허용하지 않은 본문이나 세션의 기록이 포함된 스냅을 보류했습니다. 허용한 다른 세션은 따로 저장할 수 있습니다. \
        그 기록은 이 Mac의 원장에만 남아 있으며 위키·인계 문서·검색에는 나오지 않습니다. \
        다시 허용한 뒤 스냅하면 한 번만 저장됩니다. 메타데이터만 수집할 때 설정에서 허용한 세션의 미저장 본문만 버릴 수 있습니다. "기록 지우기"는 이 프로젝트의 기존 기록도 함께 지웁니다.
        """
    public static let publicationDenied = "현재 권한으로 이전 기록을 공개할 수 없습니다. 원본은 유지되며 권한 복원 후 다시 시도할 수 있습니다."

    /// 앱에서는 매번 디스크를 다시 읽는다. 설정을 읽을 수 없는 경우에도 복구를 허용하지 않는다.
    func currentPublicationPolicy(fallback: Policy?) throws -> Policy? {
        guard let read = publicationPolicyReader else { return fallback }
        do { return try read() }
        catch { throw ContextError.denied }
    }

    func checkPublication(_ access: PublicationAccess, root: String, fallback: Policy?) throws {
        guard let current = try currentPublicationPolicy(fallback: fallback) else { return }
        guard access.allowed(by: current, root: root) else { throw ContextError.denied }
    }

    /// 구버전은 공개 범위를 기록하지 않았다. 뒤에 쌓인 미저장 이벤트는 제외하고
    /// 해당 세대까지 커밋된 세션의 근거를 보수적으로 확인한다.
    func previousAccess(_ manifest: Manifest) throws -> PublicationAccess {
        if let access = manifest.access { return access }
        let rows = try store.db.query("""
            SELECT e.seq, e.session_key, e.delivery_id, e.project_id, e.event_json
            FROM snapshots n JOIN snapshot_ranges r ON n.snap_id = r.snap_id
            JOIN events e ON e.session_key = r.session_key AND e.seq > r.from_seq AND e.seq <= r.to_seq
            WHERE n.project_id = ? AND n.rowid <= (SELECT rowid FROM snapshots WHERE snap_id = ?)
            """, [.text(manifest.projectId), .text(manifest.snapId)])
        let events = try store.decodeEvents(rows)
        guard !events.isEmpty, events.allSatisfy({ $0.event.projectId == manifest.projectId }) else {
            throw ContextError.denied
        }
        return PublicationAccess(events: events)
    }
}
