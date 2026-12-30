import Foundation
import Testing
@testable import InfinityCore

private struct MeterFixture {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let root = URL(fileURLWithPath: "/tmp/MOCK-meter").standardizedFileURL.resolvingSymlinksInPath().path
    var policy: Policy { Policy(projects: [.init(root: root)]) }
    var session: SessionInfo {
        SessionInfo(sessionKey: "claude:abc", agentType: .claude, sessionId: "abc", projectId: "p_test",
                    projectRoot: root, status: .waitingInput, lastEventAt: now, lastPrompt: nil,
                    unsnappedCount: 1, hasMockEvents: false, contextUsage: nil)
    }
    func claude(_ percent: String = "90", policy given: Policy? = nil, after: Double = 0) -> ContextSample? {
        let json = """
            {"session_id":"abc","cwd":"\(root)","context_window":{"used_percentage":\(percent)},
             "rate_limits":{"five_hour":{"used_percentage":1}},"prompt":"not retained"}
            """
        return ContextSample.parse(Data(json.utf8), agent: .claude, cwd: "/", policy: given ?? policy,
                                   now: now.addingTimeInterval(after))
    }
}

@Test func meterProviderFieldsAndBoundaries() throws {
    let f = MeterFixture()
    #expect(f.claude("0")?.percent == 0)
    #expect(f.claude("89.99")?.percent == 89.99)
    #expect(f.claude("100")?.percent == 100)
    for bad in ["null", "false", "-1", "101", "\"90\""] {
        #expect(f.claude(bad)?.percent == nil)
    }
    let codex = Data(#"{"method":"thread/tokenUsage/updated","params":{"threadId":"abc","tokenUsage":{"last":{"totalTokens":20},"total":{"totalTokens":90000},"modelContextWindow":200}}}"#.utf8)
    let sample = try #require(ContextSample.parse(codex, agent: .codex, cwd: f.root, policy: f.policy))
    #expect(sample.percent == 10)
    #expect(sample.key != f.claude()?.key)
    let paseo = Data(#"{"provider":"claude","sessionId":"abc","cwd":"/tmp/MOCK-meter","contextWindowUsedTokens":10,"contextWindowMaxTokens":20}"#.utf8)
    let via = try #require(ContextSample.parse(paseo, agent: .paseo, cwd: "/", policy: f.policy, now: f.now))
    #expect(via.key == f.claude()?.key)
    var meter = ContextMeter()
    meter.receive([via], now: f.now)
    #expect(meter.isEmpty)
    meter.receive([via], now: f.now, paseoEnabled: true)
    #expect(meter.percent(for: f.session, now: f.now) == 50)
    meter.receive([], now: f.now)
    #expect(meter.isEmpty)
    #expect(ContextSample.parse(codex, agent: .codex, cwd: "/", policy: f.policy) == nil)
    #expect(ContextSample.parse(codex, agent: .codex, cwd: f.root, policy: nil) == nil)
}

@Test func meterRespectsPolicyAndDropsUnneededFields() throws {
    let f = MeterFixture()
    var policy = f.policy
    policy.paused = true
    #expect(f.claude(policy: policy) == nil)
    policy.paused = false
    policy.projects[0].mode = .listedSessions
    #expect(f.claude(policy: policy) == nil)
    policy.sessionsAllow = ["claude:abc"]
    let sample = try #require(f.claude(policy: policy))
    let data = try JSONEncoder().encode(sample)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(object.keys) == ["source", "key", "percent", "measuredAt"])
    #expect(!String(decoding: data, as: UTF8.self).contains("not retained"))
    policy.sessionsDeny = policy.sessionsAllow
    #expect(f.claude(policy: policy) == nil)
    policy.sessionsDeny = []
    policy.projects[0].excluded = true
    #expect(f.claude(policy: policy) == nil)
}

@Test func endedSessionKeepsItsLastValueOnlyForTheSaveItsEndingScheduled() throws {
    let f = MeterFixture()
    var meter = ContextMeter()
    func event(_ type: EventType, after: TimeInterval) -> CommonEvent {
        CommonEvent(agentType: .claude, sessionId: "abc", projectId: "p_test", projectRoot: f.root,
                    eventType: type, timestamp: f.now.addingTimeInterval(after), origin: .hook, sourceName: "test")
    }
    meter.receive([try #require(f.claude())], now: f.now)
    var ended = f.session
    ended.status = .completed
    // A live session never gets a parting value, and an ended one never gets a live gauge.
    #expect(meter.partingReading(for: ended, now: f.now) == nil)
    meter.invalidate(event(.sessionEnded, after: 5))
    #expect(!meter.isEmpty && meter.percent(for: f.session, now: f.now) == nil)
    #expect(meter.percent(for: ended, now: f.now.addingTimeInterval(25)) == nil)
    #expect(meter.partingReading(for: f.session, now: f.now.addingTimeInterval(25)) == nil)
    #expect(meter.partingReading(for: ended, now: f.now.addingTimeInterval(25))?.percent == 90)
    var other = ended
    other.sessionId = "other"
    #expect(meter.partingReading(for: other, now: f.now.addingTimeInterval(25)) == nil)
    #expect(meter.partingReading(for: ended, now: f.now.addingTimeInterval(5 + ContextMeter.partingLifetime)) == nil)
    // A second ending (a hook delivered twice) does not erase it.
    meter.invalidate(event(.sessionEnded, after: 6))
    #expect(meter.partingReading(for: ended, now: f.now.addingTimeInterval(25))?.percent == 90 && !meter.isEmpty)
    // The same session starting again drops it.
    meter.invalidate(event(.sessionStarted, after: 30))
    #expect(meter.partingReading(for: ended, now: f.now.addingTimeInterval(31)) == nil)

    // A session that waited a long time at its value and then ended still has it for that save.
    meter.receive([try #require(f.claude())], now: f.now)
    meter.invalidate(event(.sessionEnded, after: 1200))
    #expect(meter.partingReading(for: ended, now: f.now.addingTimeInterval(1220))?.percent == 90)
    meter.invalidate(event(.sessionStarted, after: 1230))
    // A compaction leaves nothing behind.
    meter.receive([try #require(f.claude("95", after: 200))], now: f.now.addingTimeInterval(200))
    meter.invalidate(event(.compactStarted, after: 201))
    meter.invalidate(event(.sessionEnded, after: 202))
    #expect(meter.partingReading(for: ended, now: f.now.addingTimeInterval(203)) == nil)
}

@Test func doctorCanTellNeverConnectedFromConnectedWithoutANumber() throws {
    let f = MeterFixture()
    let support = FileManager.default.temporaryDirectory.appendingPathComponent("MOCK-meter-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: support) }
    #expect(MeterReceipts.load(from: support).lines().isEmpty)
    var receipts = MeterReceipts()
    #expect(receipts.note([try #require(f.claude())]))
    #expect(!receipts.note([try #require(f.claude("91", after: 1))]))       // same state: no rewrite needed
    #expect(!receipts.note([try #require(f.claude("null", after: -5))]))    // an older report never wins
    receipts.save(to: support)
    let file = support.appendingPathComponent("meter-receipts.json")
    let text = try String(contentsOf: file, encoding: .utf8)
    // Which source and when. No session, project, percentage or text.
    let object = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let sources = try #require(object["sources"] as? [String: [String: Any]])
    #expect(Set(object.keys) == ["sources"] && Set(sources.keys) == ["claude"])
    #expect(Set(try #require(sources["claude"]).keys) == ["at", "measured"])
    #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    let loaded = MeterReceipts.load(from: support)
    #expect(loaded == receipts)
    #expect(loaded.lines(now: f.now.addingTimeInterval(31)) == ["Claude 상태 줄 · 30초 전 · 수치 있음"])
    // Another session of the same source without a number does not flip a fresh "has a number".
    #expect(!receipts.note([try #require(f.claude("null", after: 60))]))
    #expect(receipts.lines(now: f.now.addingTimeInterval(61)).first?.hasSuffix("수치 있음") == true)
    #expect(receipts.note([try #require(f.claude("null", after: 200))]))
    #expect(receipts.lines(now: f.now.addingTimeInterval(500)) == ["Claude 상태 줄 · 5분 전 · 수치 없음(Unknown)"])
}

@Test func anEstimateDoesNotReadLikeAMeasurement() {
    #expect(ContextSample.short(91.9, source: .claude) == "91%")
    #expect(ContextSample.short(12, source: .paseo) == "12%")
    #expect(ContextSample.short(91.9, source: .codex) == "약 91%")
}

@Test func meterSessionIsolationExpirationAndReset() throws {
    let f = MeterFixture()
    var meter = ContextMeter()
    let sample = try #require(f.claude())
    let old = try #require(f.claude("20", after: -1))
    meter.receive([sample, old], now: f.now)
    #expect(meter.percent(for: f.session, now: f.now) == 90)
    var other = f.session
    other.projectRoot += "/other"
    #expect(meter.percent(for: other, now: f.now) == nil)
    other = f.session
    other.hasMockEvents = true
    #expect(meter.percent(for: other, now: f.now) == nil)
    // While the agent works, a value nobody refreshed for two minutes is no longer claimed.
    var working = f.session
    working.status = .running
    #expect(meter.percent(for: working, now: f.now.addingTimeInterval(119)) == 90)
    #expect(meter.percent(for: working, now: f.now.addingTimeInterval(120)) == nil)
    // A session waiting for its user has not changed: the value after its last turn stands,
    // through later arrivals for other sessions, until a request, compaction or ending clears it.
    #expect(meter.percent(for: f.session, now: f.now.addingTimeInterval(1800)) == 90)
    #expect(meter.receive([], now: f.now.addingTimeInterval(60)) == false)
    #expect(meter.receive([], now: f.now.addingTimeInterval(1800)) == true)      // it stopped being fresh: redraw
    #expect(meter.receive([], now: f.now.addingTimeInterval(1900)) == false)
    #expect(meter.percent(for: f.session, now: f.now.addingTimeInterval(1900)) == 90)
    #expect(meter.percent(for: f.session, now: f.now.addingTimeInterval(ContextSample.settledLifetime)) == nil)
    meter.invalidate(CommonEvent(agentType: .claude, sessionId: "abc", projectId: "p_test", projectRoot: f.root,
        eventType: .promptSubmitted, timestamp: f.now.addingTimeInterval(1901), origin: .hook, sourceName: "test"))
    #expect(meter.percent(for: f.session, now: f.now.addingTimeInterval(1902)) == nil)
    meter.receive([sample], now: f.now)
    meter.invalidate(CommonEvent(agentType: .claude, sessionId: "abc", projectId: "p_test",
        projectRoot: f.root, eventType: .compactStarted, timestamp: f.now, origin: .hook, sourceName: "test"))
    #expect(meter.isEmpty)
    let missing = try #require(f.claude("null", after: 1))
    meter.receive([sample, missing], now: f.now.addingTimeInterval(1))
    #expect(meter.percent(for: f.session, now: f.now.addingTimeInterval(1)) == nil)
}

@Test func highContextIsOnlyARestriction() throws {
    var project = MeterFixture().policy.projects[0]
    #expect(!project.allowsQuietSnap(percent: 100))
    project.autoSnap = true
    #expect(project.allowsQuietSnap(percent: nil))
    project.highContextOnly = true
    #expect(!project.allowsQuietSnap(percent: nil))
    #expect(!project.allowsQuietSnap(percent: 89.99))
    #expect(project.allowsQuietSnap(percent: 90))
    project.wiki = false
    #expect(!project.allowsQuietSnap(percent: 100))
}

@Test func directUsageWinsAndAnUnavailableWindowClearsRatherThanRepeats() throws {
    let f = MeterFixture()
    let now = f.now.addingTimeInterval(1)
    let direct = try #require(f.claude("42"))
    let data = Data(#"{"provider":"claude","sessionId":"abc","cwd":"/tmp/MOCK-meter","contextWindowUsedTokens":96,"contextWindowMaxTokens":100}"#.utf8)
    let bridge = try #require(ContextSample.parse(data, agent: .paseo, cwd: "/", policy: f.policy, now: now))
    var meter = ContextMeter()
    meter.receive([direct, bridge], now: now, paseoEnabled: true)
    #expect(meter.percent(for: f.session, now: now) == 42)
    for input in ["true", "\"91\"", "{}", "null"] {
        let invalid = try #require(f.claude(input, after: 1))
        meter.receive([bridge, invalid], now: now, paseoEnabled: true)
        #expect(meter.percent(for: f.session, now: now) == nil)
    }
    let missing = Data(#"{"session_id":"abc","workspace":{"current_dir":"/tmp/MOCK-meter"}}"#.utf8)
    let cleared = try #require(ContextSample.parse(missing, agent: .claude, cwd: "/", policy: f.policy, now: now))
    meter.receive([bridge, cleared], now: now, paseoEnabled: true)
    #expect(meter.percent(for: f.session, now: now) == nil)
    let totalOnly = Data(#"{"method":"thread/tokenUsage/updated","params":{"threadId":"abc","tokenUsage":{"total":{"totalTokens":999},"modelContextWindow":1000}}}"#.utf8)
    let codex = try #require(ContextSample.parse(totalOnly, agent: .codex, cwd: f.root, policy: f.policy, now: now))
    #expect(codex.percent == nil)
}

@Test func paseoCanDisplayAPermittedListingButCannotSnapIt() throws {
    let f = MeterFixture()
    var policy = f.policy
    let data = Data(#"{"provider":"claude","sessionId":"abc","paseoId":"p1","cwd":"/tmp/MOCK-meter","contextWindowUsedTokens":94,"contextWindowMaxTokens":100}"#.utf8)
    let sample = try #require(ContextSample.parse(data, agent: .paseo, cwd: "/", policy: policy, now: f.now))
    var listing = f.session
    listing.viaPaseo = true
    listing.sessionId = "paseo-p1"
    var meter = ContextMeter()
    meter.receive([sample], now: f.now, paseoEnabled: true)
    #expect(meter.reading(for: listing, now: f.now, allowListing: true)?.percent == 94)
    #expect(meter.percent(for: listing, now: f.now) == nil)
    #expect(meter.percent(for: f.session, now: f.now) == 94)
    listing.projectRoot += "/elsewhere"
    #expect(meter.reading(for: listing, now: f.now, allowListing: true) == nil)
    policy.sessionsDeny = ["claude:paseo-p1"]
    let denied = try #require(ContextSample.parse(data, agent: .paseo, cwd: "/", policy: policy, now: f.now))
    #expect(denied.listingKey == nil)
    policy.sessionsDeny = ["claude:abc"]
    #expect(ContextSample.parse(data, agent: .paseo, cwd: "/", policy: policy, now: f.now) == nil)
    #expect(!policy.hasSameMeterScope(as: f.policy))
    policy = f.policy
    policy.projects[0].highContextOnly = true
    #expect(policy.hasSameMeterScope(as: f.policy))
}

@Test func antigravityCLIListingUsesTheNativeProviderName() throws {
    let f = MeterFixture()
    let list = Data(#"[{"id":"p1","provider":"antigravity-cli/model","status":"idle","cwd":"/tmp/MOCK-meter"}]"#.utf8)
    let rows = try PaseoLink.evaluate(list: list, permits: nil, policy: f.policy, mock: true)
    #expect(rows.events.count == 1)
    #expect(rows.events.first?.agentType == .antigravity)
    #expect(rows.events.first?.sessionId == "paseo-p1")
    #expect(rows.events.first?.eventType == .statusObserved)
}

@Test func meterPipeDoesNotQueueToDisk() throws {
    let base = ProcessInfo.processInfo.environment["INOTCH_TEST_ROOT"] ?? "build/tests"
    let dir = URL(fileURLWithPath: base).appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let sample = try #require(MeterFixture().claude())
    #expect(!ContextPipe.send(sample, support: dir))
    let pipe = try #require(ContextPipe(support: dir))
    #expect(ContextPipe.send(sample, support: dir))
    #expect(pipe.drain() == [sample])
    #expect(pipe.drain().isEmpty)
    let file = dir.appendingPathComponent("context-v1.fifo")
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect((attributes[.size] as? NSNumber)?.intValue == 0)
}

@Test func codexEstimateCannotReplacePaseoOrSurviveCompactionReplay() throws {
    let f = MeterFixture()
    var session = f.session
    session.agentType = .codex
    session.sessionKey = "codex:abc"
    func bridge(_ used: Int, _ seconds: Double) throws -> ContextSample {
        let json = #"{"provider":"codex","sessionId":"abc","cwd":"/tmp/MOCK-meter","contextWindowUsedTokens":\#(used),"contextWindowMaxTokens":100}"#
        return try #require(ContextSample.parse(Data(json.utf8), agent: .paseo, cwd: "/", policy: f.policy,
                                               now: f.now.addingTimeInterval(seconds)))
    }
    let data = Data(#"{"method":"thread/tokenUsage/updated","params":{"threadId":"abc","tokenUsage":{"last":{"totalTokens":99},"modelContextWindow":100}}}"#.utf8)
    let estimate = try #require(ContextSample.parse(data, agent: .codex, cwd: f.root, policy: f.policy, now: f.now))
    #expect(estimate.measuredForSnap == nil)
    #expect(try bridge(93, 0).measuredForSnap == 93)
    for samples in [[estimate, try bridge(93, 0)], [try bridge(93, 0), estimate]] {
        var meter = ContextMeter()
        meter.receive(samples, now: f.now, paseoEnabled: true)
        #expect(meter.reading(for: session, now: f.now)?.source == .paseo)
        meter.invalidate(CommonEvent(agentType: .codex, sessionId: "abc", projectId: "p_test", projectRoot: f.root,
                                     eventType: .compactCompleted, timestamp: f.now.addingTimeInterval(1), origin: .hook, sourceName: "test"))
        let now = f.now.addingTimeInterval(3)
        meter.receive([try bridge(93, 2)], now: now, paseoEnabled: true)
        #expect(meter.reading(for: session, now: now) == nil)
        meter.receive([try bridge(12, 3)], now: now, paseoEnabled: true)
        #expect(meter.percent(for: session, now: now) == 12)
    }
}

@Test func waitingPaseoReadingSurvivesLateCodexEstimateUntilEndOrCompaction() throws {
    let f = MeterFixture()
    var session = f.session
    session.agentType = .codex
    session.sessionKey = "codex:abc"
    func time(_ offset: Double) -> Date { f.now.addingTimeInterval(offset) }
    func sample(_ source: AgentType, _ value: Int, _ offset: Double) throws -> ContextSample {
        let direct = #"{"method":"thread/tokenUsage/updated","params":{"threadId":"abc","tokenUsage":{"last":{"totalTokens":\#(value)},"modelContextWindow":100}}}"#
        let bridge = #"{"provider":"codex","sessionId":"abc","cwd":"/tmp/MOCK-meter","contextWindowUsedTokens":\#(value),"contextWindowMaxTokens":100}"#
        return try #require(ContextSample.parse(Data((source == .paseo ? bridge : direct).utf8), agent: source,
                                               cwd: f.root, policy: f.policy, now: time(offset)))
    }
    func event(_ type: EventType, _ offset: Double) -> CommonEvent {
        CommonEvent(agentType: .codex, sessionId: "abc", projectId: "p_test", projectRoot: f.root,
                    eventType: type, timestamp: time(offset), origin: .hook, sourceName: "MOCK")
    }
    var meter = ContextMeter()
    meter.receive([try sample(.paseo, 93, 0)], now: f.now, paseoEnabled: true)
    meter.receive([try sample(.codex, 18, 1800)], now: time(1800), paseoEnabled: true)
    #expect(meter.reading(for: session, now: time(1801))?.measuredForSnap == 93)
    var working = session
    working.status = .running
    working.lastEventAt = time(1800)
    #expect(meter.reading(for: working, now: time(1801))?.percent == 18)
    #expect(meter.reading(for: working, now: time(1801))?.measuredForSnap == nil)
    #expect(meter.reading(for: working, now: time(1920)) == nil)
    var idle = session
    idle.status = .idle
    #expect(meter.reading(for: idle, now: time(1801))?.measuredForSnap == 93)
    var ended = session
    ended.status = .completed
    var ending = meter
    ending.invalidate(event(.sessionEnded, 1802))
    #expect(ending.partingReading(for: ended, now: time(1822))?.measuredForSnap == 93)
    ending.receive([], now: time(1823), paseoEnabled: false)
    #expect(ending.partingReading(for: ended, now: time(1823)) == nil)
    meter.invalidate(event(.compactCompleted, 1802))
    meter.receive([try sample(.paseo, 93, 1803)], now: time(1803), paseoEnabled: true)
    #expect(meter.reading(for: session, now: time(1803)) == nil)
    meter.receive([try sample(.paseo, 12, 1804)], now: time(1804), paseoEnabled: true)
    #expect(meter.reading(for: session, now: time(1804))?.measuredForSnap == 12)
    meter.invalidate(event(.promptSubmitted, 1805))
    meter.receive([try sample(.codex, 99, 1806)], now: time(1806), paseoEnabled: true)
    #expect(meter.reading(for: session, now: time(1806))?.percent == 99)
    meter.invalidate(event(.sessionEnded, 1807))
    #expect(meter.partingReading(for: ended, now: time(1827))?.measuredForSnap == nil)
}

/// 같은 프로젝트에서 Claude와 Codex가 같은 공급자 세션 ID로 동시에 일할 때: 사용량은 에이전트별로 따로이고,
/// 한쪽의 압축·종료가 다른 쪽 값을 지우지 않으며, Codex의 추정치는 다른 쪽의 실제값이 되지 않는다.
@Test func twoAgentsWithTheSameSessionIdInOneProjectKeepSeparateReadings() throws {
    let f = MeterFixture()
    func time(_ offset: Double) -> Date { f.now.addingTimeInterval(offset) }
    var codex = f.session
    codex.agentType = .codex
    codex.sessionKey = "codex:abc"
    let estimate = Data(#"{"method":"thread/tokenUsage/updated","params":{"threadId":"abc","tokenUsage":{"last":{"totalTokens":40},"modelContextWindow":100}}}"#.utf8)
    func event(_ agent: AgentType, _ type: EventType, _ offset: Double) -> CommonEvent {
        CommonEvent(agentType: agent, sessionId: "abc", projectId: "p_test", projectRoot: f.root,
                    eventType: type, timestamp: time(offset), origin: .hook, sourceName: "MOCK")
    }
    var meter = ContextMeter()
    meter.receive([try #require(f.claude("90")),
                   try #require(ContextSample.parse(estimate, agent: .codex, cwd: f.root, policy: f.policy, now: f.now))], now: f.now)
    #expect(meter.reading(for: f.session, now: time(1))?.measuredForSnap == 90)
    let guess = try #require(meter.reading(for: codex, now: time(1)))
    #expect(guess.percent == 40 && guess.measuredForSnap == nil)

    // Codex가 압축해도 Claude의 실제값은 그대로다.
    var afterCompaction = meter
    afterCompaction.invalidate(event(.codex, .compactCompleted, 2))
    #expect(afterCompaction.reading(for: codex, now: time(3)) == nil)
    #expect(afterCompaction.reading(for: f.session, now: time(3))?.measuredForSnap == 90)

    // Claude가 끝나도 Codex의 추정치는 실제값으로 바뀌지 않고, 끝난 Claude의 값이 Codex에 붙지 않는다.
    meter.invalidate(event(.claude, .sessionEnded, 2))
    var ended = f.session
    ended.status = .completed
    #expect(meter.reading(for: ended, now: time(3)) == nil)
    #expect(meter.partingReading(for: ended, now: time(3))?.measuredForSnap == 90)
    var endedCodex = codex
    endedCodex.status = .completed
    #expect(meter.partingReading(for: endedCodex, now: time(3)) == nil)
    let still = try #require(meter.reading(for: codex, now: time(3)))
    #expect(still.percent == 40 && still.measuredForSnap == nil)
}
