import Foundation

public struct PublicationConflict: Identifiable, Equatable {
    public var id: String { path }
    public let path: String
    public let snap: String
    public let detail: String
}

public extension SnapCoordinator {
    /// Snapshots of this project that are saved in the ledger but have not, or not wholly, reached the wiki.
    func heldSnapshots(projectId: String) throws -> Int {
        Int(try store.db.query("SELECT count(*) AS n FROM snapshots WHERE project_id=? AND status IN ('committed','needs_attention')",
                               [.text(projectId)]).first?.int("n") ?? 0)
    }

    func publicationConflicts() throws -> [PublicationConflict] {
        try store.db.query("""
            SELECT path,coalesce(pending_snap,published_snap) AS snap,detail FROM publications
            WHERE state='conflict' ORDER BY path
            """).map { PublicationConflict(path: $0.str("path")!, snap: $0.str("snap")!, detail: $0.str("detail") ?? "") }
    }

    /// The user explicitly takes ownership of this fixed path. Generation files remain independently verified.
    func keepUserFile(_ conflict: PublicationConflict) throws -> SnapResult {
        try store.locked {
            guard try publicationConflicts().contains(conflict) else { throw CocoaError(.fileReadUnknown) }
            _ = try authorizedGeneration(conflict.snap)
            try retainDisplaced(conflict)
            try store.db.run("""
                UPDATE publications SET state='local_only',detail='user_kept_fixed_path',published_sha=NULL,
                    published_snap=NULL,pending_snap=NULL,pending_sha=NULL
                WHERE path=? AND state='conflict'
                """, [.text(conflict.path)])
            return try publishAndVerify(snapId: conflict.snap)
        }
    }
}

extension SnapCoordinator {
    private func retainDisplaced(_ conflict: PublicationConflict) throws {
        if conflict.detail.hasPrefix("external_edit_preserved:") {
            var rel = conflict.snap + "/" + conflict.path
            // 공용 문서를 원장에서 다시 만들어 공개한 경우 보존 자리는 "<스냅>+<해시>" 폴더다.
            // 기록된 자리가 이 브레인의 보존 폴더 안, 같은 스냅의 같은 경로일 때만 그 자리를 쓴다.
            let base = brain.appendingPathComponent(".inotch/displaced").path + "/"
            let recorded = String(conflict.detail.dropFirst("external_edit_preserved:".count))
            if recorded.hasPrefix(base), recorded.hasSuffix("/" + conflict.path) {
                let folder = String(recorded.dropFirst(base.count).dropLast(conflict.path.count + 1))
                let suffix = folder.dropFirst(conflict.snap.count + 1)
                if folder.hasPrefix(conflict.snap + "+"), !suffix.isEmpty, suffix.allSatisfy(\.isHexDigit) {
                    rel = folder + "/" + conflict.path
                }
            }
            let old = brain.appendingPathComponent(".inotch/displaced/" + rel)
            let keep = brain.appendingPathComponent(".inotch/kept-edits/" + rel)
            try FileManager.default.createDirectory(at: keep.deletingLastPathComponent(), withIntermediateDirectories: true)
            if renamex_np(old.path, keep.path, UInt32(RENAME_EXCL)) != 0 {
                guard errno == ENOENT && FileManager.default.fileExists(atPath: keep.path) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
        }
    }
}

public extension SnapCoordinator {
    /// Journal the user's choice before moving any bytes. Only an exclusive rename may move an edit.
    func archiveEditAndRepublish(_ conflict: PublicationConflict) throws -> SnapResult {
        try store.locked {
            guard try publicationConflicts().contains(conflict) else { throw CocoaError(.fileReadUnknown) }
            _ = try authorizedGeneration(conflict.snap)
            let target = brain.appendingPathComponent(conflict.path)
            let archive = target.deletingPathExtension().lastPathComponent + ".edited-" + UUID().uuidString + "." + target.pathExtension
            try retainDisplaced(conflict)
            try store.db.run("""
                INSERT OR IGNORE INTO edit_repairs(path,snap_id,archive,expected) VALUES (?,?,?,?)
                """, [.text(conflict.path), .text(conflict.snap), .text(archive), .opt(Publisher.sha(target))])
            return try publishAndVerify(snapId: conflict.snap)
        }
    }
}

extension SnapCoordinator {
    func finishEditRepairs(manifest: Manifest, generation: URL) throws {
        for row in try store.db.query("SELECT * FROM edit_repairs WHERE snap_id=?", [.text(manifest.snapId)]) {
            guard let path = row.str("path"), let name = row.str("archive"), !name.contains("/"),
                  let entry = manifest.files.first(where: { $0.target == path }),
                  Publisher.sha(generation.appendingPathComponent(entry.gen)) == entry.sha else { throw CocoaError(.fileReadCorruptFile) }
            let target = brain.appendingPathComponent(path)
            let archive = target.deletingLastPathComponent().appendingPathComponent(name)
            guard target.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path ==
                    brain.resolvingSymlinksInPath().appendingPathComponent(path).deletingLastPathComponent().standardizedFileURL.path
            else { throw CocoaError(.fileWriteNoPermission) }
            let fm = FileManager.default
            let current = Publisher.sha(target)
            if !fm.fileExists(atPath: archive.path), current != entry.sha, current != nil,
               current == row.str("expected") {
                let attributes = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard attributes.isRegularFile == true, attributes.isSymbolicLink == false,
                      renamex_np(target.path, archive.path, UInt32(RENAME_EXCL)) == 0 else { throw CocoaError(.fileWriteUnknown) }
                try hooks.fault?(.afterEditArchive)
            }
            // With a nil baseline a newer file created by an editor becomes a fresh conflict.
            try store.db.transaction {
                try store.db.run("""
                    UPDATE publications SET state='pending',published_sha=NULL,pending_snap=?,pending_sha=?,detail=NULL WHERE path=?
                    """, [.text(manifest.snapId), .text(entry.sha), .text(path)])
                try store.db.run("DELETE FROM edit_repairs WHERE path=?", [.text(path)])
            }
        }
    }
}
