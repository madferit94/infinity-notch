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
    // 단계별 시간: 어느 단계가 저장 횟수에 따라 느려지는지 처음 50회와 마지막 50회를 나눠 보여 준다.
    var stages: [String: [Double]] = [:], order: [String] = []
    coordinator.hooks.stageTiming = { name, seconds in
        if stages[name] == nil { order.append(name) }
        stages[name, default: []].append(seconds * 1000)
    }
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
    func median(_ samples: ArraySlice<Double>) -> Double {
        let sorted = samples.sorted(), n = sorted.count
        return n == 0 ? 0 : (sorted[(n - 1) / 2] + sorted[n / 2]) / 2
    }
    for name in order {
        guard let samples = stages[name], samples.count == 300 else { continue }
        print("stage", name, "first50_median_ms", median(samples.prefix(50)), "last50_median_ms", median(samples.suffix(50)))
    }
    exit(0)
}

// 조건마다 빈 원장으로 시작한다. 측정 대상과 보조 프로젝트를 매번 하나씩 만들고,
// 앞선 측정에서 생긴 로그나 할 일이 다음 조건으로 넘어가지 않게 한다.
if CommandLine.arguments.dropFirst().elementsEqual(["split"]) {
    func trial(_ label: String, history: Int, otherSaves: Int) throws {
        let trial = paths.brain.appendingPathComponent(label)
        try FileManager.default.createDirectory(at: trial, withIntermediateDirectories: false)
        let store = try Store(path: trial.appendingPathComponent("memory.db").path)
        let coordinator = SnapCoordinator(store: store, brain: trial)
        let uptime = { ProcessInfo.processInfo.systemUptime }
        var serial = 0
        func lab(_ name: String) throws -> (Policy.Project, String) {
            let folder = trial.appendingPathComponent("MOCK-" + name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let scope = Policy.Project(root: folder.path)
            return (scope, ProjectIdentity.projectId(root: scope.root))
        }
        func add(_ project: (Policy.Project, String)) throws {
            serial += 1
            let body = serial % 10 == 0 ? "[할일 key-\(serial)] 검증 대상 \(serial)" : "개발용 예시 \(serial)"
            let event = CommonEvent(agentType: .codex, sessionId: "MOCK-" + project.1.prefix(8) + "-\(serial % 25)", projectId: project.1,
                                    projectRoot: project.0.root, eventType: .promptSubmitted,
                                    timestamp: Date(timeIntervalSince1970: Double(serial + 100)), origin: .devMock, sourceName: "MOCK",
                                    providerKeys: ["prompt_id": String(serial)], payload: ["text": body], verification: .userStated)
            guard try store.insert(event) else { exit(1) }
        }
        var stages: [String: [Double]] = [:], order: [String] = []
        coordinator.hooks.stageTiming = { name, seconds in
            if stages[name] == nil { order.append(name) }
            stages[name, default: []].append(seconds * 1000)
        }
        func median(_ samples: [Double]) -> Double {
            let sorted = samples.sorted(), n = sorted.count
            return n == 0 ? 0 : (sorted[(n - 1) / 2] + sorted[n / 2]) / 2
        }
        func save(_ project: (Policy.Project, String)) throws -> Double {
            let start = uptime()
            guard try coordinator.snap(projectId: project.1, publicationPolicy: Policy(projects: [project.0])).status == .verified else { exit(1) }
            return (uptime() - start) * 1000
        }
        func fifty(_ label: String, _ project: (Policy.Project, String)) throws {
            stages.removeAll(); order.removeAll()
            var saves = [Double]()
            for _ in 0..<50 { try add(project); saves.append(try save(project)) }
            print(label, "median_ms", median(saves), "max_ms", saves.max() ?? 0)
            for name in order { print(label, "stage", name, "median_ms", median(stages[name] ?? [])) }
        }
        let other = try lab("other"), subject = try lab("subject")
        for _ in 0..<otherSaves { try add(other); _ = try save(other) }
        for _ in 0..<history { try add(subject) }
        _ = try save(subject)
        // 측정 구간의 입력 내용과 세션 순서는 세 조건에서 같다.
        serial = 1000
        try fifty(label, subject)
    }
    try trial("small", history: 1, otherSaves: 1)
    try trial("size", history: 300, otherSaves: 1)
    try trial("count", history: 1, otherSaves: 300)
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
