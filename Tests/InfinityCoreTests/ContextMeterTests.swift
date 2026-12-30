import Foundation
import Testing
@testable import InfinityCore

private struct MeterFixture {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let root = URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath().appendingPathComponent("MOCK-meter").path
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
    #expect(meter.percent(for: f.session, now: f.now.addingTimeInterval(120)) == nil)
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
