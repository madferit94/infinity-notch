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

private extension TwoProjects {
    func checkPublishedHashes() throws {
        for row in try lab.store.db.query("SELECT path,published_sha,state FROM publications WHERE published_sha IS NOT NULL") {
            let path = try #require(row.str("path"))
            #expect(Publisher.sha(lab.brain.appendingPathComponent(path)) == row.str("published_sha"), "\(path)")
        }
    }

    func copies(of marker: String, under directory: String) throws -> [URL] {
        guard let walk = FileManager.default.enumerator(at: lab.brain.appendingPathComponent(directory),
                                                        includingPropertiesForKeys: nil) else { return [] }
        var found: [URL] = []
        for case let url as URL in walk where !url.hasDirectoryPath {
            if String(decoding: try Data(contentsOf: url), as: UTF8.self).contains(marker) { found.append(url) }
        }
        return found
    }
}

/// 이전에 공개되지 않은 손상 세대를 '실패'로 전환해도 다른 프로젝트의 정상 이력으로 보이면 안 된다.
@Test func auditUnpublishedFailedGenerationStaysOutOfSharedHistory() throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    try lab.send()
    _ = try lab.interrupted()
    let row = try #require(lab.store.db.query("SELECT gen_dir FROM snapshots").first)
    let folder = lab.brain.appendingPathComponent("snapshots/" + (try #require(row.str("gen_dir"))))
    try Data("MOCK 손상".utf8).write(to: folder.appendingPathComponent("manifest.json"))
    c.publicationPolicyReader = { Policy(projects: [two.other]) }
    try c.recover()
    #expect(try lab.store.db.query("SELECT snap_id FROM snapshots WHERE status='failed'").count == 1)
    try two.sendOther("MOCK-B")
    let b = try c.snap(projectId: two.otherID)
    #expect(b.status == .verified)
    #expect(try !two.text(two.index).contains("mock-journal") && !two.text(two.log).contains("mock-journal"))
    let dir = try #require(b.genDir)
    #expect(try !two.text(dir.appendingPathComponent("index.md")).contains(lab.root))
    try two.checkPublishedHashes()
}

/// B가 이미 공개한 공용 파일을 사람이 고친 뒤 A가 복구되는 경우. 충돌의 주인은 B가 아니라 A다.
@Test(arguments: [false, true])
func auditSharedConflictBelongsToTheRecoveringProject(archive: Bool) throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    try lab.send()
    _ = try lab.interrupted()
    let held = try #require(lab.store.db.query("SELECT snap_id FROM snapshots").first?.str("snap_id"))
    var active = Policy(projects: [two.other])
    c.publicationPolicyReader = { active }
    try two.sendOther("MOCK-SECOND")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    let edit = Data("MOCK-EDIT-BEFORE-RECOVERY".utf8)
    try edit.write(to: two.log)
    active = two.full
    try c.recover()
    let conflict = try #require(c.publicationConflicts().first)
    #expect(conflict.snap == held)
    #expect(try Data(contentsOf: two.log) == edit)
    let done = try archive ? c.archiveEditAndRepublish(conflict) : c.keepUserFile(conflict)
    #expect(done.status == .verified)
    #expect(try c.heldSnapshots(projectId: lab.project) == 0 && two.verified() == 2)
    if archive {
        #expect(try two.text(two.log).contains("mock-journal") && two.text(two.log).contains("mock-other"))
        #expect(try two.copies(of: "MOCK-EDIT-BEFORE-RECOVERY", under: "wiki").count == 1)
    } else {
        #expect(try Data(contentsOf: two.log) == edit)
    }
    try two.checkPublishedHashes()
}

/// 사용자 편집이 아닌 앱 소유 공용 사본만 삭제 대상과 함께 이동한다.
@Test func auditErasingOnlyOneProjectDoesNotLeaveGeneratedSharedBackups() throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    try lab.send()
    #expect(try c.snap(projectId: lab.project).status == .verified)
    try two.sendOther("MOCK-B")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    try two.sendOther("MOCK-B2", session: "MOCK-B2")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    #expect(try !two.copies(of: "mock-journal", under: ".inotch/displaced").isEmpty)
    c.hooks.fault = { if $0 == .afterEraseCommit { throw SimulatedCrash() } }
    #expect(throws: SimulatedCrash.self) { try c.erase(projectId: lab.project) }
    c.hooks = SnapHooks()
    try c.recover()
    try c.recover()
    #expect(try two.copies(of: "mock-journal", under: ".inotch/displaced").isEmpty)
    #expect(try two.copies(of: "mock-journal", under: ".inotch/kept-edits").isEmpty)
    #expect(try two.text(two.log).contains("mock-other") && !two.text(two.index).contains("mock-journal"))
    #expect(try two.text(two.otherPage).contains("MOCK-B2"))
    try two.checkPublishedHashes()
}

/// 세대의 한 줄 로그 자체가 훼손되면 현재 원장으로 공용 파일을 만들 수 있어도 공개하면 안 된다.
@Test func auditDamagedSingleLineLogBlocksPublicationAndExport() throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    try two.sendOther("MOCK-B")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    let before = try Data(contentsOf: two.log)
    try lab.send()
    _ = try lab.interrupted()
    let row = try #require(lab.store.db.query("SELECT gen_dir FROM snapshots WHERE status='committed'").first)
    let folder = lab.brain.appendingPathComponent("snapshots/" + (try #require(row.str("gen_dir"))))
    try Data("MOCK-NOT-THE-SAVED-LOG".utf8).write(to: folder.appendingPathComponent("log.md"))
    try c.recover()
    #expect(try Data(contentsOf: two.log) == before)
    #expect(!FileManager.default.fileExists(atPath: lab.page.path))
    let destination = lab.brain.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    #expect(throws: CocoaError.self) {
        try ProjectExport.export(store: lab.store, brain: lab.brain, projectId: lab.project, to: destination)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
}

/// 세 프로젝트 보류 중 넷째 프로젝트 저장, 한 건 삭제 직후 중단, 역순 복구와 재시작을 대조한다.
@Test func auditThreeHeldProjectsAndInterleavedErase() throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    let scopes = (0...3).map { Policy.Project(root: lab.brain.appendingPathComponent("MOCK-Hold-\($0)").path) }
    let ids = scopes.map { ProjectIdentity.projectId(root: $0.root) }
    var allowed = Policy(projects: scopes)
    c.publicationPolicyReader = { allowed }
    for i in scopes.indices {
        try lab.store.insert(CommonEvent(agentType: .codex, sessionId: "MOCK-Hold-\(i)", projectId: ids[i],
            projectRoot: scopes[i].root, eventType: .promptSubmitted, origin: .devMock, sourceName: "MOCK",
            payload: ["text": "MOCK-SECRET-\(i)"], verification: .userStated))
        if i < 3 {
            c.hooks.fault = { if $0 == .afterCommitBeforePublish { allowed.projects.removeFirst() } }
            #expect(try c.snap(projectId: ids[i]).status == .failed)
        } else {
            c.hooks = SnapHooks()
            let saved = try c.snap(projectId: ids[i])
            #expect(saved.status == .verified)
            let dir = "snapshots/" + (try #require(saved.genDir)).lastPathComponent
            for j in 0..<3 {
                #expect(try c.heldSnapshots(projectId: ids[j]) == 1)
                for mark in ["mock-hold-\(j)", scopes[j].root, "MOCK-SECRET-\(j)"] {
                    #expect(try two.copies(of: mark, under: dir).isEmpty)
                    #expect(try two.copies(of: mark, under: "wiki").isEmpty)
                    #expect(try two.copies(of: mark, under: "handoffs").isEmpty)
                }
            }
        }
    }
    c.hooks.fault = { if $0 == .afterEraseCommit { throw SimulatedCrash() } }
    #expect(throws: SimulatedCrash.self) { try c.erase(projectId: ids[1]) }
    c.hooks = SnapHooks()
    for i in [2, 0] {
        allowed.projects.append(scopes[i])
        try c.recover()
        try two.checkPublishedHashes()
    }
    try c.recover()
    #expect(try two.verified() == 3)
    for file in [two.log, two.index] {
        let content = try two.text(file)
        for i in scopes.indices { #expect(content.contains("mock-hold-\(i)") == (i != 1)) }
    }
    #expect(try two.text(two.log).components(separatedBy: "erase |").count == 2)
}

@Test func auditMixedGenerationExportAndRestart() throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    try two.sendOther("MOCK-B")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    try lab.send()
    _ = try lab.interrupted()
    let row = try #require(lab.store.db.query("SELECT gen_dir, snap_id FROM snapshots WHERE status='committed'").first)
    let old = try #require(row.str("gen_dir")), id = try #require(row.str("snap_id"))
    let dir = lab.brain.appendingPathComponent("snapshots/" + old)
    let full = try c.sharedPages(generation: id).log
    let manifest = dir.appendingPathComponent("manifest.json")
    var m = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifest))
    let index = try #require(m.files.firstIndex { $0.gen == "log.md" })
    m.files[index].sha = Hashing.sha256Hex(full)
    m.access = nil
    let encoded = try JSONEncoder().encode(m)
    try full.write(to: dir.appendingPathComponent("log.md"))
    try encoded.write(to: manifest)
    try lab.store.db.run("UPDATE snapshots SET manifest_sha=? WHERE snap_id=?", [.text(Hashing.sha256Hex(encoded)), .text(id)])
    var active = Policy(projects: [two.other])
    c.publicationPolicyReader = { active }
    try two.sendOther("MOCK-B2", session: "MOCK-next")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    active = two.full
    try c.recover()
    try lab.send("MOCK-upgraded", sessionId: "MOCK-after")
    let current = try #require(c.snap(projectId: lab.project).genDir)
    let parent = lab.brain.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    let export = try ProjectExport.export(store: lab.store, brain: lab.brain, projectId: lab.project, to: parent)
    #expect(export.snapshots == 2 && export.skipped.isEmpty)
    let history = export.folder.appendingPathComponent("snapshots")
    #expect(try Data(contentsOf: history.appendingPathComponent(old + "/log.md")) == full)
    let recent = try two.text(history.appendingPathComponent(current.lastPathComponent + "/log.md"))
    #expect(recent.components(separatedBy: "snap |").count == 2 && !recent.contains("mock-other"))
    #expect(try two.text(two.log).components(separatedBy: "snap |").count == 5)
    try two.checkPublishedHashes()
}

/// 마지막으로 공용 경로를 예약했던 쪽만 지워도 먼저 보류한 쪽은 복구할 수 있어야 한다.
@Test func auditDeleteTheLastOfTwoNeverPublishedProjects() throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    try lab.send()
    _ = try lab.interrupted()
    try two.sendOther("MOCK-SECOND")
    var active = Policy(projects: [two.other])
    c.publicationPolicyReader = { active }
    c.hooks.fault = { if $0 == .afterCommitBeforePublish { active = Policy() } }
    #expect(try c.snap(projectId: two.otherID).status == .failed)
    c.hooks = SnapHooks()
    _ = try c.erase(projectId: two.otherID)
    active = lab.full
    try c.recover()
    #expect(try two.verified() == 1 && c.heldSnapshots(projectId: lab.project) == 0)
    for page in [two.index, two.log] {
        #expect(try two.text(page).contains("mock-journal") && !two.text(page).contains("mock-other"))
    }
    try two.checkPublishedHashes()
}

/// 세션별 스냅은 프로젝트 전체 스냅과 범위가 다르다. 다른 세션을 저장해도 보류 문장은 남아야 한다.
@Test func auditHeldCommandAndResponseCannotFollowAnAllowedSession() throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    let marker = "MOCK-HELD-BODY"
    for (event, payload) in [(EventType.toolStarted, ["command": marker, "tool_name": "Bash"]),
                             (.turnStopped, ["last_assistant_message": marker])] {
        try lab.store.insert(CommonEvent(agentType: .codex, sessionId: "MOCK-journal", projectId: lab.project,
            projectRoot: lab.root, eventType: event, origin: .devMock, sourceName: "MOCK",
            payload: payload, verification: .observed))
    }
    try lab.store.insert(CommonEvent(agentType: .claude, sessionId: "MOCK-meta", projectId: lab.project,
        projectRoot: lab.root, eventType: .sessionStarted, origin: .devMock, sourceName: "MOCK", payload: [:], verification: .observed))
    var active = Policy(projects: [.init(root: lab.root, textMode: .metadataOnly)])
    c.publicationPolicyReader = { active }
    #expect(try c.snap(projectId: lab.project).error == SnapCoordinator.heldBeforeSaving)
    let allowed = try c.snap(projectId: lab.project, sessionKeys: ["claude:MOCK-meta"])
    #expect(allowed.status == .verified)
    try c.recover()
    for folder in ["wiki", "handoffs", "snapshots", "raw", ".inotch"] {
        #expect(try two.copies(of: marker, under: folder).isEmpty)
    }
    #expect(try lab.store.db.query("SELECT seq FROM events WHERE instr(event_json, 'MOCK-HELD-BODY')>0").count == 2)
    active = lab.full
    #expect(try c.snap(projectId: lab.project).status == .verified)
    #expect(try c.snap(projectId: lab.project).status == .noop)
    #expect(try two.copies(of: marker, under: "raw").count == 1)
    try two.checkPublishedHashes()
}

@Test func auditEraseDoesNotReplaceAnEditedSharedLog() throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    try lab.send()
    #expect(try c.snap(projectId: lab.project).status == .verified)
    try two.sendOther("MOCK-B")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    let edited = try two.text(two.log) + "\nMOCK 외부 편집은 보존\n"
    try Data(edited.utf8).write(to: two.log)
    let result = try c.erase(projectId: lab.project)
    #expect(result.pagesLeftToUser == ["wiki/log.md"])
    #expect(try two.text(two.log) == edited)
    try two.checkPublishedHashes()
    try two.sendOther("MOCK-B2", session: "MOCK-post-erase")
    #expect(try c.snap(projectId: two.otherID).status == .needsAttention)
    let conflict = try #require(c.publicationConflicts().first)
    #expect(try c.archiveEditAndRepublish(conflict).status == .verified)
    #expect(try two.copies(of: "MOCK 외부 편집은 보존", under: "wiki").count == 1)
    #expect(try !two.text(two.log).contains("mock-journal"))
    try two.checkPublishedHashes()
}

@Test func auditUserPreservedSharedEditsDoNotExpireWithGeneratedCopies() throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    try lab.send()
    #expect(try c.snap(projectId: lab.project).status == .verified)
    try two.sendOther("MOCK-B")
    let custom = try two.text(two.log) + "MOCK 손으로 쓴 보존 기록"
    c.hooks.beforeSwap = { url in
        if url.path == two.log.path { try? Data(custom.utf8).write(to: url) }
    }
    #expect(try c.snap(projectId: two.otherID).status == .needsAttention)
    c.hooks = SnapHooks()
    let conflict = try #require(c.publicationConflicts().first)
    #expect(try c.archiveEditAndRepublish(conflict).status == .verified)
    _ = try c.erase(projectId: lab.project)
    c.now = { Date().addingTimeInterval(10 * 86400) }
    try c.recover()
    #expect(try two.copies(of: "MOCK 손으로 쓴 보존 기록", under: ".inotch/kept-edits").count == 1)
}

/// 공용 문서를 교체한 뒤 원장에 교체 결과를 쓰기 전에 중단되고, 재시작 전에 권한을 철회한다.
@Test(arguments: ["wiki/index.md", "wiki/log.md"])
func auditRevocationAfterSharedRenameBeforeReceipt(path: String) throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    var active = two.full
    c.publicationPolicyReader = { active }
    try two.sendOther("MOCK-prior")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    try lab.send()
    var swapped = false
    c.hooks.beforeSwap = { if $0.path.hasSuffix(path) { swapped = true } }
    c.hooks.fault = { if $0 == .afterPublishRenameBeforeRecord, swapped { throw SimulatedCrash() } }
    #expect(throws: SimulatedCrash.self) { try c.snap(projectId: lab.project) }
    c.hooks = SnapHooks()
    active = Policy(projects: [two.other])
    try c.recover()
    #expect(try c.heldSnapshots(projectId: lab.project) == 1)
    try two.sendOther("MOCK-next", session: "MOCK-B2")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    #expect(try c.publicationConflicts().isEmpty)
    #expect(try !two.text(two.index).contains("mock-journal") && !two.text(two.log).contains("mock-journal"))
    try two.checkPublishedHashes()
    active = two.full
    try c.recover()
    #expect(try two.verified() == 3 && c.publicationConflicts().isEmpty)
    #expect(try two.text(two.log).components(separatedBy: "snap | mock-other |").count == 3)
    try two.checkPublishedHashes()
}

/// 지우기 도중 공용 파일의 기록이 바뀐 직후 중단돼도 앱이 만든 사본과 사람의 편집을 혼동하지 않는다.
@Test(arguments: [false, true])
func auditErasePageReceiptInterruption(edit: Bool) throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    try lab.send()
    #expect(try c.snap(projectId: lab.project).status == .verified)
    try two.sendOther("MOCK-B")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    let marker = "MOCK-ERASE-CONCURRENT-EDIT"
    let revised = try two.text(two.index) + marker
    c.hooks.beforeSwap = { url in
        if edit && url.path == two.index.path { try? Data(revised.utf8).write(to: url) }
    }
    c.hooks.fault = { if $0 == .afterErasePageRecord { throw SimulatedCrash() } }
    #expect(throws: SimulatedCrash.self) { try c.erase(projectId: lab.project) }
    c.hooks = SnapHooks()
    try c.recover()
    #expect(try two.copies(of: "mock-journal", under: ".inotch/displaced").isEmpty)
    if edit {
        #expect(c.recoveryNotes.joined().contains("kept-edits"))
    }
    c.now = { Date().addingTimeInterval(10 * 86400) }
    try c.recover()
    let preserved = try two.copies(of: "mock-journal", under: ".inotch/kept-edits")
    #expect(preserved.count == (edit ? 1 : 0))
    if let file = preserved.first { #expect(try two.text(file) == revised) }
    #expect(try !two.text(two.index).contains("mock-journal"))
    try two.checkPublishedHashes()
}

@Test func discardOnlyUnsnappedTextAfterExplicitReview() throws {
    let lab = try PublicationLab()
    let snap = SnapCoordinator(store: lab.store, brain: lab.brain)
    let policy = lab.brain.appendingPathComponent("policy.json")
    try lab.send("MOCK-preserve")
    #expect(try snap.snap(projectId: lab.project, publicationPolicy: lab.full).status == .verified)
    let original = try Data(contentsOf: lab.page)
    let saved = try lab.store.allEvents(project: lab.project)
    try lab.send("[할일 private] MOCK-drop")
    try lab.send("MOCK-denied", sessionId: "MOCK-denied")
    let spool = Spool(dir: lab.brain.appendingPathComponent("spool"))
    for (type, key) in [(EventType.turnStopped, "last_assistant_message"), (.toolCompleted, "command")] {
        _ = try spool.write(CommonEvent(agentType: .codex, sessionId: "MOCK-journal",
            projectId: lab.project, projectRoot: lab.root, eventType: type, origin: .devMock,
            sourceName: "MOCK", payload: [key: "MOCK-drop", key + "_length": "9"]))
    }
    var restricted = lab.full
    restricted.projects[0].textMode = .metadataOnly
    restricted.sessionsDeny = ["codex:MOCK-denied"]
    try restricted.save(to: policy)
    #expect(spool.drain(into: lab.store) == 0)
    let plan = try lab.store.previewTextDiscard(root: lab.root, policyURL: policy)
    #expect(plan.count == 3)
    try lab.full.save(to: policy)
    #expect(throws: Error.self) { try lab.store.discardText(plan, policyURL: policy) }
    try restricted.save(to: policy)
    try lab.send("MOCK-drop")
    #expect(throws: Error.self) { try lab.store.discardText(plan, policyURL: policy) }
    let updated = try lab.store.previewTextDiscard(root: lab.root, policyURL: policy)
    #expect(updated.count == 4)
    try lab.store.db.exec("CREATE TRIGGER reject_last BEFORE UPDATE ON events WHEN OLD.seq=6 BEGIN SELECT RAISE(ABORT,'MOCK'); END")
    #expect(throws: Error.self) { try lab.store.discardText(updated, policyURL: policy) }
    #expect(try lab.store.previewTextDiscard(root: lab.root, policyURL: policy) == updated)
    try lab.store.db.exec("DROP TRIGGER reject_last")
    try lab.store.discardText(updated, policyURL: policy)
    #expect(try lab.store.previewTextDiscard(root: lab.root, policyURL: policy).count == 0)
    #expect(try Data(contentsOf: lab.page) == original)
    let events = try lab.store.allEvents(project: lab.project)
    #expect(events.count == 6 && events.first?.event == saved.first?.event)
    #expect(events[2].event.payload["text"] == "MOCK-denied")
    #expect(events[3].event.payload == ["last_assistant_message_length": "9"])
    #expect(events[4].event.payload == ["command_length": "9"])
    #expect(try lab.store.db.query("SELECT 1 FROM events WHERE instr(event_json,'MOCK-drop')>0").isEmpty)
    #expect(try lab.store.stoneStates(session: lab.session)[.mind] != .active)
    #expect(try snap.snap(projectId: lab.project, sessionKeys: [lab.session], publicationPolicy: restricted).status == .verified)
    #expect(try snap.snap(projectId: lab.project, sessionKeys: [lab.session], publicationPolicy: lab.full).status == .noop)
}

@Test(arguments: [false, true])
func shortenedLogReturnsSafelyAfterSwapInterruption(edit: Bool) throws {
    let lab = try PublicationLab()
    let snap = SnapCoordinator(store: lab.store, brain: lab.brain)
    try lab.send()
    _ = try snap.snap(projectId: lab.project)
    try lab.send("MOCK-next")
    let result = try snap.snap(projectId: lab.project)
    let log = lab.brain.appendingPathComponent("wiki/log.md")
    let full = try Data(contentsOf: log)
    let line = try Data(contentsOf: #require(result.genDir).appendingPathComponent("log.md"))
    #expect(full != line)
    try line.write(to: log)
    try lab.store.db.run("UPDATE publications SET published_sha=? WHERE path='wiki/log.md'", [.text(Hashing.sha256Hex(line))])
    let user = Data("MOCK-edited".utf8)
    if edit { snap.hooks.beforeSwap = { try? user.write(to: $0) } }
    snap.hooks.fault = { if $0 == .afterPublishRenameBeforeRecord { throw SimulatedCrash() } }
    #expect(throws: SimulatedCrash.self) { try snap.recover() }
    let restart = SnapCoordinator(store: lab.store, brain: lab.brain)
    try restart.recover()
    try restart.recover()
    #expect(try Data(contentsOf: log) == full)
    #expect(try lab.store.db.query("SELECT published_sha FROM publications WHERE path='wiki/log.md'").first?.str("published_sha") == Hashing.sha256Hex(full))
    let conflicts = try restart.publicationConflicts()
    #expect(conflicts.count == (edit ? 1 : 0))
    if edit {
        let conflict = try #require(conflicts.first)
        let path = String(conflict.detail.dropFirst("external_edit_preserved:".count))
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == user)
    }
}

@Test(arguments: ["page", "index", "log"])
func anotherProjectCanSaveWithoutTakingOverAnEdit(target: String) throws {
    for archive in [false, true] {
        let two = try TwoProjects()
        let lab = two.lab, c = two.coordinator
        c.publicationPolicyReader = { two.full }
        try lab.send()
        #expect(try c.snap(projectId: lab.project).status == .verified)
        let path = target == "page" ? lab.page : (target == "index" ? two.index : two.log)
        let edit = Data("MOCK-external-edit".utf8)
        try edit.write(to: path)
        try lab.send("MOCK-HELD")
        let held = try c.snap(projectId: lab.project)
        #expect(held.status == .needsAttention)
        let conflict = try #require(c.publicationConflicts().first)
        for i in 1...2 {
            try two.sendOther("MOCK-other-\(i)")
            let result = try c.snap(projectId: two.otherID)
            #expect(result.status == .verified && result.waitingForProject == nil && result.conflicts.isEmpty)
            #expect(result.generationOnly == (target == "page" ? [] : [conflict.path]))
            #expect(try Data(contentsOf: path) == edit)
            #expect(try c.publicationConflicts() == [conflict])
            #expect(try c.heldSnapshots(projectId: lab.project) == 1)
        }
        try c.recover()
        #expect(try c.publicationConflicts() == [conflict])
        let done = try archive ? c.archiveEditAndRepublish(conflict) : c.keepUserFile(conflict)
        #expect(done.status == .verified)
        #expect(try two.verified() == 4)
        #expect(try two.copies(of: "MOCK-external-edit", under: "wiki").count == 1)
        if archive || target != "log" {
            #expect(try two.text(two.log).components(separatedBy: "] snap |").count == 5)
        }
        try two.checkPublishedHashes()
    }
}

@Test func historyReuseRequiresUnchangedLedgerAndPermission() throws {
    let two = try TwoProjects()
    let lab = two.lab, c = two.coordinator
    var policy = two.full
    c.publicationPolicyReader = { policy }
    try lab.send()
    #expect(try c.snap(projectId: lab.project).status == .verified)
    try lab.send("MOCK-second")
    #expect(try c.snap(projectId: lab.project).status == .verified)
    #expect(c.history.hits == 1)
    let original = try #require(lab.store.db.query("SELECT event_json FROM events WHERE seq=1").first?.str("event_json"))
    try lab.store.db.run("UPDATE events SET event_json='broken' WHERE seq=1")
    try lab.send("MOCK-next")
    #expect(try c.snap(projectId: lab.project).status == .failed)
    #expect(c.history.count == 0)
    try lab.store.db.run("UPDATE events SET event_json=? WHERE seq=1", [.text(original)])
    #expect(try c.snap(projectId: lab.project).status == .verified)
    policy = lab.denied
    #expect(try c.snap(projectId: lab.project).status == .noop)
    #expect(c.history.count == 0)
    policy = two.full
    try two.sendOther("MOCK-OTHER")
    #expect(try c.snap(projectId: two.otherID).status == .verified)
    #expect(c.history.count == 1)
    _ = try c.erase(projectId: two.otherID)
    #expect(c.history.count == 0)
}
