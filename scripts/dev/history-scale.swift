// 4개 공급자, 100개 세션으로 나눈 합성 부하. scripts/check-history-scale.sh에서만 실행.
import Foundation
import InfinityCore
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
guard root.lastPathComponent.hasPrefix("scale-"), root.deletingLastPathComponent().lastPathComponent == "build" else {exit(64)}
let paths = RuntimePaths()
guard paths.brain.resolvingSymlinksInPath().path == root.appendingPathComponent("Brain").path,
      paths.support.resolvingSymlinksInPath().path == root.appendingPathComponent("Support").path,
      !FileManager.default.fileExists(atPath: paths.brain.appendingPathComponent("memory.db").path) else { exit(64) }
let store = try Store(path: paths.brain.appendingPathComponent("memory.db").path)
let coordinator = SnapCoordinator(store: store, brain: paths.brain)
let scope = Policy.Project(root: root.path)
let id = ProjectIdentity.projectId(root: scope.root)
func add(_ i: Int) throws {
    let body = i % 10 == 0 ? "[할일 key-\(i)] 검증 대상 \(i)" : "개발용 예시 \(i)"
    let agents: [AgentType] = [.codex, .claude, .antigravity, .hermes]
    let event = CommonEvent(agentType: agents[i%4], sessionId: "MOCK-\(i%100)", projectId: id, projectRoot: root.path,
                            eventType: .promptSubmitted, timestamp: Date(timeIntervalSince1970: Double(i+100)),
                            origin: .devMock, sourceName: "MOCK", providerKeys: ["prompt_id": String(i)],
                            payload: ["text": body], verification: .userStated)
    guard try store.insert(event) else { exit(1) }
}
// 한 번에 쌓은 이력과 여러 번 저장해 누적한 이력은 비용이 다르다.
// 실제 앱처럼 각 파일을 교체하기 전에도 이 시험장의 정책을 다시 읽는다.
if CommandLine.arguments.dropFirst().elementsEqual(["series"]) {
    let policy = Policy(projects: [scope])
    try policy.save(to: paths.policy)
    coordinator.publicationPolicyReader = { try Policy.current(at: paths.policy) }
    var saves = [Double](), lookups = [Double]()
    let uptime = { ProcessInfo.processInfo.systemUptime }
    for i in 1...300 {
        try add(i)
        let start = uptime()
        let result = try coordinator.snap(projectId: id)
        guard result.status == .verified else { print(i, result.error ?? "검증 실패"); exit(1) }
        saves.append((uptime() - start) * 1000)
        if i % 10 == 0 {
            let t = uptime()
            let page = try coordinator.context(project: scope, policy: policy, query: "검증 대상 " + String(i))
            guard page.entries.count == 1, page.entries.first?.citations.count == 1 else { exit(1) }
            lookups.append((uptime() - t) * 1000)
        }
    }
    func report(_ name: String, _ samples: [Double]) {
        let sorted = samples.sorted(), n = sorted.count
        let median = (sorted[(n - 1) / 2] + sorted[n / 2]) / 2
        let p95 = sorted[Int(ceil(0.95 * Double(n))) - 1]
        print(name, n, "median_ms", median, "p95_ms", p95, "max_ms", sorted[n - 1])
    }
    report("all", saves)
    report("first50", Array(saves.prefix(50)))
    report("last50", Array(saves.suffix(50)))
    report("search", lookups)
    exit(0)
}

func measure(_ name: String, _ work: () throws -> Void) rethrows {
    let t = ProcessInfo.processInfo.systemUptime
    try work()
    print(name, (ProcessInfo.processInfo.systemUptime - t) * 1000)
}
try measure("insert_ms") {for i in 1...20000 {try add(i)}}
var timings: [(String, TimeInterval)] = []
coordinator.hooks.stageTiming = { timings.append(($0, $1)) }
func reportStages(_ label: String) {
    for (name, seconds) in timings { print(label + "_" + name + "_ms", seconds * 1000) }
    timings.removeAll(keepingCapacity: true)
}
try measure("batch_ms") {guard try coordinator.snap(projectId: id, publicationPolicy: Policy(projects: [scope])).status == .verified else {exit(1)}}
reportStages("batch")
try add(20001)
try measure("single_ms") {guard try coordinator.snap(projectId: id, publicationPolicy: Policy(projects: [scope])).status == .verified else {exit(1)}}
reportStages("single")
for _ in 0..<5 {
    try measure("sessions_ms") {guard try store.sessions().count == 100 else {exit(1)}}
    try measure("search_ms") {
        let page = try coordinator.context(project: scope, policy: Policy(projects:[scope]), query: "검증 대상 20000")
        guard page.entries.count == 1, page.entries[0].citations.count == 1 else {exit(1)}
    }
}
