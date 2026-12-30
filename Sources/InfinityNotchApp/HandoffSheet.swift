import SwiftUI
import InfinityCore

/// Opening a draft has no side effects. A task from a detail view is bound to
/// that snapshot. A notch draft waits for the requested project's page to load.
struct HandoffDraft: Identifiable {
    let id = UUID()
    let root: String
    var snapshot: String? = nil
    var task: String = ""
    var decisions: [String] = []
}

struct HandoffSheet: View {
    @ObservedObject var home: BrainHomeModel
    let draft: HandoffDraft
    @State private var task: String
    @State private var decisions: Set<String>
    @State private var snapshot: String?
    @State private var password = ""
    @State private var link: HermesButton.Link?
    @State private var checked: HermesButton.Selection?
    @State private var inspectedReceipt: PaseoReceipt?
    @State private var report: HermesButton.Report?
    /// What the button sent. From then on the sheet follows this one record, even
    /// when a new snap replaces the page underneath (an auto snap, Quick Snap).
    @State private var sent: HermesButton.Selection?
    @State private var setupNote = ""
    @State private var failure = ""
    @State private var request = UUID()
    private let accent = Color(red: 0.47, green: 0.86, blue: 0.90)

    init(home: BrainHomeModel, draft: HandoffDraft) {
        self.home = home
        self.draft = draft
        _task = State(initialValue: draft.task)
        _decisions = State(initialValue: Set(draft.decisions))
        _snapshot = State(initialValue: draft.snapshot)
    }

    private var allowed: Bool {
        home.root == draft.root && home.scope?.canEnablePaseoHandoff == true &&
            home.scope?.paseoHandoffAllowed == true && !home.policy.paused
    }
    private var tasks: [BrainEntry] {
        (home.page?.entries ?? []).filter { BrainMCP.assignable($0) && !$0.citations.contains(where: { $0.mock }) }
    }
    private var choices: [BrainEntry] {
        (home.page?.entries ?? []).filter {
            $0.kind == "decision" && $0.state == "current" && $0.topic != nil &&
                !$0.citations.isEmpty && !$0.citations.contains(where: { $0.mock })
        }
    }
    private var selection: HermesButton.Selection? {
        guard allowed, let page = home.page, let snapshot, page.snapshot == snapshot, !task.isEmpty else { return nil }
        return HermesButton.Selection(page: page, root: draft.root, task: task, decisions: decisions.sorted())
    }
    private var finished: Bool { report != nil || !failure.isEmpty }
    private var receipt: PaseoReceipt? {
        let updated = home.receiptForReview(sent ?? selection, draftID: draft.id)
        if sent != nil { return updated }
        guard checked == selection, let initial = inspectedReceipt else { return updated }
        return initial.advanced(by: updated)
    }
    private var canSend: Bool {
        selection != nil && checked == selection && link != nil && receipt == nil &&
            !home.sendingHandoff && !finished
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.right.square").font(.title).foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("새 Codex에 인계").font(.title2.bold())
                    Text("Hermes  →  Paseo  →  Codex").font(.callout).foregroundStyle(.secondary)
                }
            }
            Text((draft.root as NSString).abbreviatingWithTildeInPath).font(.caption.monospaced()).lineLimit(2).truncationMode(.middle).help(draft.root)
            Divider()
            ScrollView {
                content.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 244)
            Divider()
            if let link, checked == selection, receipt == nil, !finished {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Codex · \(link.model)  /  로컬 Paseo · \(String(link.port))").font(.caption.monospaced())
                    Text("선택한 작업과 결정·이유, 근거 ID를 새 세션에 보냅니다. 토큰이 소모될 수 있습니다.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button(home.sendingHandoff ? "로컬 인계 중단" : (finished || receipt != nil ? "닫기" : "취소")) {
                    if home.sendingHandoff { home.cancelHandoff() }
                    else { home.handoffDraft = nil }
                }
                    .keyboardShortcut(.cancelAction)
                    .help("이 창의 인계 프로세스만 중단합니다. 이미 생성된 세션은 Paseo에서 확인하세요.")
                    .accessibilityIdentifier("cancel-codex-handoff")
                Spacer()
                if home.sendingHandoff {
                    ProgressView().controlSize(.small)
                    Text("인수 확인 중…").foregroundStyle(.secondary)
                } else if !finished && receipt == nil {
                    Button(action: send) { Label("Hermes로 인계", systemImage: "paperplane.fill") }
                        .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(Color.black)
                        .disabled(!canSend).accessibilityIdentifier("send-codex-handoff")
                }
            }
        }
        .padding(22).frame(width: 500)
        .background(Color(red: 0.075, green: 0.082, blue: 0.105))
        .preferredColorScheme(.dark).interactiveDismissDisabled(home.sendingHandoff)
        .onChange(of: home.page?.snapshot, initial: true) { _, value in
            if snapshot == nil && home.root == draft.root { snapshot = value }
        }
        .onChange(of: selection, initial: true) { _, value in inspect(value) }
        .onDisappear { password = ""; request = UUID() }
    }

    @ViewBuilder private var content: some View {
        if home.loadingPage {
            ProgressView("최신 스냅 확인 중…")
        } else if home.root != draft.root || home.page == nil {
            Text("해당 프로젝트의 기록을 열 수 없습니다. 프로젝트 등록과 읽기 권한을 확인하세요.")
        } else if !allowed {
            VStack(alignment: .leading, spacing: 10) {
                Text("이 프로젝트의 인계가 꺼져 있습니다.").font(.headline)
                Text("수집과 위키 저장을 켜고 터미널 연결에서 브레인 읽기와 Hermes 인계를 허용하세요.")
                Button("터미널 연결 보기") {
                    home.handoffDraft = nil
                    home.choose(nil)
                    home.terminal = true
                }.accessibilityIdentifier("handoff-open-setup")
            }
        } else if let report {
            progress(report.receipt.advanced(by: receipt), agent: report.agent, duplicate: report.duplicate)
        } else if !failure.isEmpty {
            if let receipt {
                progress(receipt, agent: nil, duplicate: false)
            } else {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(Color.orange)
            }
        } else if sent != nil, snapshot != home.page?.snapshot {
            // Still waiting for the coordinator while a new snap arrived.
            if let receipt {
                progress(receipt, agent: nil, duplicate: false)
            } else {
                Text("보낸 인계를 확인하는 중입니다. 새 스냅의 작업과 결정, 근거가 기존 선택과 일치해야 인수할 수 있습니다.")
                    .foregroundStyle(.secondary)
            }
        } else if home.page?.state != "verified" || tasks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("인계할 사용자 할 일이 없습니다.").font(.headline)
                Text("직접 작성한 [할일 키] 내용을 Quick Snap으로 저장하세요. 개발용 예시와 에이전트 제안은 보낼 수 없습니다.")
            }.accessibilityIdentifier("handoff-empty")
        } else if snapshot != home.page?.snapshot {
            Text("스냅이 바뀌었습니다. 창을 닫고 최신 할 일을 다시 확인하세요.")
        } else {
            form
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 11) {
            if receipt != nil && tasks.count == 1 {
                Text("맡길 할 일 · " + task).font(.headline)
            } else {
                Picker("맡길 할 일", selection: $task) {
                    Text("직접 작성한 할 일 선택").tag("")
                    ForEach(tasks) { entry in
                        if let key = entry.topic {
                            Text(key + " · " + String(entry.title.prefix(38))).tag(key)
                        }
                    }
                }.accessibilityIdentifier("codex-handoff-task")
            }
            if let entry = tasks.first(where: { $0.topic == task }) {
                Text(entry.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                if !choices.isEmpty {
                    Menu {
                        ForEach(choices) { row in
                            if let key = row.topic {
                                Toggle(key + " · " + String(row.title.prefix(50)), isOn: Binding(
                                    get: { decisions.contains(key) },
                                    set: { selected in
                                        if selected && decisions.count < 2 { decisions.insert(key) }
                                        if !selected { decisions.remove(key) }
                                    }))
                                .disabled(decisions.count == 2 && !decisions.contains(key))
                            }
                        }
                    } label: { Label("관련 결정 \(decisions.count)/2", systemImage: "link") }
                    .fixedSize().accessibilityIdentifier("codex-handoff-decisions")
                    ForEach(choices.filter { decisions.contains($0.topic ?? "") }) { row in
                        Label(row.title, systemImage: "checkmark").font(.callout).foregroundStyle(accent)
                        if !row.reason.isEmpty {
                            Text(row.reason).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if let receipt {
                    progress(receipt, agent: nil, duplicate: !home.sendingHandoff)
                } else if link != nil {
                    SecureField("Paseo 비밀번호가 있을 때만 입력", text: $password)
                } else if !setupNote.isEmpty {
                    Text(setupNote).font(.callout).foregroundStyle(Color.orange)
                    Button("연결 다시 확인") { inspect(selection) }
                } else if selection == nil {
                    Text("현재 스냅에서 선택을 확인할 수 없습니다.").foregroundStyle(.secondary)
                } else { ProgressView().controlSize(.small) }
            }
        }
        .disabled(home.sendingHandoff)
        .onChange(of: task) { _, _ in decisions = []; password = "" }
    }

    private func progress(_ value: PaseoReceipt, agent: HermesButton.AgentState?, duplicate: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            if duplicate { Text("기존 인계가 있어 새 세션을 열지 않았습니다.").font(.callout) }
            Text(value.sessionTitle).font(.headline.monospaced()).textSelection(.enabled)
            if !value.matchesSelection {
                Text("이전 스냅 또는 다른 결정으로 요청한 인계입니다. 지금 선택한 내용은 보내지 않았습니다.")
            } else {
                switch value.phase {
                case .reserved, .uncertain:
                    Text("생성 여부 확인이 필요합니다. 다시 보내지 말고 Paseo에서 위 제목을 확인하세요.")
                case .created: Text("새 세션 생성 · 작업 조회 대기 중")
                case .read:
                    Text("작업 조회 · 근거 확인 대기 중").accessibilityIdentifier("codex-handoff-read")
                case .acknowledged:
                    Label("Codex가 작업과 근거를 받았습니다.", systemImage: "checkmark.circle.fill").foregroundStyle(accent)
                        .accessibilityIdentifier("codex-handoff-acknowledged")
                }
            }
            if value.phase != .acknowledged && (value.matchesSelection || value.phase == .reserved) {
                Text("이 창을 열어 두면 같은 인계 기록을 자동으로 다시 확인합니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if agent == .approvalRequired {
                Label("조회 당시 사용자 승인 대기 · Paseo에서 요청을 검토하세요.", systemImage: "hand.raised.fill")
                    .foregroundStyle(Color.orange)
            } else if agent == .error || agent == .closed {
                Text("세션이 중지됐거나 오류가 발생했습니다. Paseo에서 확인하세요.").foregroundStyle(Color.orange)
            }
            Text("작업 완료 여부와 변경 파일은 Paseo에서 확인하세요.").font(.callout).foregroundStyle(.secondary)
        }.accessibilityElement(children: .contain).accessibilityIdentifier("codex-handoff-result")
    }

    private func inspect(_ selected: HermesButton.Selection?) {
        // After sending, the record being followed no longer depends on the current page.
        guard sent == nil else { return }
        let ticket = UUID()
        request = ticket
        home.watchReview(selected, draftID: draft.id)
        link = nil; checked = nil; inspectedReceipt = nil; setupNote = ""
        guard let selected, !home.sendingHandoff, !finished else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let paths = RuntimePaths()
            let disk = try? Policy.current(at: paths.policy)
            let existing = disk.flatMap { selected.watch.read(paths: paths, policy: $0) }
            let connected = try? HermesButton.Link.load(paths: paths, root: selected.root)
            DispatchQueue.main.async {
                guard request == ticket, selection == selected else { return }
                inspectedReceipt = existing
                link = connected
                checked = selected
                if connected == nil {
                    setupNote = "이 프로젝트에서 hermes_handoff.py --connect-app으로 한 번 연결하세요. 모델이나 설치 경로가 바뀌면 다시 연결합니다."
                }
            }
        }
    }

    private func send() {
        guard canSend, let selected = selection, let link else { return }
        let secret = password
        password = ""
        sent = selected
        home.sendHandoff(selected, link: link, password: secret) { result in
            switch result {
            case .success(let value): report = value
            case .failure(let error):
                switch error as? HermesButton.Failure {
                case .notStarted:
                    failure = "생성을 요청하지 않았습니다. Paseo 연결과 선택한 Codex 모델을 확인한 뒤 다시 시도하세요."
                case .cancelled:
                    failure = "로컬 인계를 중단했습니다. 이미 열린 세션은 계속 실행될 수 있으니 Paseo에서 확인하세요."
                case .uncertain:
                    failure = "인수 상태를 확인할 수 없습니다. 재전송 전에 Paseo의 세션과 연결 설정을 확인하세요."
                case .unavailable:
                    failure = "Hermes를 실행할 수 없습니다. 연결 설정과 설치 경로를 확인하세요."
                default:
                    failure = "최신 스냅이나 인계 권한, 연결 설정이 변경됐습니다. 다시 확인하세요."
                }
            }
        }
    }
}
