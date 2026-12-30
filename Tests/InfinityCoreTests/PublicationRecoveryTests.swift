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

/// A의 공개가 권한 철회로 보류된 동안 B는 저장하고 지울 수 있어야 한다. 그동안 공용 색인·로그에 A의 새 세대가
/// 나타나지 않고, A가 나중에 복구돼도 B가 공용 문서에서 사라지지 않는다.
private struct TwoProjects {
    let lab: PublicationLab
    let other: Policy.Project
    let otherID: String
    let coordinator: SnapCoordinator
    let full: Policy
    var index: URL { lab.brain.appendingPathComponent("wiki/index.md") }
    var log: URL { lab.brain.appendingPathComponent("wiki/log.md") }
    var otherPage: URL { lab.brain.appendingPathComponent("wiki/projects/mock-other.md") }

    init() throws {
        lab = try PublicationLab()
        other = Policy.Project(root: lab.brain.appendingPathComponent("MOCK-other").path)
        otherID = ProjectIdentity.projectId(root: other.root)
        coordinator = SnapCoordinator(store: lab.store, brain: lab.brain)
        coordinator.disposeErased = ErasedFiles.move(into: lab.brain.appendingPathComponent("MOCK-trash"))
        var both = lab.full
        both.projects.append(other)
        full = both
    }

    func sendOther(_ label: String, session: String = "MOCK-other") throws {
        try lab.store.insert(CommonEvent(agentType: .codex, sessionId: session, projectId: otherID,
            projectRoot: other.root, eventType: .promptSubmitted, origin: .devMock, sourceName: "MOCK",
            payload: ["text": label], verification: .userStated))
    }

    func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
    func verified() throws -> Int { try lab.store.db.query("SELECT snap_id FROM snapshots WHERE status='verified'").count }
}

@Test(arguments: [false, true])
func aDifferentProjectSavesWhileARevokedProjectIsHeld(afterFirstFile: Bool) throws {
    let two = try TwoProjects()
    let lab = two.lab, coordinator = two.coordinator
    try lab.send()
    try two.sendOther("MOCK-SECOND")
    var active = two.full
    coordinator.publicationPolicyReader = { active }
    coordinator.hooks.fault = { point in
        if point == (afterFirstFile ? .betweenPublishFiles : .afterCommitBeforePublish) {
            active = Policy(projects: [two.other])
        }
    }
    #expect(try coordinator.snap(projectId: lab.project).status == .failed)
    coordinator.hooks = SnapHooks()
    try coordinator.recover()
    let heldPage = afterFirstFile ? try Data(contentsOf: lab.page) : nil

    // B는 A의 권한이 돌아오기를 기다리지 않는다. 응답과 공용 문서에 A의 경로나 새 세대가 없다.
    let result = try coordinator.snap(projectId: two.otherID)
    #expect(result.status == .verified && result.waitingForProject == nil && result.conflicts.isEmpty)
    #expect(try lab.store.sessions().first { $0.projectId == two.otherID }?.unsnappedCount == 0)
    #expect(try coordinator.heldSnapshots(projectId: lab.project) == 1)
    #expect(try two.text(two.otherPage).contains("MOCK-SECOND"))
    for page in [two.index, two.log] {
        let shared = try two.text(page)
        #expect(shared.contains("mock-other") && !shared.contains("mock-journal") && !shared.contains("MOCK-journal"))
    }
    // A의 보류 상태와 이미 나간 파일은 그대로다. 새 본문은 더 나가지 않았다.
    #expect((try? Data(contentsOf: lab.page)) == heldPage)
    #expect(!FileManager.default.fileExists(atPath: lab.brain.appendingPathComponent("handoffs/mock-journal/latest.md").path))
    try coordinator.recover()
    #expect(try coordinator.heldSnapshots(projectId: lab.project) == 1 && two.verified() == 1)

    // 보류 중에도 B는 계속 저장된다.
    try two.sendOther("MOCK-THIRD", session: "MOCK-other-2")
    #expect(try coordinator.snap(projectId: two.otherID).status == .verified)

    // A의 권한이 돌아오면 원래 세대가 한 번만 공개되고, 공용 문서에는 두 프로젝트가 모두 남는다.
    active = two.full
    try coordinator.recover()
    #expect(try coordinator.heldSnapshots(projectId: lab.project) == 0 && two.verified() == 3)
    let a = try two.text(lab.page), b = try two.text(two.otherPage)
    #expect(a.contains("MOCK-PRIVATE") && !a.contains("MOCK-SECOND") && !a.contains("MOCK-THIRD"))
    #expect(b.contains("MOCK-SECOND") && b.contains("MOCK-THIRD") && !b.contains("MOCK-PRIVATE"))
    let index = try two.text(two.index), log = try two.text(two.log)
    #expect(index.contains("(projects/mock-journal.md)") && index.contains("(projects/mock-other.md)"))
    #expect(log.components(separatedBy: "snap | mock-other |").count == 3)
    #expect(log.components(separatedBy: "snap | mock-journal |").count == 2)
    #expect(try coordinator.publicationConflicts().isEmpty)
    // 그 뒤의 저장도 평소와 같다.
    try lab.send("MOCK-LATER", sessionId: "MOCK-later")
    #expect(try coordinator.snap(projectId: lab.project).status == .verified)
    #expect(try two.text(two.index).contains("(projects/mock-other.md)"))
    #expect(try lab.store.db.query("SELECT path FROM publications WHERE state != 'done'").isEmpty)
}

@Test func erasingADifferentProjectDoesNotWaitForTheRevokedOneAndSurvivesItsRecovery() throws {
    let two = try TwoProjects()
    let lab = two.lab, coordinator = two.coordinator
    // A는 이미 한 번 공개됐고, 두 번째 세대가 보류된다.
    try lab.send("MOCK-FIRST")
    var active = two.full
    coordinator.publicationPolicyReader = { active }
    #expect(try coordinator.snap(projectId: lab.project).status == .verified)
    try two.sendOther("MOCK-SECOND")
    #expect(try coordinator.snap(projectId: two.otherID).status == .verified)
    try lab.send("MOCK-PRIVATE", sessionId: "MOCK-next")
    coordinator.hooks.fault = { if $0 == .afterCommitBeforePublish { active = Policy(projects: [two.other]) } }
    #expect(try coordinator.snap(projectId: lab.project).status == .failed)
    coordinator.hooks = SnapHooks()
    let before = try Data(contentsOf: lab.page)

    // B의 삭제는 A의 권한을 기다리지 않는다. 이미 공개된 A의 줄은 남고 보류된 세대의 줄은 없다.
    let erased = try coordinator.erase(projectId: two.otherID)
    #expect(erased.leftovers.isEmpty && !FileManager.default.fileExists(atPath: two.otherPage.path))
    var index = try two.text(two.index), log = try two.text(two.log)
    #expect(index.contains("(projects/mock-journal.md)") && !index.contains("mock-other"))
    #expect(log.components(separatedBy: "snap | mock-journal |").count == 2 && log.contains("erase |") && !log.contains("mock-other"))
    #expect(try Data(contentsOf: lab.page) == before && coordinator.heldSnapshots(projectId: lab.project) == 1)

    // A가 복구돼도 지운 B가 색인·로그에 되살아나지 않는다(보류된 세대의 낡은 사본에는 B가 있다).
    active = two.full
    try coordinator.recover()
    #expect(try coordinator.heldSnapshots(projectId: lab.project) == 0)
    #expect(try two.text(lab.page).contains("MOCK-PRIVATE"))
    index = try two.text(two.index); log = try two.text(two.log)
    #expect(index.contains("(projects/mock-journal.md)") && !index.contains("mock-other"))
    #expect(log.components(separatedBy: "snap | mock-journal |").count == 3 && log.contains("erase |") && !log.contains("mock-other"))
    #expect(try lab.store.db.query("SELECT path FROM publications WHERE state != 'done'").isEmpty)
}

@Test func anEditedSharedPageIsKeptWhenADifferentProjectSavesPastAHeldOne() throws {
    let two = try TwoProjects()
    let lab = two.lab, coordinator = two.coordinator
    var active = two.full
    coordinator.publicationPolicyReader = { active }
    try two.sendOther("MOCK-SECOND")
    #expect(try coordinator.snap(projectId: two.otherID).status == .verified)
    try lab.send()
    coordinator.hooks.fault = { if $0 == .afterCommitBeforePublish { active = Policy(projects: [two.other]) } }
    #expect(try coordinator.snap(projectId: lab.project).status == .failed)
    coordinator.hooks = SnapHooks()
    // 사용자가 색인을 직접 고쳤다. B의 저장은 그 파일을 덮어쓰지 않고 충돌로 알린다.
    let edited = Data("MOCK-EXTERNAL-INDEX".utf8)
    try edited.write(to: two.index)
    try two.sendOther("MOCK-THIRD", session: "MOCK-other-2")
    let save = try coordinator.snap(projectId: two.otherID)
    #expect(save.status == .needsAttention && save.conflicts.contains { $0.hasPrefix("wiki/index.md") })
    #expect(try Data(contentsOf: two.index) == edited)
    #expect(try two.text(two.otherPage).contains("MOCK-THIRD"))
    #expect(try !two.text(two.log).contains("mock-journal"))
}

/// 보류된 세대가 복구되면서 공용 문서를 새로 바꿔 놓은 직후(기록 전)에 앱이 꺼져도, 다시 켠 뒤 한 번만 공개되고
/// 그 뒤의 저장이 "외부 편집"으로 잘못 막히지 않는다.
@Test(arguments: ["wiki/index.md", "wiki/log.md"])
func aCrashWhileTheRecoveredGenerationRefreshesASharedPageIsNotMistakenForAnEdit(page: String) throws {
    let two = try TwoProjects()
    let lab = two.lab, coordinator = two.coordinator
    try lab.send()
    try two.sendOther("MOCK-SECOND")
    var active = two.full
    coordinator.publicationPolicyReader = { active }
    coordinator.hooks.fault = { if $0 == .afterCommitBeforePublish { active = Policy(projects: [two.other]) } }
    #expect(try coordinator.snap(projectId: lab.project).status == .failed)
    coordinator.hooks = SnapHooks()
    #expect(try coordinator.snap(projectId: two.otherID).status == .verified)

    active = two.full
    var swapped = false
    coordinator.hooks.beforeSwap = { if $0.path.hasSuffix(page) { swapped = true } }
    coordinator.hooks.fault = { if $0 == .afterPublishRenameBeforeRecord, swapped { throw SimulatedCrash() } }
    #expect(throws: SimulatedCrash.self) { try coordinator.recover() }
    #expect(swapped)
    #expect(try coordinator.heldSnapshots(projectId: lab.project) == 1)

    let restarted = SnapCoordinator(store: lab.store, brain: lab.brain)
    restarted.publicationPolicyReader = { active }
    try restarted.recover()
    #expect(try restarted.heldSnapshots(projectId: lab.project) == 0 && two.verified() == 2)
    #expect(try restarted.publicationConflicts().isEmpty)
    let index = try two.text(two.index), log = try two.text(two.log)
    #expect(index.contains("(projects/mock-journal.md)") && index.contains("(projects/mock-other.md)"))
    #expect(log.components(separatedBy: "snap | mock-other |").count == 2)
    #expect(log.components(separatedBy: "snap | mock-journal |").count == 2)
    // 기록이 실제 파일과 같아야 다음 저장이 충돌 없이 끝난다.
    for path in ["wiki/index.md", "wiki/log.md"] {
        let row = try #require(lab.store.db.query("SELECT published_sha, state FROM publications WHERE path = ?", [.text(path)]).first)
        let file = try Data(contentsOf: lab.brain.appendingPathComponent(path))
        #expect(row.str("state") == "done" && row.str("published_sha") == Hashing.sha256Hex(file))
    }
    try two.sendOther("MOCK-THIRD", session: "MOCK-other-2")
    let next = try restarted.snap(projectId: two.otherID)
    #expect(next.status == .verified && next.conflicts.isEmpty)
    try lab.send("MOCK-LATER", sessionId: "MOCK-later")
    #expect(try restarted.snap(projectId: lab.project).status == .verified)
}

/// 보류된 프로젝트가 둘이어도 세 번째 프로젝트는 저장하고, 권한이 돌아오는 순서와 상관없이 셋 다 공용 문서에 남는다.
/// 한 번도 공개된 적 없는 보류 프로젝트의 이름·경로·본문은 그동안 만들어진 다른 프로젝트의 어떤 파일에도 없다.
@Test(arguments: [false, true])
func twoRevokedProjectsRecoverInEitherOrderWithoutLosingAnyone(thirdFirst: Bool) throws {
    let two = try TwoProjects()
    let lab = two.lab, coordinator = two.coordinator
    let third = Policy.Project(root: lab.brain.appendingPathComponent("MOCK-third").path)
    let thirdID = ProjectIdentity.projectId(root: third.root)
    var everyone = two.full
    everyone.projects.append(third)
    var active = everyone
    coordinator.publicationPolicyReader = { active }
    let onlyOther = Policy(projects: [two.other])

    try lab.send("MOCK-PRIVATE-A")
    coordinator.hooks.fault = { if $0 == .afterCommitBeforePublish { active = onlyOther } }
    #expect(try coordinator.snap(projectId: lab.project).status == .failed)
    try lab.store.insert(CommonEvent(agentType: .codex, sessionId: "MOCK-third", projectId: thirdID,
        projectRoot: third.root, eventType: .promptSubmitted, origin: .devMock, sourceName: "MOCK",
        payload: ["text": "MOCK-PRIVATE-C"], verification: .userStated))
    active = everyone
    coordinator.hooks.fault = { if $0 == .afterCommitBeforePublish { active = onlyOther } }
    // 세 번째 프로젝트의 저장도 A의 보류를 지나쳐 가다가 자신의 권한 철회로 보류된다.
    active = Policy(projects: [two.other, third])
    #expect(try coordinator.snap(projectId: thirdID).status == .failed)
    coordinator.hooks = SnapHooks()
    #expect(try coordinator.heldSnapshots(projectId: lab.project) == 1 && coordinator.heldSnapshots(projectId: thirdID) == 1)

    try two.sendOther("MOCK-SECOND")
    let saved = try coordinator.snap(projectId: two.otherID)
    #expect(saved.status == .verified && saved.waitingForProject == nil)
    let generation = try #require(saved.genDir)
    let made = try #require(FileManager.default.enumerator(at: generation, includingPropertiesForKeys: nil))
    var files = [two.index, two.log, two.otherPage]
    for case let url as URL in made where !url.hasDirectoryPath { files.append(url) }
    for url in files {
        let body = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        for hidden in ["MOCK-journal", "mock-journal", "MOCK-third", "mock-third", "MOCK-PRIVATE-A", "MOCK-PRIVATE-C"] {
            #expect(!body.contains(hidden), "\(url.lastPathComponent)에 보류된 프로젝트의 \(hidden)")
        }
    }

    active = Policy(projects: [two.other, thirdFirst ? third : .init(root: lab.root)])
    try coordinator.recover()
    #expect(try two.verified() == 2)
    #expect(try coordinator.heldSnapshots(projectId: thirdFirst ? lab.project : thirdID) == 1)
    var index = try two.text(two.index)
    #expect(index.contains("(projects/mock-other.md)") && index.contains(thirdFirst ? "mock-third" : "mock-journal")
            && !index.contains(thirdFirst ? "mock-journal" : "mock-third"))
    active = everyone
    try coordinator.recover()
    #expect(try two.verified() == 3 && coordinator.publicationConflicts().isEmpty)
    index = try two.text(two.index)
    let log = try two.text(two.log)
    for slug in ["mock-journal", "mock-other", "mock-third"] {
        #expect(index.contains("(projects/\(slug).md)"))
        #expect(log.components(separatedBy: "snap | \(slug) |").count == 2)
    }
    #expect(try lab.store.db.query("SELECT path FROM publications WHERE state != 'done'").isEmpty)
}

/// 본문 저장을 끄기 전에 받은 문장이 아직 스냅되지 않았을 때: 어떤 파일에도 나가지 않고 원장에만 남으며,
/// 사용자는 어디에 남았고 무엇을 하면 되는지 듣는다. 다시 허용하면 한 번만 저장되고, 지우면 원장에서도 없어진다.
@Test(arguments: [false, true])
func aBodyReceivedBeforeTextWasTurnedOffStaysInTheLedgerUntilAllowedOrErased(erase: Bool) throws {
    let lab = try PublicationLab()
    let coordinator = SnapCoordinator(store: lab.store, brain: lab.brain)
    coordinator.disposeErased = ErasedFiles.move(into: lab.brain.appendingPathComponent("MOCK-trash"))
    var active = lab.full
    coordinator.publicationPolicyReader = { active }
    try lab.send("MOCK-FIRST")
    #expect(try coordinator.snap(projectId: lab.project).status == .verified)
    let published = try Data(contentsOf: lab.page)
    try lab.send("MOCK-PRIVATE-WAITING", sessionId: "MOCK-second")
    active = Policy(projects: [.init(root: lab.root, textMode: .metadataOnly)])

    func copies() throws -> Int {
        var n = 0
        for folder in ["wiki", "handoffs", "snapshots", "raw"] {
            guard let walk = FileManager.default.enumerator(at: lab.brain.appendingPathComponent(folder), includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walk where !url.hasDirectoryPath {
                if String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("MOCK-PRIVATE-WAITING") { n += 1 }
            }
        }
        return n
    }
    // 다시 켜 보고 재시도해도 같은 결과다. 이미 공개된 문서는 자동으로 지우거나 덮어쓰지 않는다.
    for _ in 0..<2 {
        let held = try coordinator.snap(projectId: lab.project)
        #expect(held.status == .failed && held.error == SnapCoordinator.heldBeforeSaving)
        try SnapCoordinator(store: lab.store, brain: lab.brain).recover()
    }
    #expect(SnapCoordinator.heldBeforeSaving.contains("원장에만") && SnapCoordinator.heldBeforeSaving.contains("기록 지우기"))
    #expect(try copies() == 0 && Data(contentsOf: lab.page) == published)
    #expect(try lab.store.db.query("SELECT snap_id FROM snapshots").count == 1)
    #expect(try lab.store.db.query("SELECT delivery_id FROM events WHERE instr(event_json, 'MOCK-PRIVATE-WAITING') > 0").count == 1)
    #expect(try coordinator.context(project: .init(root: lab.root, textMode: .metadataOnly), policy: active,
                                    query: "MOCK-PRIVATE-WAITING").entries.isEmpty)

    if erase {
        _ = try coordinator.erase(projectId: lab.project)
        #expect(try lab.store.db.query("SELECT delivery_id FROM events").isEmpty)
        #expect(try copies() == 0)
    } else {
        active = lab.full
        #expect(try coordinator.snap(projectId: lab.project).status == .verified)
        #expect(try coordinator.snap(projectId: lab.project).status == .noop)
        #expect(try String(contentsOf: lab.page, encoding: .utf8).contains("MOCK-PRIVATE-WAITING"))
        #expect(try lab.store.db.query("SELECT delivery_id FROM events WHERE instr(event_json, 'MOCK-PRIVATE-WAITING') > 0").count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.brain.appendingPathComponent("raw/codex/MOCK-second").path).count == 1)
        #expect(try lab.store.db.query("SELECT snap_id FROM snapshots").count == 2)
    }
}

/// 보류됐던 세대가 공용 색인을 새로 바꿔 넣는 바로 그 순간 사용자가 색인을 고쳤다면, 그 편집은 보존되고
/// 사용자는 두 가지 처리(내 파일 유지, 편집본 보관 후 다시 공개) 어느 쪽으로도 충돌을 끝낼 수 있다.
@Test(arguments: [false, true])
func anEditRacingTheRecoveredSharedPageIsPreservedAndCanBeResolved(archive: Bool) throws {
    let two = try TwoProjects()
    let lab = two.lab, coordinator = two.coordinator
    try lab.send()
    try two.sendOther("MOCK-SECOND")
    var active = two.full
    coordinator.publicationPolicyReader = { active }
    coordinator.hooks.fault = { if $0 == .afterCommitBeforePublish { active = Policy(projects: [two.other]) } }
    #expect(try coordinator.snap(projectId: lab.project).status == .failed)
    coordinator.hooks = SnapHooks()
    #expect(try coordinator.snap(projectId: two.otherID).status == .verified)

    active = two.full
    let edited = Data("MOCK-EXTERNAL-INDEX".utf8)
    coordinator.hooks.beforeSwap = { url in
        if url.path.hasSuffix("wiki/index.md") { try? edited.write(to: url) }
    }
    try coordinator.recover()
    coordinator.hooks = SnapHooks()
    #expect(try coordinator.heldSnapshots(projectId: lab.project) == 1)
    let conflict = try #require(coordinator.publicationConflicts().first)
    #expect(conflict.path == "wiki/index.md" && conflict.detail.hasPrefix("external_edit_preserved:"))
    let preserved = URL(fileURLWithPath: String(conflict.detail.dropFirst("external_edit_preserved:".count)))
    #expect(try Data(contentsOf: preserved) == edited)

    let resolved = archive ? try coordinator.archiveEditAndRepublish(conflict) : try coordinator.keepUserFile(conflict)
    #expect(resolved.status == .verified)
    try coordinator.recover()
    #expect(try coordinator.publicationConflicts().isEmpty && coordinator.heldSnapshots(projectId: lab.project) == 0)
    // 편집본은 사라지지 않았다.
    var found = false
    let walk = try #require(FileManager.default.enumerator(at: lab.brain.appendingPathComponent(".inotch"), includingPropertiesForKeys: nil))
    for case let url as URL in walk where !url.hasDirectoryPath {
        if (try? Data(contentsOf: url)) == edited { found = true }
    }
    #expect(found)
    try two.sendOther("MOCK-THIRD", session: "MOCK-other-2")
    #expect(try coordinator.snap(projectId: two.otherID).status == .verified)
}

/// 세대 폴더에는 그 스냅의 로그 줄만 들어간다(전체 로그 사본이 세대마다 쌓이지 않는다). 공개된 로그는 전체다.
/// 전체 사본을 가진 이전 버전의 세대도 그대로 복구된다.
@Test func aGenerationKeepsOnlyItsOwnLogLineAndThePublishedLogIsWhole() throws {
    let two = try TwoProjects()
    let lab = two.lab, coordinator = two.coordinator
    var sizes: [Int] = []
    for i in 0..<6 {
        try lab.send("MOCK-\(i)", sessionId: "MOCK-s\(i)")
        let saved = try coordinator.snap(projectId: lab.project)
        #expect(saved.status == .verified)
        try two.sendOther("MOCK-o\(i)", session: "MOCK-o\(i)")
        #expect(try coordinator.snap(projectId: two.otherID).status == .verified)
        let own = try two.text(try #require(saved.genDir).appendingPathComponent("log.md"))
        let id = try #require(saved.snapId)
        #expect(own.components(separatedBy: "snap |").count == 2 && own.contains(id) && !own.contains("mock-other"))
        sizes.append(own.utf8.count)
    }
    #expect(Set(sizes).count == 1)
    let log = try two.text(two.log)
    #expect(log.components(separatedBy: "snap | mock-journal |").count == 7 && log.components(separatedBy: "snap | mock-other |").count == 7)
    #expect(try lab.store.db.query("SELECT path FROM publications WHERE state != 'done'").isEmpty)

    // 이전 버전의 세대: 전체 로그 사본을 갖고 공개 전에 중단됐다. 다시 켜면 그대로 공개된다.
    try lab.send("MOCK-OLD", sessionId: "MOCK-old")
    coordinator.hooks.fault = { if $0 == .afterCommitBeforePublish { throw SimulatedCrash() } }
    #expect(throws: SimulatedCrash.self) { try coordinator.snap(projectId: lab.project) }
    let row = try #require(lab.store.db.query("SELECT snap_id, gen_dir FROM snapshots WHERE status='committed'").first)
    let dir = lab.brain.appendingPathComponent("snapshots").appendingPathComponent(try #require(row.str("gen_dir")))
    let whole = try coordinator.sharedPages(generation: try #require(row.str("snap_id"))).log
    var manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: dir.appendingPathComponent("manifest.json")))
    let at = try #require(manifest.files.firstIndex { $0.gen == "log.md" })
    manifest.files[at] = .init(gen: "log.md", target: "wiki/log.md", sha: Hashing.sha256Hex(whole))
    try whole.write(to: dir.appendingPathComponent("log.md"))
    let encoded = try JSONEncoder().encode(manifest)
    try encoded.write(to: dir.appendingPathComponent("manifest.json"))
    try lab.store.db.run("UPDATE snapshots SET manifest_sha=? WHERE snap_id=?", [.text(Hashing.sha256Hex(encoded)), .text(row.str("snap_id")!)])
    let restarted = SnapCoordinator(store: lab.store, brain: lab.brain)
    try restarted.recover()
    #expect(try restarted.heldSnapshots(projectId: lab.project) == 0 && restarted.publicationConflicts().isEmpty)
    #expect(try Data(contentsOf: two.log) == whole)
}

/// 지우기는 그 프로젝트의 스냅이 공용 문서를 바꾸며 보존해 둔 이전 사본("<스냅>+<해시>" 폴더)도 함께 치운다.
/// 남겨 두면 지운 프로젝트의 이름이 든 예전 로그가 브레인에 남는다.
@Test func erasingAlsoGathersTheSharedPageCopiesItsSnapshotsSetAside() throws {
    let two = try TwoProjects()
    let lab = two.lab, coordinator = two.coordinator
    for i in 0..<2 {
        try lab.send("MOCK-\(i)", sessionId: "MOCK-s\(i)")
        #expect(try coordinator.snap(projectId: lab.project).status == .verified)
        try two.sendOther("MOCK-o\(i)", session: "MOCK-o\(i)")
        #expect(try coordinator.snap(projectId: two.otherID).status == .verified)
    }
    _ = try coordinator.erase(projectId: lab.project)
    _ = try coordinator.erase(projectId: two.otherID)
    var left: [String] = []
    if let walk = FileManager.default.enumerator(at: lab.brain.appendingPathComponent(".inotch/displaced"), includingPropertiesForKeys: nil) {
        for case let url as URL in walk where !url.hasDirectoryPath { left.append(url.lastPathComponent) }
    }
    #expect(left.isEmpty)
    #expect(try !two.text(two.log).contains("mock-") && !two.text(two.index).contains("mock-"))
}
