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
        if scope.textMode == .scanned { return true }
        return event.payload["text"] == nil && event.payload["last_assistant_message"] == nil && event.payload["command"] == nil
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
