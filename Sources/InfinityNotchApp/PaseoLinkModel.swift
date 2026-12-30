import Foundation
import InfinityCore

/// Paseo status link state for the panel. Off by default; the user turns it on in settings.
/// Only the agent list/status is read (`paseo ls --json`); conversations are never read.
final class PaseoLinkState: ObservableObject {
    /// Two CLI processes per cycle (list + pending permissions), each ~0.3 s on this Mac → poll every 10 s.
    static let interval: TimeInterval = 10
    /// After this long without a successful listing, Paseo-observed rows show "확인 불가".
    static var staleAfter: TimeInterval {
        ProcessInfo.processInfo.environment["INOTCH_PASEO_STALE"].flatMap(TimeInterval.init) ?? 30
    }
    @Published var enabled = false
    @Published var lastSuccess: Date?
    @Published var lastError: String?
    var running = false
    // 목록과 승인 조회는 별도의 작업 큐에서 실행된다. 껐다가 다시 켜도 이전 요청은 무효다.
    private let revisionLock = NSLock()
    private var revision: UInt64 = 0
    var connectionRevision: UInt64 { revisionLock.withLock { revision } }
    func invalidatePolls() { revisionLock.withLock { revision &+= 1 } }
    var savingChanges = 0
    var lastAttempt = Date.distantPast
    /// Staleness last applied to the displayed rows; the 1 s timer redraws when it flips between polls.
    var appliedStale = false

    func isStale(now: Date = Date()) -> Bool {
        guard enabled else { return false }
        guard let lastSuccess else { return lastAttempt != .distantPast }
        return now.timeIntervalSince(lastSuccess) > Self.staleAfter
    }

    var summary: String {
        guard enabled else { return "Paseo 상태 연결 꺼짐" }
        if let lastError { return "Paseo 확인 불가 · " + lastError }
        if let lastSuccess { return "Paseo 마지막 확인 " + lastSuccess.formatted(date: .omitted, time: .standard) }
        return "Paseo 연결 확인 중"
    }
}

extension PanelModel {
    func loadPaseoLink(support: URL) {
        paseoLink.enabled = PaseoLink.Setting.load(from: support).enabled
    }

    func setPaseoLink(_ enabled: Bool) {
        paseoLink.savingChanges += 1
        paseoLink.invalidatePolls()
        withStorage { [self] engine in
            do {
                try PaseoLink.Setting(enabled: enabled).save(to: engine.paths.support)
                DispatchQueue.main.async {
                    self.paseoLink.savingChanges -= 1
                    self.paseoLink.enabled = enabled
                    self.paseoLink.lastSuccess = nil
                    self.paseoLink.lastError = nil
                    self.paseoLink.lastAttempt = .distantPast
                    self.linkStateChanged()
                }
            } catch {
                DispatchQueue.main.async {
                    self.paseoLink.savingChanges -= 1
                    self.message = "Paseo 연결 설정을 저장할 수 없습니다."
                }
            }
        }
    }

    /// Development checks shorten the cycle with INOTCH_PASEO_INTERVAL (seconds).
    static var pollInterval: TimeInterval {
        ProcessInfo.processInfo.environment["INOTCH_PASEO_INTERVAL"].flatMap(TimeInterval.init) ?? PaseoLinkState.interval
    }

    /// Called from the 1 s timer. Runs the CLI off the storage queue; spool writes and absence marking
    /// happen on the storage queue so they serialize with normal ingestion.
    func pollPaseo(now: Date = Date()) {
        let link = paseoLink
        // Crossing the stale threshold happens between results (or during an 8 s CLI timeout): redraw on the flip.
        if link.enabled && link.isStale(now: now) != link.appliedStale { linkStateChanged() }
        guard ready, link.enabled, link.savingChanges == 0, !link.running, now.timeIntervalSince(link.lastAttempt) >= Self.pollInterval else { return }
        let revision = link.connectionRevision
        link.running = true
        link.lastAttempt = now
        let environment = ProcessInfo.processInfo.environment
        let mock = environment["INOTCH_PASEO_MOCK"] == "1"
        DispatchQueue.global(qos: .utility).async { [self] in
            let outcome: Result<(Data, Data?), PaseoLink.PollError>
            if let cli = PaseoLink.locate(environment: environment) {
                do {
                    guard link.connectionRevision == revision else { throw CancellationError() }
                    let list = try PaseoLink.run(cli: cli, arguments: PaseoLink.listArguments)
                    guard link.connectionRevision == revision else { throw CancellationError() }
                    // Pending permissions are best effort: a failure here still keeps the listing.
                    let permits = try? PaseoLink.run(cli: cli, arguments: PaseoLink.permitArguments)
                    outcome = .success((list, permits))
                }
                catch let error as PaseoLink.PollError { outcome = .failure(error) }
                catch { outcome = .failure(.unreadable) }
            } else { outcome = .failure(.cliMissing) }
            withStorage { engine in
                guard link.connectionRevision == revision else {
                    DispatchQueue.main.async { link.running = false }
                    return
                }
                var failure: String?
                switch outcome {
                case .success(let (list, permits)):
                    do {
                        let policy = try? Policy.load(from: engine.paths.policy).get()
                        let result = try PaseoLink.evaluate(list: list, permits: permits, policy: policy, mock: mock)
                        guard let store = engine.coordinator?.store else { throw CocoaError(.fileReadUnknown) }
                        // Status-only rows go straight to the ledger's session table: no file per agent per poll.
                        for event in result.events { try store.insert(event) }
                        try store.markAbsentPaseoAgents(present: result.present, origin: mock ? .devMock : .paseoSnapshot,
                                                         observations: result.events)
                    } catch { failure = "목록 형식을 읽을 수 없습니다" }
                case .failure(let error):
                    switch error {
                    case .cliMissing: failure = "Paseo CLI를 찾을 수 없습니다"
                    case .timeout: failure = "응답 시간 초과"
                    case .exit(let code): failure = "Paseo 종료 코드 \(code)"
                    case .unreadable: failure = "목록 형식을 읽을 수 없습니다"
                    }
                }
                DispatchQueue.main.async {
                    link.running = false
                    guard link.connectionRevision == revision else { return }
                    if let failure { link.lastError = failure } else {
                        link.lastError = nil
                        link.lastSuccess = Date()
                    }
                    self.linkStateChanged()
                    self.poll()
                    if failure == nil { self.run { _ in nil } }
                }
            }
        }
    }
}
