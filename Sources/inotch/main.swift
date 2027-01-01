import Foundation
import InfinityCore

let args = Array(CommandLine.arguments.dropFirst())
let paths = RuntimePaths()
umask(0o077)

func ingest() {
    let agent = args.count == 3 && args[1] == "--agent" ? AgentType(rawValue: args[2]) : nil
    func drop(_ reason: DropReason) {
        Spool.logDrop(reason, agent: agent, logURL: paths.support.appendingPathComponent("drops.log"), mock: args.first == "ingest-mock")
    }
    guard let agent else { drop(.unidentified); return }
    var bytes = Data()
    var oversize = false
    do {
        while let chunk = try FileHandle.standardInput.read(upToCount: 65536), !chunk.isEmpty {
            if bytes.count + chunk.count > IngestGate.maxInputBytes { oversize = true }
            if !oversize { bytes.append(chunk) }
        }
        guard !oversize else { drop(.oversize); return }
        let gate = IngestGate(policy: try? Policy.load(from: paths.policy).get())
        switch gate.evaluate(agent: agent, stdin: bytes, paseoAgentId: ProcessInfo.processInfo.environment["PASEO_AGENT_ID"]) {
        case .success(var event):
            if args.first == "ingest-mock" {
                event.origin = .devMock
                event.sourceName = "개발용 예시(MOCK) · " + event.sourceName
            }
            do { _ = try paths.spool.write(event) } catch is Spool.Full { drop(.spoolFull) }
        case .failure(.ignoredObservation): break
        case .failure(let reason): drop(reason)
        }
    } catch { drop(.internalError) }
}

/// Reads one provider report. Never mirror stdin, write a hook record or read conversation files.
func meter(_ agent: AgentType) {
    signal(SIGPIPE, SIG_IGN)
    let prefix = agent.title
    if agent == .paseo && !PaseoLink.Setting.load(from: paths.support).enabled {
        print("Paseo 상태 연결 꺼짐")
        return
    }
    var bytes = Data()
    do {
        while let chunk = try FileHandle.standardInput.read(upToCount: 65536), !chunk.isEmpty {
            guard bytes.count + chunk.count <= IngestGate.maxInputBytes else { throw CLIError.usage }
            bytes.append(chunk)
        }
        let sample = ContextSample.parse(bytes, agent: agent, cwd: FileManager.default.currentDirectoryPath,
                                         policy: try? Policy.load(from: paths.policy).get())
        guard let sample else { throw CLIError.usage }
        let delivered = ContextPipe.send(sample, support: paths.support)
        print(prefix + " · " + ContextSample.label(sample.percent) + (delivered ? "" : " · 노치 미연결"))
    } catch {
        print(prefix + " · " + ContextSample.label(nil))
    }
}

func describe(_ p: Policy.Project) -> String {
    p.root + " · " + (p.excluded == true ? "수집 제외" : "수집 허용") + " · "
        + (p.textMode == .metadataOnly ? "메타데이터만" : "마스킹한 텍스트 포함") + " · "
        + (p.wikiEnabled ? "위키 저장" : "상태 보기만")
        + (p.autoSnapEnabled ? (p.highContextOnly == true ? " · 자동 스냅(90% 이상만)" : " · 자동 스냅") : "")
        + (p.terminalReadAllowed == true ? " · 브레인 읽기 허용" : "")
}

enum CLIError: Error { case usage }

/// Said when a folder is added inside a folder that is already listed.
func insideNote(_ outer: Policy.Project) -> String {
    "이미 허용된 폴더 안의 폴더입니다 · 바깥 폴더(\(outer.root))의 설정보다 넓히지 않고 추가합니다(넓히는 것은 앱 설정에서)."
}
/// Said when a folder is taken out while a folder around it stays listed.
func keptExcludedNote(inside: String) -> String {
    "수집 제외로 바꿨습니다 · 바깥 폴더(\(inside))가 허용되어 있어, 이 폴더의 줄을 지우면 바깥 폴더의 설정으로 다시 수집됩니다. 그래서 줄은 \"수집 제외\"로 남겨 둡니다."
}

/// A path as one shell word, for a command the person is told to type.
func shellWord(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// The request file a waiting command leaves for the app. When the person presses Ctrl-C the file is taken back, so
/// that the app does not act on a request nobody is waiting for. A signal handler may call only a few system
/// functions, hence the C string and `unlink`.
var pendingRequestPath: UnsafeMutablePointer<CChar>?
func withdrawOnInterrupt(_ path: String) {
    pendingRequestPath = strdup(path)
    for number in [SIGINT, SIGTERM, SIGHUP] {
        signal(number) { number in
            if let path = pendingRequestPath { unlink(path) }
            _exit(128 + number)
        }
    }
}

let usage = """
    inotch — Infinity Notch의 터미널 도구 (앱이 켜져 있어야 스냅·수신이 반영됩니다)

    살펴보기
      inotch status                         프로젝트마다 쌓인 결정·남은 작업·세션·저장 안 한 기록 수를 보여 줍니다
      inotch doctor                         허용한 프로젝트, 마지막 수신, 거절된 입력을 보여 줍니다
      inotch project list                   허용한 프로젝트와 설정을 보여 줍니다

    프로젝트 연결
      inotch connect <폴더> --text|--metadata-only [--agents claude,codex] [--auto-snap] [--yes]
                                            허용 + 훅 설치를 한 번에 합니다. --yes 가 없으면 미리보기만 합니다
      inotch disconnect <폴더> [--yes]      훅과 허용을 거둡니다 (저장된 기록은 지우지 않음)
      inotch erase <폴더> [--yes]           그 프로젝트에 대해 저장한 기록을 지웁니다 (연결은 그대로, 파일은 휴지통으로)
      inotch project add <폴더> [--metadata-only] [--wiki-off]
                                            프로젝트를 허용합니다 (--metadata-only: 요청·응답 문장을 저장하지 않음)
      inotch project remove <폴더>          허용을 거둡니다 (저장된 기록은 지우지 않음)
      inotch project auto-snap on|high|off <폴더>   high는 컨텍스트 90% 이상인 경우만 자동 저장
                                            에이전트가 답을 마치면 스스로 스냅할지 정합니다 (기본 꺼짐)
      inotch hooks plan|install|remove|status --agent codex|claude --project <폴더>
                                            그 프로젝트에만 훅을 설치합니다 (plan은 미리보기)
      inotch pause | resume                 모든 수집을 잠시 멈추거나 다시 시작합니다

    저장하고 이어받기
      inotch snap [--project <폴더>] [--wait 초]
                                            새 기록을 위키에 저장합니다 (앱의 Quick Snap과 같음)
      inotch mcp setup                      에이전트가 위키를 직접 조회하게 하는 등록 명령을 보여 줍니다
      inotch mcp hermes                     이 프로젝트 전용 Hermes 읽기 설정 예시를 JSON으로 출력합니다
      inotch mcp codex-session              Codex 한 세션용 브레인 조회 명령을 출력합니다
      inotch ontology [check] [--json]      이 프로젝트의 객체·관계와 규칙 검사 결과 (schema, rules: 정의 보기)
      inotch context status|search|source|handoff|questions --expect-project <id> …
                                            이전 결정·원문·인계 문서를 읽습니다 (프로젝트 폴더 안에서, 읽기 허용 필요)

    에이전트가 부르는 명령 (직접 쓸 일은 없습니다)
      inotch ingest --agent <이름>          훅이 보낸 입력을 받습니다
      inotch meter claude|codex|paseo      상태 줄 또는 사용량 알림 JSON 하나를 받아 노치에 전달합니다
      inotch meter setup                    Claude 한 세션에 쓸 상태 줄 설정을 JSON으로 출력합니다
      inotch mcp [--expect-project <id>]    읽기 전용 MCP 서버로 동작합니다
    """

switch args.first {
case "ingest", "ingest-mock": ingest()
case "meter":
    if args == ["meter", "setup"] {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.resolvingSymlinksInPath().path
        guard let policy = try? Policy.load(from: paths.policy).get(), !policy.paused,
              let project = policy.project(containing: cwd), project.excluded != true,
              let settings = try? TerminalGuide.sessionSettings(helper: HookInstaller.stableHelperPath(support: paths.support),
                                                                 paths: paths) else {
            fputs("현재 폴더의 수집 허용과 일시 정지 상태, 앱 경로를 확인하세요.\n", stderr); exit(1)
        }
        print(settings)
        exit(0)
    }
    guard args.count == 2, let agent = AgentType(rawValue: args[1]), [.claude, .codex, .paseo].contains(agent) else {
        fputs("inotch meter claude|codex|paseo\n", stderr); exit(64)
    }
    meter(agent)
case "project":
    // inotch project list | add <path> [--metadata-only] [--wiki-off] | remove <path>
    do {
        switch (args.count > 1 ? args[1] : "", args.count) {
        case ("list", 2):
            let policy = try Policy.current(at: paths.policy)
            if policy.projects.isEmpty { print("허용된 프로젝트 없음") }
            for p in policy.projects { print(describe(p)) }
        case ("add", 3...5) where args.dropFirst(3).allSatisfy({ ["--metadata-only", "--wiki-off"].contains($0) }):
            let root = try Policy.projectRoot(args[2])
            var known = false, outer: Policy.Project?
            let policy = try Policy.update(at: paths.policy) { policy in
                known = policy.projects.contains { $0.root == root }
                outer = known ? nil : policy.enclosing(root)
                policy.allow(root: root, metadataOnly: args.contains("--metadata-only"), wikiOff: args.contains("--wiki-off"))
            }
            if known { print("이미 등록된 프로젝트 · 기존 설정 유지(완화는 앱 설정에서)") }
            if let outer { print(insideNote(outer)) }
            if let project = policy.projects.first(where: { $0.root == root }) { print(describe(project)) }
        case ("remove", 3):
            var outcome = Policy.Revocation.notListed
            try Policy.update(at: paths.policy) { outcome = $0.revoke(path: args[2]) }
            switch outcome {
            case .notListed: fputs("허용 목록에 없는 경로입니다. inotch project list로 확인하세요.\n", stderr); exit(1)
            case .removed: print("허용 목록에서 제거 · " + args[2])
            case .keptExcluded(let inside): print(keptExcludedNote(inside: inside))
            }
        case ("auto-snap", 4) where ["on", "high", "off"].contains(args[2]):
            // Only for a project that is already allowed: this never widens what is collected.
            let on = args[2] != "off"
            var found: Policy.Project?
            try Policy.update(at: paths.policy) { policy in
                let real = URL(fileURLWithPath: args[3]).standardizedFileURL.resolvingSymlinksInPath().path
                guard let i = policy.projects.firstIndex(where: { $0.root == real || $0.root == args[3] }) else { return }
                policy.projects[i].autoSnap = on ? true : nil
                policy.projects[i].highContextOnly = args[2] == "high" ? true : nil
                found = policy.projects[i]
            }
            guard let project = found else { fputs("허용 목록에 없는 경로입니다. inotch project list로 확인하세요.\n", stderr); exit(1) }
            print(describe(project))
            if on, !project.autoSnapEnabled { print("주의: 이 프로젝트는 수집 제외이거나 위키 저장이 꺼져 있어 자동 스냅이 동작하지 않습니다.") }
        default:
            fputs("inotch project list | add /absolute/path [--metadata-only] [--wiki-off] | remove /absolute/path | auto-snap on|high|off /absolute/path\n", stderr); exit(64)
        }
    } catch Policy.ProjectError.notADirectory {
        fputs("폴더가 없거나 절대 경로가 아닙니다. /로 시작하는 기존 폴더 경로를 지정하세요.\n", stderr); exit(1)
    } catch Policy.ProjectError.tooBroad {
        fputs("홈 폴더나 그 상위 폴더는 허용하지 않습니다(그 아래 모든 프로젝트가 수집됨). 구체적인 프로젝트 폴더를 지정하세요.\n", stderr); exit(1)
    } catch {
        fputs("프로젝트 설정 실패 · \(error)\n", stderr); exit(1)
    }
case "connect":
    // inotch connect <folder> --text|--metadata-only [--agents claude,codex] [--auto-snap] [--yes]
    // One step for: allow the project, install its hooks, optionally turn on auto snap. Shows the plan and writes
    // nothing unless --yes is given.
    do {
        var rest = Array(args.dropFirst()), flags = Set<String>(), agents = HookInstaller.Agent.allCases
        guard let folder = rest.first, !folder.hasPrefix("--") else { throw CLIError.usage }
        rest.removeFirst()
        while let flag = rest.first {
            rest.removeFirst()
            if flag == "--agents", let list = rest.first {
                rest.removeFirst()
                let named = list.split(separator: ",").map { HookInstaller.Agent(rawValue: String($0)) }
                guard !named.isEmpty, !named.contains(nil) else { throw CLIError.usage }
                agents = []
                for agent in named.compactMap({ $0 }) where !agents.contains(agent) { agents.append(agent) }   // "claude,claude" is one
            } else if ["--text", "--metadata-only", "--auto-snap", "--yes"].contains(flag) { flags.insert(flag) } else { throw CLIError.usage }
        }
        guard !(flags.contains("--text") && flags.contains("--metadata-only")) else { throw CLIError.usage }
        let root = try Policy.projectRoot(folder)
        let policy = try Policy.current(at: paths.policy)
        let existing = policy.projects.first { $0.root == root }
        guard let executable = HookInstaller.currentExecutablePath() else { fputs("실행 파일 경로를 확인할 수 없습니다.\n", stderr); exit(1) }
        let stable = HookInstaller.stableHelperPath(support: paths.support)
        let installer = HookInstaller(support: paths.support, helper: stable)
        let plans = try agents.map { try installer.plan($0, project: root) }

        print("연결할 프로젝트 · " + root)
        if let existing {
            print("  이미 허용된 프로젝트입니다 · " + describe(existing))
            if existing.excluded == true { print("  주의: 수집 제외 상태입니다. 앱 설정에서 \"허용\"으로 바꿔야 기록이 들어옵니다.") }
            if flags.contains("--text"), existing.textMode == .metadataOnly {
                print("  본문 저장으로 넓히는 것은 터미널에서 하지 않습니다. 앱 설정의 \"범위·텍스트 변경…\"에서 바꾸세요.")
            }
            if flags.contains("--metadata-only"), existing.textMode == .scanned {
                print("  저장 범위를 메타데이터만으로 좁힙니다(이제부터 요청·응답 문장을 저장하지 않음, 이미 저장된 기록은 그대로).")
                print("  전환 전 받은 미저장 요청·응답·명령은 이 Mac의 대기 폴더나 원장에 남습니다. 위키·인계·검색에는 나오지 않습니다.")
                print("  그 기록을 포함한 스냅은 보류됩니다. 허용한 다른 세션은 따로 저장할 수 있습니다. 다시 허용한 뒤 스냅하면 한 번만 저장됩니다. inotch erase는 프로젝트 기록 전체를 지웁니다.")
            }
        } else {
            guard flags.contains("--text") || flags.contains("--metadata-only") else {
                print("""
                      새 프로젝트입니다. 무엇을 저장할지 골라 다시 실행하세요. 지금은 아무것도 쓰지 않았습니다.
                        --metadata-only   요청·응답 문장은 저장하지 않고, 세션 상태·도구 이름·파일 경로·종료 코드만 남깁니다
                        --text            요청과 에이전트의 마지막 답도 저장합니다(비밀값으로 보이는 문자열은 가립니다).
                                          결정·이유·인계 문서는 이 방식에서만 만들어집니다
                      """)
                exit(64)
            }
            // What `allow` will really save: a folder inside a listed folder starts no wider than that folder.
            var preview = policy
            let planned = preview.allow(root: root, metadataOnly: flags.contains("--metadata-only"))
            if let outer = policy.enclosing(root) { print("  " + insideNote(outer)) }
            print("  새로 허용합니다 · " + (planned.excluded == true ? "수집 제외 · " : "")
                  + (planned.textMode == .scanned ? "마스킹한 텍스트 포함" : "메타데이터만")
                  + " · " + (planned.mode == .allSessions ? "모든 세션" : "지정 세션") + (planned.wikiEnabled ? "" : " · 상태 보기만"))
        }
        if flags.contains("--auto-snap") { print("  자동 스냅을 켭니다(에이전트가 답을 마치면 스스로 저장)") }
        for plan in plans {
            print("  \(plan.agent.title) 훅 · " + plan.path + " · "
                  + (plan.alreadyInstalled ? "이미 설치됨" : (plan.existed ? "기존 파일에 추가(이전 파일은 백업)" : "새 파일")
                     + " · 이벤트 \(plan.addedEvents.count)종" + (plan.preservedHookGroups > 0 ? " · 기존 훅 \(plan.preservedHookGroups)개는 그대로" : "")))
        }
        guard flags.contains("--yes") else {
            print("\n여기까지는 미리보기입니다. 아무것도 쓰지 않았습니다. 그대로 적용하려면 같은 명령 끝에 --yes 를 붙이세요.")
            exit(0)
        }
        // Several files are written one after another. If a step fails, say exactly what was applied: running the
        // same command again continues from there, and disconnect takes it all back.
        var applied: [String] = [], step = "프로젝트 허용"
        let saved: Policy
        do {
            saved = try Policy.update(at: paths.policy) { policy in
                // `allow` only ever narrows a project that is already listed.
                policy.allow(root: root, metadataOnly: flags.contains("--metadata-only"))
                if flags.contains("--auto-snap"), let i = policy.projects.firstIndex(where: { $0.root == root }) { policy.projects[i].autoSnap = true }
            }
            applied.append("프로젝트 허용")
            step = "수신기 연결 파일"
            if !FileManager.default.isExecutableFile(atPath: stable) {
                try HookInstaller.refreshStableHelper(support: paths.support, pointingAt: executable)
            }
            for plan in plans where !plan.alreadyInstalled {
                step = "\(plan.agent.title) 훅 설치"
                try installer.apply(plan)
                applied.append(step)
            }
        } catch {
            fputs("\n연결 도중 실패 · \((error as? HookInstaller.InstallError)?.explanation ?? error.localizedDescription)\n", stderr)
            fputs("  실패한 단계: \(step) (이 단계는 일부만 적용됐을 수 있습니다)\n", stderr)
            fputs("  여기까지 적용됨: " + (applied.isEmpty ? "없음" : applied.joined(separator: ", ")) + "\n", stderr)
            fputs("  같은 명령을 다시 실행하면 이어서 적용합니다. 되돌리려면 inotch disconnect <폴더> --yes 를 쓰세요.\n", stderr)
            exit(1)
        }
        print("\n연결했습니다 · " + (saved.projects.first { $0.root == root }.map(describe) ?? root))
        print("남은 일")
        for agent in agents { print("  " + agent.trustStep) }
        print("  " + HookInstaller.commitNote)
        print("  이 폴더에서 새로 시작한 세션부터 노치에 나타납니다. 들어오는지는 inotch doctor 로 확인하세요.")
    } catch CLIError.usage {
        fputs("inotch connect <폴더> --text|--metadata-only [--agents claude,codex] [--auto-snap] [--yes]\n", stderr); exit(64)
    } catch Policy.ProjectError.notADirectory {
        fputs("폴더가 없거나 절대 경로가 아닙니다. /로 시작하는 기존 폴더 경로를 지정하세요.\n", stderr); exit(1)
    } catch Policy.ProjectError.tooBroad {
        fputs("홈 폴더나 그 상위 폴더는 연결하지 않습니다(그 아래 모든 프로젝트가 수집됨). 구체적인 프로젝트 폴더를 지정하세요.\n", stderr); exit(1)
    } catch {
        fputs("연결 실패 · \((error as? HookInstaller.InstallError)?.explanation ?? error.localizedDescription)\n", stderr); exit(1)
    }
case "disconnect":
    // inotch disconnect <folder> [--yes]   Removes this project's hooks and its permission. Saved records stay.
    do {
        guard (2...3).contains(args.count), !args[1].hasPrefix("--"), args.count == 2 || args[2] == "--yes" else { throw CLIError.usage }
        let url = URL(fileURLWithPath: args[1]).standardizedFileURL.resolvingSymlinksInPath()
        let policy = try Policy.current(at: paths.policy)
        let line = policy.projects.first { [args[1], url.path].contains($0.root) }
        let listed = line != nil, outer = line.flatMap { policy.enclosing($0.root) }
        let installer = HookInstaller(support: paths.support, helper: HookInstaller.stableHelperPath(support: paths.support))
        let hooked = HookInstaller.Agent.allCases.filter { installer.installed($0, project: url.path) }
        print("연결을 끊을 프로젝트 · " + url.path)
        print("  허용 목록 · " + (!listed ? "목록에 없습니다" : outer == nil ? "제거합니다"
              : "\"수집 제외\"로 바꿉니다(바깥 폴더 \(outer!.root)가 허용되어 있어, 줄을 지우면 그 설정으로 다시 수집됩니다)"))
        print("  훅 · " + (hooked.isEmpty ? "설치된 훅이 없습니다" : hooked.map(\.title).joined(separator: ", ") + " 훅을 제거합니다(다른 설정은 그대로)"))
        for agent in HookInstaller.Agent.allCases where installer.unreadable(agent, project: url.path) {
            print("  주의: \(agent.title) 설정 파일(\(agent.relativePath))을 읽을 수 없어 훅이 있는지 확인하지 못했습니다. 직접 열어 보세요.")
        }
        print("  이미 저장된 위키·인계 문서·원장은 지우지 않습니다(지우려면 inotch erase <폴더>).")
        guard listed || !hooked.isEmpty else { exit(1) }
        guard args.count == 3 else {
            print("\n여기까지는 미리보기입니다. 아무것도 바꾸지 않았습니다. 그대로 적용하려면 같은 명령 끝에 --yes 를 붙이세요.")
            exit(0)
        }
        // Take the permission away first: from that moment nothing more is collected, even if a hook file cannot
        // be cleaned up afterwards.
        var applied: [String] = [], step = "허용 제거"
        do {
            if listed {
                var outcome = Policy.Revocation.notListed
                try Policy.update(at: paths.policy) { outcome = $0.revoke(path: args[1]) }
                if case .keptExcluded = outcome { applied.append("수집 제외로 변경(수집 중단)") } else { applied.append("허용 제거(수집 중단)") }
            }
            for agent in hooked {
                step = "\(agent.title) 훅 제거"
                try installer.remove(agent, project: url.path)
                applied.append(step)
            }
        } catch {
            fputs("\n연결 해제 도중 실패 · \((error as? HookInstaller.InstallError)?.explanation ?? error.localizedDescription)\n", stderr)
            fputs("  실패한 단계: \(step) (이 단계는 일부만 적용됐을 수 있습니다)\n", stderr)
            fputs("  여기까지 적용됨: " + (applied.isEmpty ? "없음" : applied.joined(separator: ", ")) + "\n", stderr)
            fputs("  같은 명령을 다시 실행하면 남은 것을 이어서 정리합니다.\n", stderr)
            exit(1)
        }
        print("\n연결을 끊었습니다.")
    } catch CLIError.usage {
        fputs("inotch disconnect <폴더> [--yes]\n", stderr); exit(64)
    } catch {
        fputs("연결 해제 실패 · \((error as? HookInstaller.InstallError)?.explanation ?? error.localizedDescription)\n", stderr); exit(1)
    }
case "erase":
    // inotch erase <folder> [--yes]   Removes what the brain holds for this project. The connection stays.
    // Without --yes it only shows what would go. The running app does the erase (it is the ledger's only writer).
    do {
        guard (2...3).contains(args.count), !args[1].hasPrefix("--"), args.count == 2 || args[2] == "--yes" else { throw CLIError.usage }
        let url = URL(fileURLWithPath: args[1]).standardizedFileURL.resolvingSymlinksInPath()
        let ledger = paths.brain.appendingPathComponent("memory.db").path
        guard FileManager.default.fileExists(atPath: ledger) else { throw EraseError.unknownProject }
        let store = try Store(path: ledger, readOnly: true)
        // The ledger says which project a folder is (it compares the path as text, whatever its spelling), and it
        // is asked about the folder as typed first. Before 2026-12-30 the connected project containing the folder
        // was taken instead, so erasing a disconnected folder inside a connected one erased the outer project.
        let containing = (try? Policy.current(at: paths.policy))?.project(containing: url.path)?.root
        guard let target = try SnapRequest.eraseTarget(typed: url.path, containing: containing, recorded: { try store.projectId(root: $0) }) else {
            throw EraseError.unknownProject
        }
        let root = target.root
        let plan = try SnapCoordinator(store: store, brain: paths.brain).erasePlan(projectId: target.id)
        print("기록을 지울 프로젝트 · " + root.precomposedStringWithCanonicalMapping)
        for line in plan.lines { print("  " + line) }
        if !target.isTypedFolder {
            print("\n입력한 폴더(\(url.path.precomposedStringWithCanonicalMapping))에는 따로 저장된 기록이 없습니다. 위에 보이는 것은 이 폴더를 포함한 프로젝트 전체의 기록입니다.")
            guard args.count == 2 else {
                fputs("아무것도 지우지 않았습니다. 프로젝트 전체를 지우려면 그 폴더를 그대로 적어 주세요: inotch erase \(shellWord(root)) --yes\n", stderr)
                exit(64)
            }
        }
        guard args.count == 3 else {
            print("\n여기까지는 미리보기입니다. 아무것도 지우지 않았습니다. 지우려면 " + (target.isTypedFolder ? "같은 명령 끝에 --yes 를 붙이세요" : "프로젝트 폴더를 그대로 적고 끝에 --yes 를 붙이세요") + "(앱이 켜져 있어야 합니다).")
            exit(0)
        }
        let request = try SnapRequest.submit(projectRoot: root, support: paths.support, kind: .erase)
        // Ctrl-C while waiting takes the request back: the app must not erase after the person gave up.
        withdrawOnInterrupt(request.requestPath(support: paths.support))
        guard let reply = request.awaitReply(support: paths.support, timeout: 60) else {
            request.cancel(support: paths.support)
            fputs("\n60초 안에 응답을 받지 못했습니다. Infinity Notch 앱이 켜져 있는지 확인하세요. "
                  + "지워졌는지는 같은 명령을 --yes 없이 다시 실행하면 알 수 있습니다.\n", stderr); exit(2)
        }
        print("\n" + reply.message)
        exit(reply.status == SnapRequest.Reply.erased ? 0 : 1)
    } catch CLIError.usage {
        fputs("inotch erase <폴더> [--yes]\n", stderr); exit(64)
    } catch EraseError.unknownProject {
        print("이 폴더에 대해 저장된 기록이 없습니다."); exit(1)
    } catch {
        fputs("기록을 확인할 수 없습니다 · \(error.localizedDescription)\n", stderr); exit(1)
    }
case "snap":
    // inotch snap [--project /absolute/path] [--wait seconds]   (default: current folder, 30 s)
    var folder = FileManager.default.currentDirectoryPath
    var wait: TimeInterval = 30
    var rest = Array(args.dropFirst())
    while rest.count >= 2 {
        if rest[0] == "--project", rest[1].hasPrefix("/") { folder = rest[1] }
        else if rest[0] == "--wait", let seconds = TimeInterval(rest[1]), (1...600).contains(seconds) { wait = seconds }
        else { break }
        rest.removeFirst(2)
    }
    guard rest.isEmpty else { fputs("inotch snap [--project /absolute/path] [--wait seconds]\n", stderr); exit(64) }
    let root = URL(fileURLWithPath: folder).standardizedFileURL.resolvingSymlinksInPath().path
    guard let policy = try? Policy.load(from: paths.policy).get(), let project = policy.project(containing: root),
          project.excluded != true else {
        fputs("수집을 허용한 프로젝트 폴더가 아닙니다. inotch project list로 확인하세요.\n", stderr); exit(1)
    }
    do {
        let request = try SnapRequest.submit(projectRoot: project.root, support: paths.support)
        guard let reply = request.awaitReply(support: paths.support, timeout: wait) else {
            request.cancel(support: paths.support)
            fputs("\(Int(wait))초 안에 응답을 받지 못했습니다. Infinity Notch 앱이 꺼져 있거나, 저장이 아직 진행 중일 수 있습니다. "
                  + "앱을 확인한 뒤 다시 실행하세요(이미 저장됐다면 \"새로운 내용 없음\"으로 나옵니다).\n", stderr); exit(2)
        }
        print(reply.message)
        if let snapshot = reply.snapshot { print("snapshot " + snapshot) }
        exit(reply.succeeded ? 0 : 1)
    } catch {
        fputs("스냅 요청 실패 · \(error.localizedDescription)\n", stderr); exit(1)
    }
case "pause", "resume":
    do {
        let policy = try Policy.update(at: paths.policy) { $0.paused = args.first == "pause" }
        print(policy.paused ? "수집 일시정지" : "허용된 프로젝트 수집 재개")
    } catch { fputs("정책 변경 실패\n", stderr); exit(1) }
case "template":
    guard args.count == 7, args[1] == "--agent", let adapter = HookAdapter(rawValue: args[2]),
          args[3] == "--helper", args[5] == "--support" else {
        fputs("inotch template --agent codex|claude|antigravity|hermes --helper /absolute/inotch --support /absolute/Support\n", stderr)
        exit(64)
    }
    do { print(String(decoding: try adapter.template(helper: args[4], support: args[6]), as: UTF8.self)) }
    catch { fputs("절대 경로를 확인하세요.\n", stderr); exit(64) }
case "context":
    do {
        guard args.count >= 4, args[2] == "--expect-project" else { throw ContextError.invalid }
        let action = args[1], expected = args[3]
        let status = action == "status" && args.count == 4
        let oneQuestion = action == "questions" && args.count == 8 && args[4] == "--at" && args[6] == "--id"
        let pinnedQuestions = oneQuestion || (action == "questions" && args.count == 6 && args[4] == "--at")
        let questions = (action == "questions" && args.count == 4) || pinnedQuestions
        let search = action == "search" && args.count == 6 && args[4] == "--text"
        let source = action == "source" && args.count == 8 && args[4] == "--at" && args[6] == "--id"
        let handoff = action == "handoff" && args.count == 6 && args[4] == "--at"
        guard status || questions || search || source || handoff else { throw ContextError.invalid }
        guard let policy = try? Policy.load(from: paths.policy).get() else { throw ContextError.denied }
        let scope = try policy.terminalScope(cwd: FileManager.default.currentDirectoryPath, expected: expected)
        let db = paths.brain.appendingPathComponent("memory.db")
        let result: ContextResult
        var info = stat()
        if lstat(db.path, &info) != 0 && errno == ENOENT {
            if source || handoff || pinnedQuestions { throw ContextError.snapshotMissing }
            result = .empty(project: expected)
        } else {
            let snap = try SnapCoordinator(store: Store(path: db.path, readOnly: true), brain: paths.brain)
            if handoff {
                guard let document = try snap.verifiedHandoff(project: scope, policy: policy, snapshot: args[5]) else {
                    throw ContextError.snapshotMissing
                }
                print(document.text, terminator: "")
                exit(0)
            }
            if oneQuestion {
                let review = try snap.reviewQuestion(project: scope, policy: policy, snapshot: args[5], id: args[7])
                print(String(decoding: try JSONEncoder().encode(review), as: UTF8.self))
                exit(0)
            }
            result = try snap.context(project: scope, policy: policy, snapshot: (source || pinnedQuestions) ? args[5] : nil,
                         query: search ? args[5] : "", citation: source ? args[7] : nil, statusOnly: status)
        }
        let bytes: Data
        if questions {
            bytes = try JSONEncoder().encode(result.review)
        } else {
            bytes = try JSONEncoder().encode(result)
        }
        print(String(decoding: bytes, as: UTF8.self))
    } catch {
        let code = (error as? ContextError ?? .integrity).rawValue
        print("{\"error\":\"" + code + "\"}")
        exit(1)
    }
case "mcp":
    // inotch mcp --expect-project p_xxxxxxxx   (started by an agent as a stdio MCP server, in the project folder)
    //            inotch mcp                               (same, the project is the one containing the folder)
    //            inotch mcp setup                         (prints the commands that register it in Claude Code / Codex)
    let folder = FileManager.default.currentDirectoryPath
    if args == ["mcp", "dispatch-scope"] || args == ["mcp", "dispatch-check"] || args == ["mcp", "dispatch-current"] {
        do {
            var selection: [String: Any]?
            if args[1] != "dispatch-scope" {
                var input = Data()
                while let chunk = try FileHandle.standardInput.read(upToCount: 4097), !chunk.isEmpty {
                    guard input.count + chunk.count <= 4096 else { throw ContextError.invalid }
                    input.append(chunk)
                }
                guard let body = try? JSONSerialization.jsonObject(with: input) as? [String: Any] else {
                    throw ContextError.invalid
                }
                selection = body
            }
            let data = try BrainMCP.checkPaseoHandoff(paths: paths, cwd: folder, selection: selection,
                                                       latestForReceiver: args[1] == "dispatch-current")
            print(String(decoding: data, as: UTF8.self))
            exit(0)
        } catch {
            let code = (error as? ContextError)?.rawValue ??
                (error as? MCPServer.ToolFailure)?.message.split(separator: ":").first.map(String.init) ?? "integrity_error"
            print("{\"error\":\"" + code + "\"}")
            exit(1)
        }
    }
    if args.count == 2 && ["setup", "hermes", "codex-session"].contains(args[1]) {
        let real = URL(fileURLWithPath: folder).standardizedFileURL.resolvingSymlinksInPath().path
        guard let policy = try? Policy.load(from: paths.policy).get(), let scope = policy.project(containing: real), scope.excluded != true else {
            fputs("이 폴더는 허용한 프로젝트가 아닙니다. 프로젝트 폴더에서 실행하세요.\n", stderr); exit(1)
        }
        let project = ProjectIdentity.projectId(root: scope.root)
        let helper = HookInstaller.stableHelperPath(support: paths.support)
        if args[1] != "setup" {
            guard scope.terminalReadAllowed == true, scope.textMode == .scanned else {
                fputs("프로젝트의 브레인 읽기 허용과 텍스트 수집 설정, 앱 경로를 확인하세요.\n", stderr); exit(1)
            }
            do {
                if args[1] == "hermes" {
                    print(try TerminalGuide.sessionSettings(helper: helper, paths: paths, hermesProject: project))
                } else {
                    print(try TerminalGuide.codexSession(helper: helper, paths: paths, project: project))
                }
            } catch {
                fputs("설정 예시를 만들 수 없습니다. 앱과 프로젝트 경로를 확인하세요.\n", stderr); exit(1)
            }
            exit(0)
        }
        print(TerminalGuide.mcpSetup(helper: helper, paths: paths, project: project))
        if scope.terminalReadAllowed != true {
            print("\n주의: 이 프로젝트는 아직 브레인 읽기가 꺼져 있습니다. 세컨드 브레인 창의 '이 프로젝트의 브레인 읽기 허용'을 켜야 도구가 답합니다.")
        }
        exit(0)
    }
    guard args.count == 1 || (args.count == 3 && args[1] == "--expect-project") else {
        fputs("inotch mcp [--expect-project <project id>] | inotch mcp setup|hermes|codex-session\n", stderr); exit(64)
    }
    let server = BrainMCP.server(paths: paths, cwd: folder, expectedProject: args.count == 3 ? args[2] : nil, version: "0.1")
    server.serve(readLine: { readLine(strippingNewline: true) }) { reply in
        FileHandle.standardOutput.write(reply + Data([0x0A]))
    }
case "hooks":
    // inotch hooks status|plan|install|remove --agent codex|claude --project /absolute/project
    guard args.count == 6, ["status", "plan", "install", "remove"].contains(args[1]), args[2] == "--agent",
          let agent = HookInstaller.Agent(rawValue: args[3]), args[4] == "--project" else {
        fputs("inotch hooks status|plan|install|remove --agent codex|claude --project /absolute/project\n", stderr); exit(64)
    }
    guard let executable = HookInstaller.currentExecutablePath() else { fputs("실행 파일 경로를 확인할 수 없습니다.\n", stderr); exit(1) }
    // Hook commands name a fixed link in the app's data folder, which the running app keeps pointed at itself.
    let stable = HookInstaller.stableHelperPath(support: paths.support)
    let installer = HookInstaller(support: paths.support, helper: stable)
    do {
        switch args[1] {
        case "status":
            if !installer.installed(agent, project: args[5]) { print("\(agent.title) 훅 없음") }
            else if (try? installer.plan(agent, project: args[5]))?.alreadyInstalled == true { print("\(agent.title) 훅 설치됨") }
            else { print("\(agent.title) 훅 설치됨 · 예전 경로나 일부만 남아 있습니다. hooks install로 갱신하세요.") }
        case "plan", "install":
            let plan = try installer.plan(agent, project: args[5])
            print("\(agent.title) · \(plan.path) · \(plan.existed ? "기존 파일 수정(백업)" : "새 파일") · 이벤트 \(plan.addedEvents.count)종 · 기존 훅 그룹 \(plan.preservedHookGroups)개 유지")
            if args[1] == "plan" { print(String(decoding: plan.after, as: UTF8.self), terminator: "") }
            else {
                // Every project's hooks share the link. Create it only when nothing usable is there, and only now that
                // the project is known to be valid: a failed or repeated install must not re-point the others.
                if !FileManager.default.isExecutableFile(atPath: stable) {
                    try HookInstaller.refreshStableHelper(support: paths.support, pointingAt: executable)
                }
                if plan.alreadyInstalled { print("이미 설치됨 · 변경 없음") }
                else { try installer.apply(plan); print("설치 완료 · " + agent.trustStep); print(HookInstaller.commitNote) }
            }
        default:
            try installer.remove(agent, project: args[5]); print("\(agent.title) 훅 제거 완료")
        }
    } catch {
        fputs("훅 작업 실패 · \((error as? HookInstaller.InstallError)?.explanation ?? error.localizedDescription)\n", stderr); exit(1)
    }
case "ontology":
    // inotch ontology schema | rules          the definitions (no project needed)
    // inotch ontology [check] [--json]        this project's objects and relations (project folder, read permission)
    switch args.dropFirst().first {
    case "schema": print(Ontology.schemaYAML, terminator: "")
    case "rules": print(Ontology.rulesYAML, terminator: "")
    default:
        let options = Array(args.dropFirst())
        guard options.allSatisfy({ ["check", "--json"].contains($0) }) else {
            fputs("inotch ontology schema | rules | [check] [--json]\n", stderr); exit(64)
        }
        do {
            let graph = try BrainMCP.ontology(paths: paths, cwd: FileManager.default.currentDirectoryPath)
            let violations = graph.validate()
            if options.contains("--json") {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                print(String(decoding: try encoder.encode(graph), as: UTF8.self))
            } else {
                let counts = graph.counts
                func line(_ values: [String: Int], order: [String]) -> String {
                    order.compactMap { name in values[name].map { "\(name) \($0)" } }.joined(separator: " · ")
                }
                print("객체 · " + (graph.objects.isEmpty ? "없음(아직 스냅한 기록이 없습니다)" : line(counts.objects, order: Ontology.ObjectType.allCases.map(\.rawValue))))
                print("관계 · " + (graph.relations.isEmpty ? "없음" : line(counts.relations, order: Ontology.RelationType.allCases.map(\.rawValue))))
                let waiting = graph.objects.filter(\.review)
                print("확인을 기다리는 항목 · \(waiting.count)개")
                for object in waiting { print("  \(object.type) · \(object.label)" + (object.properties["pending_reason"].map { " (\($0))" } ?? "")) }
                print("규칙 위반 · \(violations.count)건" + (violations.isEmpty ? " (규칙 \(Ontology.rules.count)개 모두 통과)" : ""))
            }
            for violation in violations { fputs("  \(violation.rule) · \(violation.subject) · \(violation.message)\n", stderr) }
            exit(violations.isEmpty ? 0 : 1)
        } catch {
            fputs(BrainMCP.explain(error as? ContextError ?? .integrity) + "\n", stderr); exit(1)
        }
    }
case "status":
    // inotch status   What the brain holds for each allowed project (counts only).
    do {
        if let off = AppPresence.warning(brain: paths.brain, waiting: paths.spool.pending().count) { print(off + "\n") }
        let all = try ProjectStatus.load(paths: paths)
        if all.isEmpty { print("허용된 프로젝트가 없습니다. inotch connect <폴더> 로 연결하세요.") }
        let clock = DateFormatter()
        clock.dateFormat = "yyyy-MM-dd HH:mm"
        for status in all {
            print(URL(fileURLWithPath: status.root).lastPathComponent.precomposedStringWithCanonicalMapping + " · " + status.root.precomposedStringWithCanonicalMapping)
            print("  " + status.summary)
            if let last = status.lastSnap {
                print("  마지막 스냅 \(clock.string(from: last)) · 검증된 스냅 \(status.snapshots)개")
                if let slug = status.slug { print("  위키 " + paths.brain.appendingPathComponent("wiki/projects/\(slug).md").path) }
            } else if !status.wikiEnabled {
                print("  위키 저장이 꺼져 있어 세션 상태만 봅니다(스냅하지 않음)")
            } else {
                print(status.unverifiedSnapshots > 0 ? "  검증된 스냅이 아직 없습니다"
                      : "  아직 스냅한 적이 없습니다" + (status.sessions == 0 ? " · 수신한 세션도 없습니다(inotch doctor로 확인)" : ""))
            }
            if status.unverifiedSnapshots > 0 {
                print("  검증되지 않은 스냅 \(status.unverifiedSnapshots)개 · 위 숫자는 그 스냅까지 반영한 값입니다. 노치 패널에서 공개 보류나 저장 오류를 확인하세요.")
            }
        }
    } catch {
        fputs("상태를 읽을 수 없습니다 · Brain 경로와 정책 파일을 확인하세요(inotch doctor).\n", stderr); exit(1)
    }
case "doctor":
    let report = ReceptionReport.load(paths: paths)
    switch AppPresence.state(brain: paths.brain) {
    case .running: print("앱 실행 중 · 기록을 받아 처리하고 있습니다")
    case .notRunning: print(AppPresence.warning(brain: paths.brain, waiting: report.pending) ?? "")
    case .unknown: print("앱이 켜져 있는지 확인하지 못했습니다(Brain 폴더의 잠금 파일을 읽을 수 없음)")
    }
    switch Policy.load(from: paths.policy) {
    case .success(let p):
        print("허용 프로젝트 \(p.projects.filter { $0.excluded != true }.count)개 · 일시정지 \(p.paused)")
        for project in p.projects {
            print("\(project.root) · \(project.excluded == true ? "수집 제외" : "수집 허용") · 마지막 수신")
            for line in report.lines(for: project.root) { print("  " + line) }
        }
    case .failure(let e): print("수집 차단 · 정책 \(e)")
    }
    if report.ledgerUnavailable { print("수신 원장 조회 실패 · Brain 경로를 확인하세요.") }
    let live = Set(report.receipts.filter { $0.origin != .devMock }.map(\.provider.title)).sorted()
    print("대기 이벤트 \(report.pending)개 · " + (live.isEmpty ? "실제 입력 수신 기록 없음" : "실제 입력 수신 확인 · " + live.joined(separator: ", ")))
    let usage = MeterReceipts.load(from: paths.support).lines()
    print("컨텍스트 사용량 수신" + (usage.isEmpty ? " 기록 없음 · 수치를 받기 전에는 Unknown으로 표시합니다" : ""))
    for line in usage { print("  " + line) }
    print("전체 거절 사유 · 보관 중인 로그")
    for line in report.drops { print("  " + line) }
    let kept = ErasedFiles.kept(brain: paths.brain)
    if let first = kept.first { print(ErasedFiles.keptNote(count: kept.count, in: first.deletingLastPathComponent())) }
case "help", "--help", "-h", nil: print(usage)
default: fputs(usage + "\n", stderr); exit(64)
}

