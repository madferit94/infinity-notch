// 실제 공급자 없이 수신 전후의 검증 스냅을 만드는 검사 전용 도구.
import Foundation
import InfinityCore

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
let fixture = root.deletingLastPathComponent()
let paths = RuntimePaths()
guard root.lastPathComponent == "MOCK-인계", fixture.lastPathComponent.hasPrefix("bridge-"),
      fixture.deletingLastPathComponent().lastPathComponent == "build",
      paths.support.resolvingSymlinksInPath().path == fixture.appendingPathComponent("Support").path,
      paths.brain.resolvingSymlinksInPath().path == fixture.appendingPathComponent("Brain").path,
      CommandLine.arguments.count == 2 else { exit(64) }
let step = CommandLine.arguments[1]
var project = Policy.Project(root: root.path)
project.terminalReadAllowed = true
project.paseoHandoffAllowed = step != "deny"
try Policy(projects: [project]).save(to: paths.policy)
if step == "deny" { exit(0) }
let messages = ["start": "[할일 meter] MOCK 점검\n[결정 store] 로컬 저장 이유: 검증",
                "other": "MOCK 다른 작업", "later": "MOCK 추가 작업", "done": "[완료 meter]"]
guard let message = messages[step] else { exit(64) }
let id = ProjectIdentity.projectId(root: root.path)
let store = try Store(path: paths.brain.appendingPathComponent("memory.db").path)
// 앱의 실제 인계 분기를 시험하려고 자체 생성한 문장에만 훅 출처를 부여한다.
let event = CommonEvent(agentType: .codex, sessionId: "MOCK-" + step, projectId: id, projectRoot: root.path,
                        eventType: .promptSubmitted, origin: .hook, sourceName: "MOCK",
                        payload: ["text": message], verification: .userStated)
guard try store.insert(event) else { exit(1) }
let result = try SnapCoordinator(store: store, brain: paths.brain).snap(projectId: id)
guard result.status == .verified, let snapshot = result.snapId else { exit(1) }
print(id, snapshot)
