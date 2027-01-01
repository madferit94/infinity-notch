import Foundation

/// 확인창을 열어 둔 사이 같은 수의 다른 기록으로 바뀔 수 있다. 본문 대신 행별 지문만 보관한다.
public struct PendingTextPlan: Equatable, Sendable {
    public let root: String
    fileprivate let rows: [Int64: String]
    public var count: Int { rows.count }
}

extension Store {
    public func previewTextDiscard(root: String, policyURL: URL) throws -> PendingTextPlan {
        try locked { try pendingText(root: root, policy: Policy.current(at: policyURL)) }
    }

    private func pendingText(root: String, policy: Policy) throws -> PendingTextPlan {
        guard let scope = policy.project(containing: root), scope.root == root,
              scope.textMode == .metadataOnly, scope.excluded != true else { throw ContextError.denied }
        var rows: [Int64: String] = [:]
        if let id = try projectId(root: root) {
            try db.forEachRow("""
                SELECT e.seq,e.delivery_id,e.project_id,e.session_key,e.event_json
                FROM sessions s JOIN events e ON e.session_key=s.session_key AND e.seq>s.last_snapped_seq
                WHERE s.project_id=? AND e.project_id=s.project_id
                AND NOT EXISTS (SELECT 1 FROM snapshot_ranges r WHERE r.session_key=e.session_key
                                AND e.seq>r.from_seq AND e.seq<=r.to_seq)
                """, [.text(id)]) { row in
                guard let item = try decodeEvents([row]).first, item.event.projectRoot == root,
                      let json = row.str("event_json") else { throw CocoaError(.fileReadCorruptFile) }
                if policy.permits(session: item.event.sessionKey, in: scope), item.event.includesPublicationText {
                    rows[item.seq] = Hashing.sha256Hex(json)
                }
            }
        }
        return PendingTextPlan(root: root, rows: rows)
    }

    public func discardText(_ plan: PendingTextPlan, policyURL: URL) throws {
        try locked {
            try Policy.withLockedPolicy(at: policyURL) { policy in
                try db.transaction {
                    guard plan.count > 0, try pendingText(root: plan.root, policy: policy) == plan else {
                        throw CocoaError(.fileWriteFileExists)
                    }
                    for seq in plan.rows.keys.sorted() {
                        guard let json = try db.query("SELECT event_json FROM events WHERE seq=?", [.int(seq)]).first?.str("event_json")
                        else { throw CocoaError(.fileReadCorruptFile) }
                        var event = try Spool.decoder.decode(CommonEvent.self, from: Data(json.utf8))
                        for key in CommonEvent.publicationKeys { event.payload.removeValue(forKey: key) }
                        let stripped = String(decoding: try Spool.encoder.encode(event), as: UTF8.self)
                        guard try db.run("""
                            UPDATE events SET event_json=?,payload_hash=?,dup_group_id=NULL,dup_status='none' WHERE seq=?
                            """, [.text(stripped), .text(event.payloadHash), .int(seq)]) == 1 else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        try db.run("DELETE FROM event_stones WHERE seq=?", [.int(seq)])
                        try indexStones(event: event, seq: seq)
                    }
                }
            }
        }
    }
}
