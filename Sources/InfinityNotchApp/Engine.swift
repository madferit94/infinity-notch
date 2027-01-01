import AppKit
import InfinityCore

/// Accessed on one serial queue. A second process must never recover a generation still in preparation.
final class Engine {
    let paths = RuntimePaths()
    var coordinator: SnapCoordinator?
    var writer: Int32 = -1
    var spoolFailures = 0
    private var contextPipe: ContextPipe?
    private var meter = ContextMeter()
    private var meterPolicy: Policy?
    private lazy var meterReceipts = MeterReceipts.load(from: paths.support)
    private var meterReceiptsSaved = Date.distantPast

    /// Only the storage queue touches the pipe. Recheck collection policy even for already queued samples.
    func readMeter() -> Bool {
        let samples = contextPipe?.drain() ?? []
        guard !samples.isEmpty || !meter.isEmpty else { return false }
        guard let policy = try? Policy.load(from: paths.policy).get(), !policy.paused else {
            let changed = !meter.isEmpty
            meter = ContextMeter()
            meterPolicy = nil
            return changed
        }
        // The digest in a sample cannot be reverse-mapped to recheck a new session deny
        // list. Discard cached readings and queued aliases when permissions change.
        let reset = meterPolicy.map { !$0.hasSameMeterScope(as: policy) } ?? false
        meterPolicy = policy
        if reset {
            meter = ContextMeter()
            return true
        }
        if !samples.isEmpty {
            // For `inotch doctor`: which source reported, and whether it carried a number. Nothing else.
            let noticed = meterReceipts.note(samples), now = Date()
            if noticed || now.timeIntervalSince(meterReceiptsSaved) >= 15 {
                meterReceipts.save(to: paths.support)
                meterReceiptsSaved = now
            }
        }
        return meter.receive(samples, now: Date(), paseoEnabled: PaseoLink.Setting.load(from: paths.support).enabled)
    }

    func nativeReading(_ session: SessionInfo) -> ContextSample? {
        meter.reading(for: session, now: Date())
    }

    func partingReading(_ session: SessionInfo) -> ContextSample? {
        meter.partingReading(for: session, now: Date())
    }

    func clearMeter() {
        _ = contextPipe?.drain()
        meter = ContextMeter()
    }
    /// Shown once after the start: what recovery finished or could not finish.
    var startNotes: [String] = []
    deinit { if writer >= 0 { close(writer) } }

    func start() throws {
        guard coordinator == nil else { return }
        try FileManager.default.createDirectory(at: paths.brain, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(paths.brain.appendingPathComponent(".writer.lock").path, O_CREAT | O_RDWR, 0o600)
        var acquired = false
        defer { if fd >= 0 && !acquired { close(fd) } }
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw NSError(domain: "다른 앱이 Brain을 사용 중이거나 잠금 실패", code: 1)
        }
        let store = try Store(path: paths.brain.appendingPathComponent("memory.db").path)
        let snap = SnapCoordinator(store: store, brain: paths.brain)
        if let trash = paths.trash { snap.disposeErased = ErasedFiles.move(into: trash) }
        snap.publicationPolicyReader = { [weak self] in
            guard let self else { throw ContextError.denied }
            return try self.homePolicy(from: Policy.current(at: self.paths.policy), using: store).policy
        }
        try snap.recover()
        startNotes = snap.recoveryNotes
        try? FileManager.default.createDirectory(at: paths.support, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        contextPipe = ContextPipe(support: paths.support)
        if contextPipe == nil { startNotes.append("컨텍스트 사용량 수신을 시작하지 못했습니다.") }
        writer = fd
        acquired = true
        coordinator = snap
        // A brain that already has the ontology's definitions gets the current ones when the app starts (after an
        // update). One that has none yet is left alone until its first verified snapshot.
        if FileManager.default.fileExists(atPath: paths.brain.appendingPathComponent("ontology").path) {
            try? Ontology.publishFiles(brain: paths.brain)
        }
        // The app that holds the ledger keeps the hooks' fixed link pointed at its own receiver, so moving or
        // rebuilding the app never changes a hook command.
        if let bundled = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("inotch").path,
           FileManager.default.isExecutableFile(atPath: bundled) {
            _ = try? HookInstaller.refreshStableHelper(support: paths.support, pointingAt: bundled)
        }
    }

    func example(afterEach: () throws -> Void = {}) throws {
        let root = paths.support.appendingPathComponent("MOCK_Project").path
        for (type, payload, verification) in [
            (EventType.sessionStarted, [:], VerificationStatus.observed),
            (.promptSubmitted, ["text": "[결정 storage] SQLite를 사용한다 이유: 로컬 조회"], .userStated),
            (.toolCompleted, ["tool_name": "Bash", "command": "swift --version", "exit_code": "0"], .observed),
            (.turnStopped, ["last_assistant_message": "로컬 저장 방식을 정리했습니다."], .agentClaim)
        ] {
            let event = CommonEvent(agentType: .codex, sessionId: "MOCK_local", projectId: ProjectIdentity.projectId(root: root),
                                    projectRoot: root, eventType: type, origin: .devMock,
                                    sourceName: "개발용 예시(MOCK)", payload: payload, verification: verification)
            _ = try paths.spool.write(event)
            try afterEach()
        }
    }

    struct Card: Identifiable {
        let session: SessionInfo
        var id: String { session.id }
        let source: String
        let states: [Stone: StoneState]
    }
    private(set) var panelPolicy: Policy?

    func panelPolicyChanged() -> Bool {
        (try? Policy.current(at: paths.policy)) != panelPolicy
    }

    func refresh(received: (CommonEvent) -> Void) throws -> [Card] {
        guard let store = coordinator?.store else { throw CocoaError(.fileReadUnknown) }
        _ = readMeter()
        spoolFailures = paths.spool.drain(into: store) { event in
            self.meter.invalidate(event)
            received(event)
        }
        // Revoked or excluded sessions disappear from the list at the next refresh, without deleting the ledger.
        let disk = try? Policy.current(at: paths.policy)
        let effective = try disk.map { try homePolicy(from: $0).policy }
        let visible = try Policy.visibleSessions(store.sessions(), policy: effective).map { row in
            var s = row
            let reading = meter.reading(for: s, now: Date(), allowListing: true)
            s.contextUsage = reading?.percent
            s.contextSource = reading?.source
            let states = try store.stoneStates(session: s.id)
            let seq = try store.maxSeq(session: s.id)
            let e = try store.events(session: s.id, after: seq - 1).last?.event
            return Card(session: s, source: [e?.sourceName, e?.deliveryId].compactMap { $0 }.joined(separator: " · "), states: states)
        }
        if panelPolicy != disk { coordinator?.invalidateHistory() }
        panelPolicy = disk
        return visible
    }
}

final class PanelModel: ObservableObject {
    static let collectionDuration: TimeInterval = 0.55
    var sessionRailChanged: (() -> Void)?
    @Published var cards: [Engine.Card] = [] {
        didSet { rebuildDashboard() }
    }
    private(set) var dashboard = SessionDashboard([])
    /// `cards` with display-only flags (Paseo link state). Every status surface reads these.
    private(set) var displayCards: [Engine.Card] = []

    func rebuildDashboard() {
        let previous = showsSessionRail
        let enabled = paseoLink.enabled, stale = paseoLink.isStale(), now = Date()
        paseoLink.appliedStale = stale
        var silent = Set<String>()
        displayCards = cards.map { card in
            var session = card.session
            let quiet = SessionFreshness.stale(session, now: now)
            if quiet { silent.insert(card.id) }
            session.unconfirmed = quiet || PaseoLink.unconfirmed(session, linkEnabled: enabled, linkStale: stale)
            if session.unconfirmed || (session.contextSource == .paseo && (!enabled || stale)) {
                session.contextUsage = nil
                session.contextSource = nil
            }
            return Engine.Card(session: session, source: card.source, states: card.states)
        }
        appliedSilent = silent
        dashboard = SessionDashboard(displayCards)
        if previous != showsSessionRail { sessionRailChanged?() }
    }

    /// Sessions currently shown as unconfirmed because nothing was heard for too long.
    private var appliedSilent = Set<String>()

    /// 1 s timer: a session crosses its freshness limit without any new event, so redraw on the flip.
    func refreshFreshness(now: Date = Date()) {
        let silent = Set(cards.filter { SessionFreshness.stale($0.session, now: now) }.map(\.id))
        if silent != appliedSilent { linkStateChanged() }
    }

    /// Link state changed without new cards (toggle, success, failure): redraw every status surface.
    func linkStateChanged() {
        objectWillChange.send()
        rebuildDashboard()
    }
    var showsSessionRail: Bool { dashboard.ongoing.count >= 2 }
    @Published var policy = Policy()
    @Published private(set) var reception: ReceptionReport?
    /// Folders with records but no line in the settings list (disconnected, or the development example).
    @Published private(set) var unlisted: [RecordedProject] = []
    enum GauntletPage { case session, allStones }
    @Published var gauntletPage: GauntletPage?
    @Published var showReception = false
    @Published var settings = false
    @Published var selection: String?
    @Published var message = ""
    @Published var waitingNotice: (project: String, message: String)?
    @Published var busy = false
    @Published private(set) var displays: PanelDisplayMode = .builtIn
    @Published private(set) var snapSize = SnapActionSize.standard
    var actionChanged: ((SnapSequence) -> Void)?
    var stonesActivated: (([Stone]) -> Void)?
    var seatingSoundDuration: (() -> TimeInterval)?
    var previewAction: (() -> Void)?
    var actionSizeChanged: (() -> Void)?
    func setSnapSize(_ size: SnapActionSize) {
        guard size != snapSize else { return }
        do {
            try size.save(to: engine.paths.support)
            snapSize = size
            actionSizeChanged?()
        } catch { message = "스냅 크기를 저장할 수 없습니다." }
    }
    /// Sounds on or off, and whether auto snaps open the snap scene.
    @Published private(set) var presentation = SnapPresentation()
    func setPresentation(_ value: SnapPresentation) {
        guard value != presentation else { return }
        do {
            try value.save(to: engine.paths.support)
            presentation = value
        } catch { message = "소리·장면 설정을 저장할 수 없습니다." }
    }
    /// The snap now running saves without the scene outside the panel and without its sounds: the app started it by
    /// itself and the person has not asked to watch those. Set before `sequence`, which announces the snap.
    private(set) var sequenceIsQuiet = false
    var changeDisplays: (() -> Void)?
    func restoreDisplays() {
        do { snapSize = try SnapActionSize.load(from: engine.paths.support) }
        catch { message = "스냅 크기를 읽을 수 없어 기본 크기로 표시합니다." }
        do { presentation = try SnapPresentation.load(from: engine.paths.support) }
        catch { message = "소리·장면 설정을 읽을 수 없어 기본값으로 동작합니다." }
        do { displays = try PanelDisplayMode.load(from: engine.paths.support) }
        catch { message = "화면 설정을 읽을 수 없어 내장 화면을 우선합니다." }
    }
    func setDisplays(_ value: PanelDisplayMode) {
        do {
            try value.save(to: engine.paths.support)
            displays = value
            changeDisplays?()
        } catch {
            message = "화면 설정을 저장할 수 없습니다."
        }
    }
    @Published var ready = false
    @Published var processing = false
    @Published var sequence: SnapSequence? {
        didSet { if let sequence { actionChanged?(sequence) } }
    }
    private var sequenceTimer: Timer?
    private var collectionTimer: Timer?
    @Published var collecting: [String: Set<Stone>] = [:] {
        didSet { for (id, stones) in collecting { collectingSeen[id, default: []].formUnion(stones) } }
    }
    /// Diagnostics: stones that were actually shown as "수집 중" per session (the state itself lasts 0.55 s).
    private(set) var collectingSeen: [String: Set<Stone>] = [:]
    @Published var spoolFailures = 0
    private var retrySpoolAfter = Date.distantPast
    @Published var conflicts: [PublicationConflict] = []
    @Published var failedSession: String?
    private let engine = Engine()
    let paseoLink = PaseoLinkState()
    private var polling = false
    private var checkingWindowPolicy = false
    // Each piece of storage work releases its temporary Foundation objects when it ends. Without this a queue
    // keeps them until it happens to go idle, and an app that snaps for weeks holds memory it no longer uses.
    private let queue = DispatchQueue(label: "InfinityNotch.storage", autoreleaseFrequency: .workItem)
    var current: Engine.Card? { cards.first { $0.id == selection } ?? cards.first }

    var homeWindow: NSWindow?
    lazy var home = BrainHomeModel(panel: self)
    private(set) var graphWindow: BrainGraphWindow?
    func openGraph(onRender: (() -> Void)? = nil) {
        guard let project = current?.session.projectId,
              let title = dashboard.projects.first(where: { $0.id == project })?.title else { return }
        withStorage { [weak self] engine in
            do {
                let snapshot = try engine.graph(project)
                DispatchQueue.main.async {
                    guard let self else { return }
                    let view = BrainGraphWindow(graph: snapshot.graph, policy: snapshot.policy, project: title, id: project)
                    view.didRender = onRender
                    do {
                        try view.present()
                        self.graphWindow?.window.close()
                        self.graphWindow = view
                    } catch { self.message = "관계 그래프 화면을 열 수 없습니다." }
                }
            } catch { DispatchQueue.main.async { self?.message = "프로젝트의 저장 기록을 읽을 수 없습니다." } }
        }
    }

    private func refreshGraph(for project: String? = nil) {
        if homeWindow?.isVisible == true && (project == nil || home.root.map { ProjectIdentity.projectId(root: $0) } == project) { home.reload() }
        guard let view = graphWindow, view.window.isVisible, project == nil || project == view.projectID else { return }
        refreshGraphWindow(view)
    }

    private func refreshGraphWindow(_ view: BrainGraphWindow, hideOldContent: Bool = false) {
        let id = view.projectID
        let ticket = view.beginRefresh(hideOldContent: hideOldContent)
        withStorage { [weak self, weak view] engine in
            do {
                let snapshot = try engine.graph(id)
                DispatchQueue.main.async {
                    guard let view, self?.graphWindow === view, view.window.isVisible, view.revision == ticket else { return }
                    view.display(snapshot.graph, policy: snapshot.policy)
                }
            } catch {
                DispatchQueue.main.async {
                    guard let view, self?.graphWindow === view, view.revision == ticket else { return }
                    view.window.close()
                    self?.graphWindow = nil
                    self?.message = "현재 정책 또는 저장 검증 상태로 관계 그래프를 갱신할 수 없습니다."
                }
            }
        }
    }

    func withStorage(_ work: @escaping (Engine) -> Void) {
        queue.async { [engine] in work(engine) }
    }

    func run(sourcesFor requested: String? = nil, refreshReception: Bool = false, _ work: @escaping (Engine) throws -> String?) {
        guard !busy else { return }
        let sourcesSession = requested ?? detail?.session
        busy = true
        withStorage { [self] engine in
            do {
                let message = try work(engine)
                var received: [String: [String: Set<Stone>]] = [:]
                var arrived: [CommonEvent] = []
                let cards = try engine.refresh { event in
                    received[event.projectId, default: [:]][event.sessionKey, default: []].formUnion(Stone.triggered(by: event))
                    arrived.append(event)
                }
                // The policy on disk decides whether these records schedule an auto snap, not the panel's copy.
                let disk = engine.panelPolicy
                let newRecords = arrived.map { event in
                    (event, disk?.paused == false && disk?.project(containing: event.projectRoot)?.autoSnapEnabled == true)
                }
                var arrivals: [String: Set<Stone>] = [:]
                for card in cards {
                    let session = card.session
                    let key = session.agentType.rawValue + ":" + session.sessionId
                    if let stones = received[session.projectId]?[key], !stones.isEmpty { arrivals[card.id] = stones }
                }
                let refreshed = try sourcesSession.flatMap { id in
                    try cards.first(where: { $0.id == id }).map { try engine.sourceDetail(for: $0) }
                }
                let collected = arrivals
                let report = refreshReception ? ReceptionReport.load(paths: engine.paths) : nil
                let unlisted = refreshReception ? try? engine.unlistedProjects() : nil
                let failures = engine.spoolFailures
                let conflicts = try engine.coordinator?.publicationConflicts() ?? []
                DispatchQueue.main.async {
                    if let report { self.reception = report }
                    if let unlisted { self.unlisted = unlisted }
                    self.spoolFailures = failures
                    self.retrySpoolAfter = failures > 0 ? Date().addingTimeInterval(5) : .distantPast
                    self.conflicts = conflicts
                    if self.ready && !collected.isEmpty {
                        let previous = Dictionary(uniqueKeysWithValues: self.cards.map { ($0.id, $0.states) })
                        let active = Stone.allCases.filter { stone in
                            cards.contains { card in
                                collected[card.id]?.contains(stone) == true &&
                                card.states[stone] == .active && previous[card.id]?[stone] != .active
                            }
                        }
                        if !active.isEmpty { self.stonesActivated?(active) }
                    }
                    let currentPolicy = disk ?? Policy()
                    if self.policy != currentPolicy { self.policy = currentPolicy }
                    if let detail = self.detail, !cards.contains(where: { $0.id == detail.session }) {
                        self.detail = nil
                    }
                    self.cards = cards
                    let now = Date()
                    for (event, enabled) in newRecords { self.autoSnap.received(event, enabled: enabled, now: now) }
                    if let prior = self.sequence, prior.outcome == .noop,
                       cards.contains(where: { $0.id == prior.session && $0.session.unsnappedCount > 0 }) {
                        self.sequenceTimer?.invalidate()
                        self.sequence = nil
                    }
                    if let refreshed, self.current?.id == refreshed.session,
                       requested != nil || self.detail?.session == refreshed.session {
                        self.detail = refreshed
                    }
                    if let message { self.message = message }
                    self.ready = true
                    self.busy = false
                    self.processing = false
                    if !collected.isEmpty {
                        self.collectionTimer?.invalidate()
                        self.collecting = collected
                        self.collectionTimer = Timer.scheduledTimer(withTimeInterval: Self.collectionDuration, repeats: false) { [weak self] _ in
                            self?.collecting = [:]
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.message = error as? ContextError == .denied
                        ? SnapCoordinator.publicationDenied : "처리 실패 · \(error.localizedDescription)"
                    self.busy = false
                    self.processing = false
                    self.collecting = [:]
                }
            }
        }
    }
    func loadPolicy() {
        run(refreshReception: true) { engine in
            do {
                let policy = try Policy.current(at: engine.paths.policy)
                DispatchQueue.main.async { self.policy = policy }
                return nil
            } catch {
                DispatchQueue.main.async { self.policy = Policy() }
                return "수집 정책 조회 실패"
            }
        }
    }
    func updatePolicy(_ edit: @escaping (inout Policy) -> Void) {
        run(refreshReception: true) { engine in
            let saved = try Policy.update(at: engine.paths.policy, edit)
            DispatchQueue.main.async { self.policy = saved; self.refreshGraph() }
            return "수집 정책 저장됨"
        }
    }
    struct Detail {
        let session: String
        let sources: [SourceRecord]
        let handoff: VerifiedHandoff?
        let handoffNote: String?
    }
    @Published var detail: Detail?
    @MainActor func locateSource(_ source: SourceRecord) async throws -> VerifiedSourceLocation? {
        try await withCheckedThrowingContinuation { continuation in
            withStorage { engine in
                do {
                    let event = source.event
                    guard try engine.homePolicy().policy.allowsPanelText(agent: event.agentType,
                            sessionId: event.sessionId, root: event.projectRoot) else { throw ContextError.denied }
                    continuation.resume(returning: try engine.coordinator?.verifiedSource(source))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    func showSources(_ card: Engine.Card) {
        guard !busy else { return }
        selection = card.id
        message = ""
        run(sourcesFor: card.id) { _ in nil }
    }
    func copyHandoff(_ card: Engine.Card, to board: NSPasteboard = .general) {
        run { engine in
            let receipt: VerifiedHandoff?
            do { receipt = try engine.handoff(for: card) }
            catch ContextError.denied { return Engine.handoffDenied }
            guard let handoff = receipt else {
                return "검증된 인계 문서가 없습니다."
            }
            guard let helper = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("inotch"),
                  FileManager.default.isExecutableFile(atPath: helper.path) else { return "조회 도구를 찾을 수 없습니다." }
            let command = handoff.command(helper: helper.path, paths: engine.paths)
            DispatchQueue.main.async {
                board.clearContents()
                self.message = board.setString(command, forType: .string) ? "Claude 인계 명령을 복사했습니다." : "복사 실패"
            }
            return nil
        }
    }

    func state(of stone: Stone) -> StoneState {
        guard let card = current else { return .dormant }
        guard let state = card.states[stone] else { return .dormant }
        // Only the session being saved shows as processing (an auto snap may run for another session).
        if processing && sequence?.session == card.id && state == .active { return .processing }
        if failedSession == card.id && state == .active { return .error }
        if state == .active && collecting[card.id]?.contains(stone) == true { return .collecting }
        return state
    }

    func start() {
        run { [self] engine in
            try engine.start()
            let setting = PaseoLink.Setting.load(from: engine.paths.support)
            DispatchQueue.main.async { self.paseoLink.enabled = setting.enabled; self.linkStateChanged() }
            let notes = engine.startNotes
            engine.startNotes = []
            return notes.isEmpty ? nil : notes.joined(separator: "\n")
        }
    }
    func poll() {
        refreshFreshness()
        pollPaseo()
        checkWindowPolicy()
        serveSnapRequests()
        serveAutoSnap()
        guard ready, !busy, !polling, Date() >= retrySpoolAfter else { return }
        if meterRefreshPending {
            meterRefreshPending = false
            run { _ in nil }
            return
        }
        polling = true
        withStorage { [self] engine in
            // 외부에서 범위를 줄여도 새 이벤트가 도착하기 전에 노치를 갱신한다.
            let pending = engine.panelPolicyChanged() || !engine.paths.spool.pending().isEmpty || engine.readMeter()
            DispatchQueue.main.async {
                self.polling = false
                if pending {
                    if self.busy { self.meterRefreshPending = true }
                    else { self.run { _ in nil } }
                }
            }
        }
    }

    // MARK: auto snap (per project, off by default)
    private var meterRefreshPending = false
    private var autoSnap = AutoSnapSchedule()
    /// The screen is locked or asleep (set by the app delegate). Auto snaps then save without any animation.
    var screenHidden = false
    /// Saves made while nobody could see them. A line of its own, not `message`: a later snap clears `message`, and
    /// a failure written there must not be replaced by good news. It stays until the panel has been opened and closed.
    @Published private(set) var awayNotice: String?
    private var snapsWhileAway = 0, snapsReported = 0, awayNoticeShown = false
    /// Called when the screen comes back, and when a save that started unseen finishes after it came back.
    func reportSnapsWhileAway() {
        guard snapsWhileAway > 0 else { return }
        snapsReported += snapsWhileAway
        snapsWhileAway = 0
        awayNotice = "자리를 비운 사이 자동 스냅 \(snapsReported)건 · 위키에 저장했습니다."
    }
    /// The notch panel opened or closed. The notice has been read once the panel was open with it and closes again.
    func panelExpanded(_ expanded: Bool) {
        guard awayNotice != nil else { return }
        if expanded { awayNoticeShown = true }
        else if awayNoticeShown { awayNotice = nil; snapsReported = 0; awayNoticeShown = false }
    }
    private var checkingAutoSnap = false
    private func serveAutoSnap() {
        guard ready, !busy, !processing, sequence == nil, !autoSnap.isEmpty, !checkingAutoSnap else { return }
        guard let session = autoSnap.next(now: Date()) else { return }
        let match = { (card: Engine.Card) in
            AutoSnapSchedule.key(project: card.session.projectId,
                                 session: card.session.agentType.rawValue + ":" + card.session.sessionId) == session
        }
        guard let scheduled = cards.first(where: match) else { return }
        checkingAutoSnap = true
        withStorage { [weak self] engine in
            let disk = try? Policy.current(at: engine.paths.policy)
            let changed = engine.readMeter()
            let pending = engine.paths.spool.arriving()
            let reading = engine.nativeReading(scheduled.session)
            let parting = engine.partingReading(scheduled.session)
            DispatchQueue.main.async {
                guard let self else { return }
                self.checkingAutoSnap = false
                if changed { self.meterRefreshPending = true }
                // The setting may have been turned off, the session excluded or saved by hand, while it waited.
                guard let disk, !disk.paused, let card = self.cards.first(where: match), card.session.unsnappedContent > 0,
                      let project = disk.project(containing: card.session.projectRoot),
                      project.allowsQuietSnap(percent: (reading ?? parting)?.measuredForSnap),
                      disk.showsSession(agent: card.session.agentType, sessionId: card.session.sessionId,
                                        projectRoot: card.session.projectRoot) else { return }
                if project.highContextOnly == true {
                    let now = Date()
                    if let reading {
                        guard reading.fresh(at: now), !SessionFreshness.stale(card.session, now: now),
                              self.displayCards.first(where: match)?.session.unconfirmed == false,
                              reading.source != .paseo || (self.paseoLink.enabled && !self.paseoLink.isStale(now: now)) else { return }
                    } else {
                        // The session ended at 90% or more: its ending cleared the live value,
                        // and this is the one save that ending scheduled.
                        guard let parting, card.session.status == .completed,
                              parting.source != .paseo || (self.paseoLink.enabled && !self.paseoLink.isStale(now: now))
                        else { return }
                    }
                }
                guard !pending, self.ready, !self.busy, !self.processing, self.sequence == nil else {
                    self.autoSnap.postpone(session, until: Date().addingTimeInterval(2)); return
                }
                self.snap(cards: [card], anchor: card, projectWide: false, auto: true)
            }
        }
    }

    // MARK: terminal snap requests (`inotch snap`)
    private var checkingRequests = false
    private var drainFirst = SnapRequest.DrainFirst()
    private func serveSnapRequests() {
        guard ready, !busy, !processing, sequence == nil, !checkingRequests else { return }
        checkingRequests = true
        withStorage { [weak self] engine in
            let support = engine.paths.support
            let request = SnapRequest.pending(support: support).first
            // `claude -p …; inotch snap`: the last hook may have written its record a moment before the request.
            // Take those records into the ledger first (once per request); the request is served on the next poll.
            let undrained = request != nil && !engine.paths.spool.pending().isEmpty
            // The policy on disk decides, not the copy the panel last displayed.
            let disk = request == nil ? nil : try? Policy.current(at: engine.paths.policy)
            DispatchQueue.main.async {
                guard let self else { return }
                self.checkingRequests = false
                guard let request else { _ = self.drainFirst.needed(for: nil, spoolHasFiles: false); return }
                guard self.ready, !self.busy, !self.processing, self.sequence == nil else { return }   // retried on the next poll
                if self.drainFirst.needed(for: request, spoolHasFiles: undrained) { self.run { _ in nil }; return }
                self.serve(request, policy: disk, support: support)
            }
        }
    }

    private func serve(_ request: SnapRequest, policy disk: Policy?, support: URL) {
        func answer(_ status: String, _ message: String, _ snapshot: String? = nil) {
            withStorage { _ in try? request.reply(.init(status: status, message: message, snapshot: snapshot), support: support) }
        }
        let root = URL(fileURLWithPath: request.projectRoot).standardizedFileURL.resolvingSymlinksInPath().path
        if request.kind == .erase {
            // `inotch erase <폴더> --yes`: the person saw the preview in the terminal and confirmed there. No policy
            // is needed: a project that was disconnected can still have its records erased.
            performErase(roots: [request.projectRoot, root]) { status, text in answer(status, text) }
            return
        }
        guard let disk, !disk.paused, let project = disk.project(containing: root), project.excluded != true else {
            answer("denied", "수집을 허용한 프로젝트가 아니거나 수집이 일시정지되어 있습니다."); return
        }
        guard project.wikiEnabled else { answer("denied", Self.wikiOff); return }
        let id = ProjectIdentity.projectId(root: project.root)
        let waiting = cards.filter { $0.session.projectId == id && $0.session.unsnappedCount > 0 }
        // Session starts and ends alone give the wiki nothing to write; they ride along with the next real snap.
        guard waiting.contains(where: { $0.session.unsnappedContent > 0 }),
              let anchor = waiting.first(where: { $0.id == selection }) ?? waiting.first else {
            // Nothing new to save. A snapshot that was saved but has not reached the wiki is tried again and the
            // answer says how that went: "nothing new" alone would hide that the last save is still held.
            republishHeld(project: id) { status, message in answer(status, message) }
            return
        }
        snap(cards: waiting, anchor: anchor, projectWide: waiting.count > 1) { status, summary, snapshot in
            answer(status, summary, snapshot)
        }
    }

    static let nothingNew = "새로운 내용 없음"
    private func republishHeld(project id: String, answer: @escaping (String, String) -> Void) {
        run { engine in
            do {
                guard let ledger = engine.coordinator else { throw CocoaError(.fileReadUnknown) }
                guard try ledger.heldSnapshots(projectId: id) > 0 else { answer(SnapStatus.noop.rawValue, Self.nothingNew); return nil }
                // With no session named, `snap` only finishes what is held for this project.
                let result = try ledger.snap(projectId: id, sessionKeys: [])
                switch result.status {
                case .noop, .verified:
                    answer(SnapStatus.verified.rawValue, "보류됐던 스냅을 위키에 공개했습니다 · " + Self.nothingNew)
                case .needsAttention:
                    answer(result.status.rawValue, (result.conflicts.isEmpty ? "지난 스냅이 아직 위키에 공개되지 않았습니다"
                                                    : "공개 보류 · " + result.conflicts.joined(separator: ", "))
                           + " · 노치 패널에서 처리한 뒤 다시 스냅하세요.")
                case .waiting:
                    answer(result.status.rawValue, "지난 스냅이 다른 프로젝트의 공개 보류를 기다리고 있습니다 · 노치 패널에서 처리한 뒤 다시 스냅하세요.")
                case .failed:
                    answer(result.status.rawValue, "지난 스냅을 위키에 공개하지 못했습니다 · " + (result.error ?? "원장을 확인하세요."))
                }
            } catch {
                answer(SnapStatus.failed.rawValue, "지난 스냅을 확인하지 못했습니다 · " + error.localizedDescription)
            }
            return nil
        }
    }

    private func checkWindowPolicy() {
        let page = homeWindow?.isVisible == true ? home.pageRevision : nil
        let watch = page == nil ? nil : home.handoffWatch
        let graph = graphWindow?.window.isVisible == true ? graphWindow : nil
        guard !checkingWindowPolicy, page != nil || graph != nil else { return }
        checkingWindowPolicy = true
        withStorage { [weak self, weak graph] engine in
            let disk = try? Policy.current(at: engine.paths.policy)
            let receipt = disk.flatMap { watch?.read(paths: engine.paths, policy: $0) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.checkingWindowPolicy = false
                if let page, self.homeWindow?.isVisible == true {
                    self.home.checkDisplayedPolicy(disk, revision: page, watch: watch, receipt: receipt)
                }
                if let graph, graph === self.graphWindow, graph.window.isVisible, graph.diskPolicy != disk {
                    self.refreshGraphWindow(graph, hideOldContent: true)
                }
            }
        }
    }
    func example() { run { try $0.example(); return "개발용 예시(MOCK) 수신" } }
    func archive(_ conflict: PublicationConflict) {
        run { engine in
            let result = try engine.coordinator!.archiveEditAndRepublish(conflict)
            DispatchQueue.main.async {
                if result.status == .verified { self.waitingNotice = nil }
                self.refreshGraph()
            }
            return result.status == .verified ? "편집본 보존 · 고정 경로 재공개 검증 완료" : "추가 충돌 또는 검증 오류가 남았습니다."
        }
    }
    func keep(_ conflict: PublicationConflict) {
        run { engine in
            let result = try engine.coordinator!.keepUserFile(conflict)
            DispatchQueue.main.async {
                if result.status == .verified { self.waitingNotice = nil }
                self.refreshGraph()
            }
            return result.status == .verified ? "세대 검증 완료 · 선택한 고정 파일은 사용자가 관리합니다." : "다른 충돌 또는 검증 오류가 남았습니다."
        }
    }
    func snap() {
        guard let card = current else { return }
        snap(cards: [card], anchor: card, projectWide: false)
    }

    func snapProject(_ projectID: String, allowedSessions: Set<String>? = nil) {
        let pending = cards.filter {
            $0.session.projectId == projectID && $0.session.unsnappedCount > 0 && (allowedSessions?.contains($0.id) ?? true)
        }
        guard let card = pending.first(where: { $0.id == selection }) ?? pending.first else { return }
        snap(cards: pending, anchor: card, projectWide: true)
    }

    /// Right-click "목록에서 삭제". Hides the row only; saved wiki pages and the ledger are untouched.
    func hideSession(_ card: Engine.Card) {
        guard !busy, !processing else { return }
        if selection == card.id { selection = nil; detail = nil }
        let pending = card.session.unsnappedCount
        run { engine in
            guard let store = engine.coordinator?.store else { throw CocoaError(.fileReadUnknown) }
            try store.hideSession(card.id)
            return "목록에서 삭제 · 위키와 원장은 그대로입니다" + (pending > 0 ? " · 저장하지 않은 기록 \(pending)건은 원장에만 남습니다" : "")
                + " · 새 기록이 오면 다시 나타납니다."
        }
    }

    // MARK: erasing a project's records (USER_BRIEF §18)

    /// Settings › "기록 지우기…". Shows exactly what would go and erases only after the person confirms.
    /// `confirm` replaces the dialog in checks.
    func eraseProject(projectRoot root: String, confirm: ((ErasePlan) -> Bool)? = nil) {
        guard ready, !busy, !processing, sequence == nil else { message = Self.busyNote; return }
        withStorage { [weak self] engine in
            let plan = Result { () throws -> ErasePlan in
                guard let ledger = engine.coordinator else { throw CocoaError(.fileReadUnknown) }
                guard let id = try ledger.store.projectId(root: root) else { throw EraseError.unknownProject }
                return try ledger.erasePlan(projectId: id)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                switch plan {
                case .failure(EraseError.unknownProject): self.message = Self.nothingToErase
                case .failure(let error): self.message = "저장된 기록을 확인할 수 없습니다 · \(error.localizedDescription)"
                case .success(let plan):
                    guard (confirm ?? Self.confirmErase)(plan) else { return }
                    self.performErase(roots: [root])
                }
            }
        }
    }

    static let busyNote = "다른 작업을 처리하는 중입니다. 잠시 뒤 다시 시도하세요."
    static let nothingToErase = "이 프로젝트에 대해 저장된 기록이 없습니다."

    static func confirmErase(_ plan: ErasePlan) -> Bool {
        eraseAlert(plan).runModal() == .alertSecondButtonReturn
    }

    static func eraseAlert(_ plan: ErasePlan) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "이 프로젝트의 기록을 지울까요?"
        alert.informativeText = ([plan.root.precomposedStringWithCanonicalMapping] + plan.lines).joined(separator: "\n\n")
        // The first button answers Return: a stray key press must not erase anything.
        alert.addButton(withTitle: "취소")
        alert.addButton(withTitle: "기록 지우기").hasDestructiveAction = true
        return alert
    }

    /// `roots`: the project's folder, in the spellings it may be recorded under. The ledger decides which project
    /// that is. `completion` gets (status, message) once the outcome is known: erased | noop | waiting | failed.
    private func performErase(roots: [String], completion: ((String, String) -> Void)? = nil) {
        guard ready, !busy, !processing, sequence == nil else { message = Self.busyNote; completion?("failed", Self.busyNote); return }
        run(refreshReception: true) { engine in
            var status = "failed", text: String
            do {
                guard let ledger = engine.coordinator else { throw CocoaError(.fileReadUnknown) }
                // Records still waiting in the spool belong to the project too, and would bring it back a moment later.
                _ = engine.paths.spool.drain(into: ledger.store) { _ in }
                guard let id = try roots.lazy.compactMap({ try ledger.store.projectId(root: $0) }).first else { throw EraseError.unknownProject }
                let result = try ledger.erase(projectId: id)
                engine.clearMeter()
                (status, text) = (SnapRequest.Reply.erased, result.summary)
                // Nothing of the project stays on screen. Its sessions leave with the refresh that follows.
                DispatchQueue.main.async {
                    if self.current?.session.projectId == id { self.selection = nil; self.detail = nil }
                    if self.waitingNotice?.project == id { self.waitingNotice = nil }
                    if self.graphWindow?.projectID == id { self.graphWindow?.window.close(); self.graphWindow = nil }
                }
            } catch EraseError.unknownProject {
                (status, text) = (SnapStatus.noop.rawValue, Self.nothingToErase)
            } catch EraseError.waiting {
                (status, text) = (SnapStatus.waiting.rawValue,
                                  "지우지 않았습니다 · 다른 프로젝트의 공개 보류를 먼저 해결한 뒤 다시 시도하세요.")
            } catch {
                text = "지우지 못했습니다 · \(error.localizedDescription)"
            }
            let outcome = status, summary = text
            DispatchQueue.main.async {
                completion?(outcome, summary)
                if outcome == SnapRequest.Reply.erased { self.failedSession = nil; self.refreshGraph() }
            }
            return summary
        }
    }

    static let wikiOff = "위키 저장 꺼짐 · 이 프로젝트는 상태 보기만 합니다."
    static func unsnappedLabel(_ session: SessionInfo) -> String {
        session.unsnappedCount > 0 && session.unsnappedContent == 0
            ? "새 내용 없음 · 시작·종료 기록 \(session.unsnappedCount)건"
            : "미스냅 \(session.unsnappedCount)건"
    }
    func wikiEnabled(_ card: Engine.Card) -> Bool {
        policy.project(containing: card.session.projectRoot)?.wikiEnabled ?? true
    }

    /// `completion` (status, summary, snapshot id) runs once the ledger outcome is known, before the animation ends.
    /// `auto`: started by the app, not by the user. It must not take over what the user is looking at.
    private func snap(cards: [Engine.Card], anchor card: Engine.Card, projectWide: Bool, auto: Bool = false,
                      completion: ((String, String, String?) -> Void)? = nil) {
        let label = auto ? "자동 스냅 · " : ""
        let unseen = auto && screenHidden          // decided now: the screen may come back while the save runs
        guard !busy else { completion?(SnapStatus.failed.rawValue, "다른 작업을 처리하는 중입니다. 잠시 뒤 다시 시도하세요.", nil); return }
        guard wikiEnabled(card) else { message = Self.wikiOff; completion?("denied", Self.wikiOff, nil); return }
        let sessionKeys = Set(cards.map(\.id))
        if !auto {
            selection = card.id
            detail = nil
        }
        sequenceTimer?.invalidate()
        sequenceIsQuiet = !presentation.showsScene(auto: auto)
        // The seating sound stretches the scene to its own length. Nothing is stretched for a sound that will not play.
        let duration = sequenceIsQuiet || !presentation.sounds ? 0 : seatingSoundDuration?() ?? 0
        let initial = SnapSequence(started: ProcessInfo.processInfo.systemUptime, session: card.id,
                                   participants: Stone.allCases.filter { stone in cards.contains { $0.states[stone] == .active } },
                                   mounted: Set(Stone.allCases.filter { stone in cards.contains { $0.states[stone] == .synced } }),
                                   expectedSessions: sessionKeys, seatingSoundDuration: duration)
        sequence = initial
        message = ""
        for id in sessionKeys { collecting[id] = nil }
        processing = true
        waitingNotice = nil
        failedSession = nil
        run { engine in
            var playback = initial
            let summary: String
            var snapshot: String?
            do {
                guard let ledger = engine.coordinator else { throw CocoaError(.fileReadUnknown) }
                // 화면에 남은 허용 상태를 신뢰하지 않는다. 저장 큐에서 대상 전체를 다시 확인한다.
                guard let policy = try? engine.homePolicy().policy,
                      let scope = policy.project(containing: card.session.projectRoot),
                      scope.root == card.session.projectRoot, scope.wikiEnabled,
                      !auto || (!policy.paused && scope.autoSnapEnabled),
                      cards.allSatisfy({ target in
                          let s = target.session
                          return s.projectRoot == scope.root && s.projectId == card.session.projectId &&
                            policy.showsSession(agent: s.agentType, sessionId: s.sessionId, projectRoot: s.projectRoot)
                      }) else { throw ContextError.denied }
                let result = try ledger.snap(projectId: card.session.projectId, sessionKeys: Array(sessionKeys),
                                             publicationPolicy: policy)
                snapshot = result.snapId
                playback.finish(result, ledger: ledger, at: ProcessInfo.processInfo.systemUptime)
                switch playback.outcome {
                case .verified:
                    let path = result.handoff.map { "\n" + $0.path } ?? ""
                    let note = result.generationOnly.isEmpty ? "" : " · 세대에만 저장한 경로 포함"
                    let scope = projectWide ? "프로젝트 세션 \(sessionKeys.count)개 · " : ""
                    // Lifecycle-only records (a subagent or turn ending) are saved as sources but add no wiki line.
                    let items = result.newItems > 0 ? " · 새 항목 \(result.newItems)개" : " · 위키에 새로 쓴 항목 없음(기록만 보관)"
                    summary = label + "위키 저장 완료 · " + scope + "기록 \(result.eventCount)건" + items + note + path
                case .noop: summary = "새로운 내용 없음"
                case .waiting:
                    let requested = URL(fileURLWithPath: card.session.projectRoot).lastPathComponent
                    summary = "\(requested) 저장 대기 · 다른 프로젝트의 공개 보류를 확인한 뒤 다시 스냅하세요."
                case .needsAttention:
                    summary = result.conflicts.isEmpty ? "저장 검증 기록을 확인하세요." : "공개 보류 · " + result.conflicts.joined(separator: ", ")
                default: summary = "저장 실패 · " + (result.error ?? "원장을 확인하세요.")
                }
            } catch ContextError.denied {
                playback.fail(at: ProcessInfo.processInfo.systemUptime)
                summary = "수집 권한이 바뀌어 저장하지 않았습니다. 프로젝트와 세션 설정을 확인하세요."
            } catch {
                playback.fail(at: ProcessInfo.processInfo.systemUptime)
                summary = "저장 실패 · " + error.localizedDescription
            }
            let final = playback
            let saved = snapshot
            DispatchQueue.main.async {
                self.sequence = final
                completion?((final.outcome ?? .failed).rawValue, summary, saved)
                if final.outcome == .waiting {
                    self.waitingNotice = (card.session.projectId, summary)
                    self.message = summary
                }
                if final.outcome == .verified || final.outcome == .needsAttention {
                    self.refreshGraph(for: card.session.projectId)
                }
                if unseen, final.outcome == .verified {
                    self.snapsWhileAway += 1
                    if !self.screenHidden { self.reportSnapsWhileAway() }
                }
                if final.outcome == .failed || final.outcome == .needsAttention { self.failedSession = card.id }
                if final.outcome == .failed || final.outcome == .needsAttention { self.message = summary }
                let now = ProcessInfo.processInfo.systemUptime
                let release = final.snapSoundTime(reducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) ?? now
                self.sequenceTimer = Timer.scheduledTimer(withTimeInterval: max(2.35, release - now + 1.32), repeats: false) { [weak self] _ in
                    guard let self else { return }
                    self.sequence = nil
                    if final.outcome == .verified, self.current?.id == card.id, self.detail == nil, self.message.isEmpty {
                        self.message = summary
                    }
                }
            }
            return nil
        }
    }
}


extension Engine {
    func unlistedProjects() throws -> [RecordedProject] {
        guard let store = coordinator?.store else { return [] }
        return try Policy.current(at: paths.policy).unlisted(store.recordedProjects())
    }

    /// The example button can create records before the user registers any project.
    /// Make that exact demo visible locally without persisting preferences or enabling CLI access.
    func homePolicy() throws -> (policy: Policy, localExample: String?) {
        try homePolicy(from: Policy.current(at: paths.policy))
    }

    func homePolicy(from diskPolicy: Policy, using startingStore: Store? = nil) throws -> (policy: Policy, localExample: String?) {
        var policy = diskPolicy
        let root = paths.support.appendingPathComponent("MOCK_Project").path
        let id = ProjectIdentity.projectId(root: root)
        guard policy.project(containing: root) == nil, let store = startingStore ?? coordinator?.store,
              try store.project(id)?.root == root,
              try store.db.query("SELECT 1 FROM events WHERE project_id=? AND origin!=? LIMIT 1",
                                 [.text(id), .text(EventOrigin.devMock.rawValue)]).isEmpty else { return (policy, nil) }
        policy.projects.append(Policy.Project(root: root))
        return (policy, root)
    }

    func graph(_ id: String) throws -> (graph: BrainGraph, policy: Policy) {
        let disk = try Policy.current(at: paths.policy)
        let policy = try homePolicy(from: disk).policy
        guard let scope = policy.projects.first(where: { ProjectIdentity.projectId(root: $0.root) == id }),
              let snap = coordinator else { throw ContextError.denied }
        return (try snap.verifiedGraph(project: scope, policy: policy), disk)
    }
    static let handoffDenied = "인계하려면 터미널 읽기와 문서에 포함된 모든 세션의 본문 읽기를 허용하세요."

    func handoff(for card: Card) throws -> VerifiedHandoff? {
        let policy = try Policy.current(at: paths.policy)
        guard let scope = policy.project(containing: card.session.projectRoot),
              scope.root == card.session.projectRoot else { throw ContextError.denied }
        guard let coordinator else { throw CocoaError(.fileReadUnknown) }
        return try coordinator.verifiedHandoff(project: scope, policy: policy)
    }

    func sourceDetail(for card: Card) throws -> PanelModel.Detail {
        guard let snap = coordinator else { throw CocoaError(.fileReadUnknown) }
        let s = card.session
        guard (try? homePolicy().policy.allowsPanelText(agent: s.agentType, sessionId: s.sessionId,
                                                        root: s.projectRoot)) == true else {
            return PanelModel.Detail(session: card.id, sources: [], handoff: nil,
                                     handoffNote: "현재 설정에서는 이전 요청과 출처 본문을 표시하지 않습니다.")
        }
        let sources = try snap.store.recentSources(session: card.id)
        let handoff: VerifiedHandoff?
        let note: String?
        do {
            handoff = try self.handoff(for: card)
            note = nil
        } catch ContextError.denied {
            handoff = nil
            note = Self.handoffDenied
        } catch {
            handoff = nil
            note = "인계 문서 또는 읽기 정책 검증 실패"
        }
        return PanelModel.Detail(session: card.id, sources: sources, handoff: handoff,
                                 handoffNote: note)
    }
}

extension PanelModel {
    func discardPendingText(root: String, confirm: ((PendingTextPlan) -> Bool)? = nil) {
        guard ready, !busy, !processing, sequence == nil else { message = Self.busyNote; return }
        withStorage { [weak self] engine in
            let result = Result { () throws -> PendingTextPlan in
                guard let store = engine.coordinator?.store else { throw CocoaError(.fileReadUnknown) }
                return try store.previewTextDiscard(root: root, policyURL: engine.paths.policy)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                guard case .success(let plan) = result else {
                    self.message = "미저장 본문을 확인하지 못했습니다. 수집 설정을 확인하세요."
                    return
                }
                guard plan.count > 0 else {
                    self.message = "현재 원장에 버릴 본문이 없습니다. 수신 대기 중인 기록은 처리 후 다시 확인하세요."
                    return
                }
                let agreed = confirm?(plan) ?? (Self.discardAlert(plan).runModal() == .alertSecondButtonReturn)
                guard agreed else { return }
                guard !self.busy, !self.processing, self.sequence == nil else { self.message = Self.busyNote; return }
                self.run { engine in
                    guard let store = engine.coordinator?.store else { throw CocoaError(.fileReadUnknown) }
                    do {
                        try store.discardText(plan, policyURL: engine.paths.policy)
                        return "미저장 본문 \(plan.count)건을 버렸습니다. 기록 시각과 종류는 남았습니다."
                    } catch {
                        return "본문을 버리지 않았습니다. 설정과 미저장 건수를 다시 확인하세요."
                    }
                }
            }
        }
    }

    static func discardAlert(_ plan: PendingTextPlan) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "미저장 본문 \(plan.count)건만 버릴까요?"
        alert.informativeText = """
        \(plan.root)

        현재 허용된 세션에서 아직 스냅하지 않은 요청·응답·명령의 본문을 원장에서 지웁니다. 되돌릴 수 없습니다.

        시각·종류·파일 경로 등은 남습니다. 수신 대기 파일, 제외된 세션, 기존 스냅과 위키는 그대로 둡니다.
        """
        alert.addButton(withTitle: "취소")
        alert.addButton(withTitle: "본문만 버리기").hasDestructiveAction = true
        return alert
    }
}
