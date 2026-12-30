import Foundation
import Testing
@testable import InfinityCore

private struct PublicationLab {
    let root: String
    let brain: URL
    let store: Store
    let project: String
    let session = "codex:MOCK-journal"
    var full: Policy { Policy(projects: [.init(root: root)]) }
    var denied: Policy { Policy(projects: [.init(root: root)], sessionsDeny: [session]) }
    var page: URL { brain.appendingPathComponent("wiki/projects/mock-journal.md") }

    init() throws {
        let base = try #require(ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"])
        brain = URL(fileURLWithPath: base).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
        root = brain.appendingPathComponent("MOCK-journal").path
        project = ProjectIdentity.projectId(root: root)
        store = try Store(path: brain.appendingPathComponent("memory.db").path)
    }

    func send(_ label: String = "MOCK-PRIVATE", sessionId: String = "MOCK-journal") throws {
        try store.insert(CommonEvent(agentType: .codex, sessionId: sessionId, projectId: project, projectRoot: root,
            eventType: .promptSubmitted, origin: .devMock, sourceName: "MOCK", payload: ["text": label],
            verification: .userStated))
    }

    func interrupted() throws -> SnapCoordinator {
        let coordinator = SnapCoordinator(store: store, brain: brain)
        coordinator.hooks.fault = { if $0 == .afterCommitBeforePublish { throw SimulatedCrash() } }
        #expect(throws: SimulatedCrash.self) {
            try coordinator.snap(projectId: project, publicationPolicy: full)
        }
        return SnapCoordinator(store: store, brain: brain)
    }
}

@Test func heldGenerationCannotBypassCurrentPermissionsOnRetry() throws {
    let lab = try PublicationLab()
    try lab.send()
    let coordinator = try lab.interrupted()
    let outcome = try coordinator.snap(projectId: lab.project, sessionKeys: [], publicationPolicy: lab.denied)
    #expect(outcome.status == .failed)
    #expect(!FileManager.default.fileExists(atPath: lab.page.path))
    #expect(try coordinator.heldSnapshots(projectId: lab.project) == 1)
    // 보류된 공개를 마친 뒤 요청 범위가 비어 있으므로 별도의 새 스냅은 없다.
    #expect(try coordinator.snap(projectId: lab.project, sessionKeys: [], publicationPolicy: lab.full).status == .noop)
    #expect(try coordinator.heldSnapshots(projectId: lab.project) == 0)
    #expect(try String(contentsOf: lab.page, encoding: .utf8).contains("MOCK-PRIVATE"))
    #expect(try lab.store.db.query("SELECT snap_id FROM snapshots").count == 1)
}

@Test func recoveryReadsTheLatestPolicyAndChecksHistoricalContributors() throws {
    let lab = try PublicationLab()
    try lab.send()
    let first = SnapCoordinator(store: lab.store, brain: lab.brain)
    #expect(try first.snap(projectId: lab.project, publicationPolicy: lab.full).status == .verified)
    let original = try Data(contentsOf: lab.page)
    try lab.send("MOCK-NEXT", sessionId: "MOCK-second")
    let restart = try lab.interrupted()
    var active: Policy?
    restart.publicationPolicyReader = {
        guard let active else { throw Policy.LoadError.unreadable }
        return active
    }
    var metadata = lab.full
    metadata.projects[0].textMode = .metadataOnly
    var limited = lab.full
    limited.projects[0].mode = .listedSessions
    limited.projects[0].allowedSessions = ["codex:MOCK-second"]
    var disabled = lab.full
    disabled.projects[0].wiki = false
    for state: Policy? in [nil, Policy(), lab.denied, limited, metadata, disabled] {
        active = state
        try restart.recover()
        #expect(try Data(contentsOf: lab.page) == original)
        #expect(try restart.heldSnapshots(projectId: lab.project) == 1)
        #expect(restart.recoveryNotes.contains(where: { $0.contains("권한") }))
    }
    active = lab.full
    try restart.recover()
    #expect(try restart.heldSnapshots(projectId: lab.project) == 0)
    #expect(try String(contentsOf: lab.page, encoding: .utf8).contains("MOCK-NEXT"))
    #expect(try lab.store.db.query("SELECT snap_id FROM snapshots WHERE status='verified'").count == 2)
}

@Test(arguments: [true, false])
func revocationWhileSavingBeforeCommitOrRename(beforeCommit: Bool) throws {
    let lab = try PublicationLab()
    try lab.send()
    let coordinator = SnapCoordinator(store: lab.store, brain: lab.brain)
    var active = lab.full
    coordinator.publicationPolicyReader = { active }
    if beforeCommit {
        coordinator.hooks.fault = { if $0 == .afterPrepareBeforeCommit { active = lab.denied } }
    } else {
        coordinator.hooks.beforeSwap = { _ in active = lab.denied }
    }
    let result = try coordinator.snap(projectId: lab.project, publicationPolicy: lab.full)
    #expect(result.status == .failed && result.error?.contains("권한") == true)
    #expect(!FileManager.default.fileExists(atPath: lab.page.path))
    #expect(try coordinator.heldSnapshots(projectId: lab.project) == (beforeCommit ? 0 : 1))
    #expect(try lab.store.sessions().first?.unsnappedCount == (beforeCommit ? 1 : 0))
    active = lab.full
    coordinator.hooks = SnapHooks()
    try coordinator.recover()
    if beforeCommit { #expect(try coordinator.snap(projectId: lab.project).status == .verified) }
    #expect(try String(contentsOf: lab.page, encoding: .utf8).contains("MOCK-PRIVATE"))
    #expect(try lab.store.db.query("SELECT snap_id FROM snapshots").count == 1)
}

@Test(arguments: [true, false])
func revokedConflictResolutionDoesNotChangeTheUserFileOrJournal(archive: Bool) throws {
    let lab = try PublicationLab()
    try lab.send()
    let coordinator = SnapCoordinator(store: lab.store, brain: lab.brain)
    let edited = Data("MOCK-EXTERNAL".utf8)
    #expect(try coordinator.snap(projectId: lab.project, publicationPolicy: lab.full).status == .verified)
    try edited.write(to: lab.page)
    try lab.send("MOCK-next", sessionId: "MOCK-second")
    let save = try coordinator.snap(projectId: lab.project, publicationPolicy: lab.full)
    #expect(save.status == .needsAttention)
    let conflict = try #require(coordinator.publicationConflicts().first)
    coordinator.publicationPolicyReader = { lab.denied }
    #expect(throws: ContextError.denied) {
        if archive { _ = try coordinator.archiveEditAndRepublish(conflict) }
        else { _ = try coordinator.keepUserFile(conflict) }
    }
    #expect(try Data(contentsOf: lab.page) == edited)
    #expect(try lab.store.db.query("SELECT path FROM edit_repairs").isEmpty)
    #expect(try coordinator.publicationConflicts() == [conflict])
}

@Test(arguments: [false, true])
func aDifferentProjectWaitsWithoutLearningTheRevokedProjectPath(afterFirstFile: Bool) throws {
    let lab = try PublicationLab()
    try lab.send()
    let other = Policy.Project(root: lab.brain.appendingPathComponent("MOCK-other").path)
    let otherID = ProjectIdentity.projectId(root: other.root)
    try lab.store.insert(CommonEvent(agentType: .codex, sessionId: "MOCK-other", projectId: otherID,
        projectRoot: other.root, eventType: .promptSubmitted, origin: .devMock, sourceName: "MOCK",
        payload: ["text": "MOCK-SECOND"], verification: .userStated))
    let coordinator = SnapCoordinator(store: lab.store, brain: lab.brain)
    coordinator.disposeErased = ErasedFiles.move(into: lab.brain.appendingPathComponent("MOCK-trash"))
    var full = lab.full
    full.projects.append(other)
    var active = full
    coordinator.publicationPolicyReader = { active }
    coordinator.hooks.fault = { point in
        if point == (afterFirstFile ? .betweenPublishFiles : .afterCommitBeforePublish) {
            active = Policy(projects: [other])
        }
    }
    #expect(try coordinator.snap(projectId: lab.project).status == .failed)
    coordinator.hooks = SnapHooks()
    try coordinator.recover()
    let result = try coordinator.snap(projectId: otherID)
    #expect(result.status == .waiting && result.waitingForProject == nil)
    #expect(throws: EraseError.waiting(nil)) { try coordinator.erase(projectId: otherID) }
    #expect(try lab.store.sessions().first { $0.projectId == otherID }?.unsnappedCount == 1)
    #expect(FileManager.default.fileExists(atPath: lab.page.path) == afterFirstFile)
    #expect(!FileManager.default.fileExists(atPath: lab.brain.appendingPathComponent("handoffs/mock-journal/latest.md").path))
    active = full
    try coordinator.recover()
    #expect(try coordinator.snap(projectId: otherID).status == .verified)
    let a = try String(contentsOf: lab.page, encoding: .utf8)
    let b = try String(contentsOf: lab.brain.appendingPathComponent("wiki/projects/mock-other.md"), encoding: .utf8)
    #expect(a.contains("MOCK-PRIVATE") && !a.contains("MOCK-SECOND"))
    #expect(b.contains("MOCK-SECOND") && !b.contains("MOCK-PRIVATE"))
    #expect(try lab.store.db.query("SELECT snap_id FROM snapshots WHERE status='verified'").count == 2)
}
