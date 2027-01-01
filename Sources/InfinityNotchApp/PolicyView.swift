import SwiftUI
import ServiceManagement
import AppKit
import InfinityCore

struct PolicyView: View {
    @ObservedObject var model: PanelModel
    @State private var showsCompactSupport = false

    var body: some View {
        VStack(alignment: .leading) {
            Picker("수집 설정", selection: $model.showReception) {
                Text("프로젝트 설정").tag(false)
                Text("수신 진단").tag(true)
            }.pickerStyle(.segmented)
            if model.showReception { diagnostics } else { settings }
            // Below the list, not inside it: what a button did must be readable wherever the list is scrolled to.
            if !model.message.isEmpty {
                Divider()
                Text(model.message).font(.caption).lineLimit(6).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    .accessibilityIdentifier("settings-message")
            }
        }
    }

    private var diagnostics: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("프로젝트별 마지막 수신").font(.headline)
                    Spacer()
                    Button("새로고침") { model.loadPolicy() }.disabled(model.busy)
                }
                if let report = model.reception {
                    Text("원장 반영 대기 \(report.pending)건").font(.caption)
                    if model.policy.projects.isEmpty { Text("등록된 프로젝트 없음") }
                    ForEach(model.policy.projects, id: \.root) { project in
                        Divider()
                        Text(URL(fileURLWithPath: project.root).lastPathComponent).font(.subheadline.weight(.semibold))
                            .help(project.root).accessibilityLabel(project.root)
                        ForEach(report.lines(for: project.root), id: \.self) { Text($0).font(.caption) }
                    }
                    Divider()
                    Text("전체 거절 사유").font(.headline)
                    Text("보관 중인 로그의 집계입니다. 거절된 경로와 세션 ID는 기록하지 않습니다.").font(.caption)
                    ForEach(report.drops, id: \.self) { Text($0).font(.caption) }
                } else { Text("수신 기록 조회 중") }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Projects first: they are what this page is opened for. The app-wide switches follow.
    private var settings: some View {
        ScrollViewReader { list in
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("프로젝트 추가…") { chooseFolder() }
                    Button(model.policy.paused ? "수집 재개" : "전체 일시정지") {
                        let paused = !model.policy.paused
                        model.updatePolicy { $0.paused = paused }
                    }
                }
                Text("선택한 폴더와 하위 폴더에 적용됩니다. 겹치는 경로는 가장 안쪽 설정을 따릅니다.").font(.caption)
                if model.policy.projects.isEmpty { CollectionNotice() }
                ForEach(model.policy.projects, id: \.root) { project in
                    Divider()
                    ProjectSettingsRow(model: model, project: project) { configure(project) }
                }
                if !model.unlisted.isEmpty {
                    Divider()
                    Text(UnlistedProjectRow.title).font(.subheadline.weight(.semibold))
                    Text(UnlistedProjectRow.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(model.unlisted, id: \.projectId) { UnlistedProjectRow(model: model, item: $0) }
                }
                Divider()
                Text("앱 설정").font(.subheadline.weight(.semibold))
                    .background { if NoticeProbe.enabled { NoticeProbe(key: "below") } }
                Button {
                    showsCompactSupport.toggle()
                    // The answer opens below the button, which may be the last thing in view: bring it in.
                    if showsCompactSupport { DispatchQueue.main.async { list.scrollTo("compact-unsupported") } }
                } label: {
                    Label("Compact Snap 지원 여부", systemImage: showsCompactSupport ? "chevron.down" : "chevron.right")
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsCompactSupport ? "펼쳐짐" : "접힘")
                .accessibilityIdentifier("compact-support-toggle")
                if showsCompactSupport {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Compact Snap · 미지원").font(.callout.weight(.semibold))
                            .accessibilityIdentifier("compact-unsupported")
                        Text("이 버전은 에이전트 세션 압축을 지원하지 않습니다. 지금까지의 작업은 Quick Snap으로 위키에 저장할 수 있습니다.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.id("compact-unsupported")
                }
                SnapSizeControl(model: model)
                SnapPresentationRows(model: model)
                PaseoLinkRow(model: model, link: model.paseoLink)
                LoginItemRow()
                HStack {
                    Text("표시 화면")
                    ForEach(PanelDisplayMode.allCases, id: \.self) { mode in
                        Button(mode.title) { model.setDisplays(mode) }.disabled(model.displays == mode)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.disabled(model.busy || !model.ready)
        }
    }

    func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.prompt = "범위 설정"
        guard picker.runModal() == .OK, let picked = picker.url else { return }
        // The same limit as `inotch project add`: a home folder would collect every project below it.
        guard let root = try? Policy.projectRoot(picked.path) else {
            model.message = "홈 폴더와 그 상위 폴더는 추가할 수 없습니다. 구체적인 프로젝트 폴더를 고르세요."
            return
        }
        configure(model.policy.projects.first { $0.root == root } ?? Policy.Project(root: root, textMode: .metadataOnly))
    }

    func configure(_ project: Policy.Project) {
        let alert = NSAlert()
        alert.messageText = "프로젝트 수집 설정"
        alert.informativeText = project.root + "\n지정 세션은 공급자:ID 형식으로 쉼표로 구분하세요. 공급자는 codex, claude, antigravity, hermes입니다. Paseo 경유 세션에도 원래 공급자를 사용하세요. 빈 목록은 모두 차단합니다."
        let text = NSPopUpButton()
        text.addItems(withTitles: ["메타데이터만", "마스킹한 요청·응답·명령 포함"])
        text.selectItem(at: project.textMode == .metadataOnly ? 0 : 1)
        let scope = NSPopUpButton()
        scope.addItems(withTitles: ["모든 세션", "지정 세션만"])
        scope.selectItem(at: project.mode == .allSessions ? 0 : 1)
        let ids = NSTextField(string: (project.allowedSessions ?? model.policy.sessionsAllow).joined(separator: ", "))
        let stack = NSStackView(views: [text, scope, ids])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: 90)
        ids.widthAnchor.constraint(equalToConstant: 315).isActive = true
        alert.accessoryView = stack
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var updated = project
        updated.mode = scope.indexOfSelectedItem == 0 ? .allSessions : .listedSessions
        updated.textMode = text.indexOfSelectedItem == 0 ? .metadataOnly : .scanned
        let values = ids.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard updated.mode == .allSessions || values.allSatisfy({ key in
            let parts = key.components(separatedBy: ":")
            return parts.count == 2 && HookAdapter(rawValue: parts[0]) != nil && CommonEvent.safeIdentifier(parts[1])
        }) else { model.message = "세션 식별자 형식을 확인하세요."; return }
        updated.allowedSessions = values
        model.updatePolicy { policy in
            policy.projects.removeAll { $0.root == project.root }
            policy.projects.append(updated)
        }
    }
}

/// Sounds, and whether a snap the app starts by itself opens the scene. A snap the person starts always shows it.
struct SnapPresentationRows: View {
    static let soundsNote = "스톤이 켜질 때와 스냅할 때 나는 소리입니다."
    static let sceneNote = "꺼 두면 자동 스냅은 창과 소리 없이 저장만 하고, 노치의 스톤과 패널의 한 줄로 알립니다. 직접 누른 Quick Snap은 언제나 장면을 보여 줍니다."
    @ObservedObject var model: PanelModel
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("소리", isOn: Binding(get: { model.presentation.sounds }, set: { on in
                var value = model.presentation; value.sounds = on; model.setPresentation(value)
            })).accessibilityIdentifier("sounds-toggle")
            Text(Self.soundsNote).font(.caption2).foregroundStyle(.secondary)
            Toggle("자동 스냅 때도 스냅 장면 보기", isOn: Binding(get: { model.presentation.autoSnapScene }, set: { on in
                var value = model.presentation; value.autoSnapScene = on; model.setPresentation(value)
            })).accessibilityIdentifier("auto-snap-scene-toggle")
            Text(Self.sceneNote).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct PaseoLinkRow: View {
    @ObservedObject var model: PanelModel
    @ObservedObject var link: PaseoLinkState
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Paseo 상태 연결", isOn: Binding(get: { link.enabled }, set: { model.setPaseoLink($0) }))
                .accessibilityIdentifier("paseo-link-toggle")
            Text("켜면 10초마다 로컬 Paseo의 에이전트 목록·상태·승인 대기 개수만 읽습니다(paseo ls, paseo permit ls). 대화 내용과 승인 요청 내용은 읽지 않습니다. 허용한 프로젝트의 세션만 표시합니다.")
                .font(.caption2).foregroundStyle(.secondary)
            if link.enabled { Text(link.summary).font(.caption2).accessibilityIdentifier("paseo-link-summary") }
        }
    }
}

/// Login item via SMAppService.mainApp (macOS 13+). Off unless the user turns it on here.
/// macOS may ask for approval in System Settings › General › Login Items.
struct LoginItemRow: View {
    @State private var status = SMAppService.mainApp.status
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("로그인 시 자동 실행", isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: { on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    error = nil
                } catch { self.error = "변경 실패 · 시스템 설정 › 일반 › 로그인 항목을 확인하세요." }
                status = SMAppService.mainApp.status
            })).accessibilityIdentifier("login-item-toggle")
            Text(error ?? Self.describe(status)).font(.caption2).foregroundStyle(.secondary)
        }.onAppear { status = SMAppService.mainApp.status }
    }
    static func describe(_ s: SMAppService.Status) -> String {
        switch s {
        case .enabled: return "켜짐 · 다음 로그인부터 자동으로 실행됩니다."
        case .requiresApproval: return "승인 필요 · 시스템 설정 › 일반 › 로그인 항목에서 허용하세요."
        case .notRegistered: return "꺼짐"
        case .notFound: return "이 위치의 앱은 등록할 수 없습니다. 앱을 고정 위치에 둔 뒤 다시 시도하세요."
        @unknown default: return "상태 미상"
        }
    }
}

/// First-run notice (USER_BRIEF §18): what is collected, what never is, and where it is kept.
struct CollectionNotice: View {
    static let lines = [
        "아직 수집하는 프로젝트가 없습니다. 프로젝트를 추가하기 전에는 아무것도 저장하지 않습니다.",
        "수집하는 것: 허용한 프로젝트에서 새로 시작한 세션의 상태, 요청·마지막 응답·실행한 명령(비밀값 마스킹), 변경한 파일 경로.",
        "수집하지 않는 것: 도구 출력 본문, 파일 내용, 환경 변수, 기존 대화 기록, 키 입력과 화면.",
        "\"메타데이터만\"을 고르면 요청·응답·명령 문장도 저장하지 않습니다. \"위키 저장 끄기\"는 세션 상태만 표시합니다.",
        "범위를 좁히기 전에 받은 미저장 문장은 이 Mac의 대기 폴더나 원장에 남습니다. 위키·인계·검색에는 나오지 않습니다. 다시 허용한 뒤 스냅하면 한 번 저장됩니다. \"기록 지우기\"는 프로젝트 기록 전체를 지웁니다.",
        "저장 위치: 이 Mac의 Brain 폴더(Markdown과 SQLite). 외부로 보내지 않고, 모델도 호출하지 않습니다.",
        "훅은 프로젝트 줄의 \"훅 설치·제거…\"에서 미리보기를 확인한 뒤에만 설치됩니다. \"전체 일시정지\"로 언제든 멈출 수 있습니다.",
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Self.lines.indices, id: \.self) { i in
                Text(Self.lines[i]).font(.caption).fixedSize(horizontal: false, vertical: true)
                    .background { if NoticeProbe.enabled { NoticeProbe(key: String(i)) } }
            }
        }
        .padding(8).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityIdentifier("collection-notice")
    }
}

/// 개발 앱의 첫 실행 검사에서만 실제 문단과 다음 항목의 위치를 측정한다.
struct NoticeProbe: NSViewRepresentable {
    static let enabled = CommandLine.arguments.contains("--check-first-run")
    let key: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier("notice-probe-" + key)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// One registered project in the settings list. Two rows of buttons: six in one row did not fit the 420 pt panel.
/// Erasing sits on a line of its own, away from the everyday switches.
struct ProjectSettingsRow: View {
    @ObservedObject var model: PanelModel
    let project: Policy.Project
    let configure: () -> Void

    private func update(_ edit: @escaping (inout Policy.Project) -> Void) {
        let root = project.root
        model.updatePolicy { policy in
            if let i = policy.projects.firstIndex(where: { $0.root == root }) { edit(&policy.projects[i]) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(project.root).font(.caption).lineLimit(2).truncationMode(.middle).help(project.root)
            Text(project.excluded == true ? "수집 제외" :
                (project.textMode == .metadataOnly ? "메타데이터만" : "마스킹한 텍스트 포함") +
                " · " + (project.mode == .allSessions ? "모든 세션" : "지정 세션") +
                (project.wikiEnabled ? "" : " · 위키 저장 꺼짐(상태 보기만)") +
                (project.autoSnapEnabled ? " · 자동 스냅" : ""))
            HStack {
                Button("범위·텍스트 변경…", action: configure)
                Button("내보내기…") { model.exportProject(projectRoot: project.root) }
                    .help("이 프로젝트의 위키·메모·인계 문서·스냅 세대·원본 이벤트를 선택한 폴더에 복사합니다. 원본은 바뀌지 않습니다.")
                Button("훅 설치·제거…") { model.manageHooks(projectRoot: project.root) }
                    .disabled(project.excluded == true)
                    .help("이 프로젝트에만 Codex·Claude Code 훅을 설치하거나 제거합니다. 설치 전 미리보기를 보여 줍니다.")
            }
            HStack {
                let wikiOn = project.wikiEnabled, autoOn = project.autoSnap == true, excluded = project.excluded == true
                Button(wikiOn ? "위키 저장 끄기" : "위키 저장 켜기") { update { $0.wiki = wikiOn ? false : nil } }
                    .help("끄면 요청·응답·명령을 저장하지 않고 세션 상태만 표시합니다. 스냅도 하지 않습니다.")
                Button(autoOn ? "자동 스냅 끄기" : "자동 스냅 켜기") { update { $0.autoSnap = autoOn ? nil : true } }
                    .disabled(!wikiOn || excluded)
                    .help("켜면 에이전트가 답을 마치거나 세션이 끝난 뒤 20초 동안 새 기록이 없을 때 그 세션을 스스로 스냅합니다. 기본은 꺼짐입니다.")
                Button(excluded ? "허용" : "제외") { update { $0.excluded = !excluded } }
            }
            if project.excluded != true {
                VStack(alignment: .leading, spacing: 3) {
                    Label(model.reception?.codexStatus(for: project.root) ?? "Codex · 수신 상태 확인 전",
                          systemImage: "antenna.radiowaves.left.and.right").font(.caption.weight(.semibold))
                    Text("Paseo 목록만으로는 작업이 기록되지 않습니다. 이 폴더의 Codex에서 /hooks로 설치된 명령을 검토하고 신뢰한 뒤 요청을 보내세요. 수신 진단에서 새로고침할 수 있습니다.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 3)
            }
            if project.autoSnapEnabled {
                Toggle("컨텍스트 측정값 90% 이상일 때만 자동 스냅", isOn: Binding(
                    get: { project.highContextOnly == true },
                    set: { on in update { $0.highContextOnly = on ? true : nil } }))
                    .help("응답 후 20초 동안 새 작업이 없고 최근 사용량이 90% 이상일 때 저장합니다. Codex 추정치와 Unknown은 제외합니다.")
            }
            if project.textMode == .metadataOnly, project.excluded != true {
                Button("미저장 본문만 버리기…", role: .destructive) {
                    model.discardPendingText(root: project.root)
                }.accessibilityIdentifier("discard-pending-text")
            }
            Button("기록 지우기…", role: .destructive) { model.eraseProject(projectRoot: project.root) }
                .help("이 프로젝트에 대해 저장한 위키·메모·인계 문서·스냅·원본 기록을 휴지통으로 옮기고 원장에서 지웁니다. 무엇이 지워지는지 먼저 보여 줍니다. 연결(허용·훅)은 그대로입니다.")
                .accessibilityIdentifier("erase-project")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A folder that still has records in the Brain but no line above: it was disconnected (`inotch disconnect`), or it
/// is the development example. Nothing to configure, so only the two things that can be done with records.
struct UnlistedProjectRow: View {
    static let title = "목록에 없지만 기록이 남은 폴더"
    static let note = "연결을 끊었거나 개발용 예시로 만든 기록입니다. 수집 설정은 없고, 내보내거나 지울 수 있습니다."
    @ObservedObject var model: PanelModel
    let item: RecordedProject

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.root).font(.caption).lineLimit(2).truncationMode(.middle).help(item.root)
            Text("스냅 \(item.snapshots)개 · 기록 \(item.events)건")
            HStack {
                Button("내보내기…") { model.exportProject(projectRoot: item.root) }
                    .disabled(item.snapshots == 0)
                    .help(item.snapshots == 0 ? "스냅한 적이 없어 내보낼 문서가 없습니다." : "이 폴더의 위키·메모·인계 문서·스냅 세대·원본 이벤트를 선택한 폴더에 복사합니다.")
                Button("기록 지우기…", role: .destructive) { model.eraseProject(projectRoot: item.root) }
                    .help("이 폴더에 대해 저장한 기록을 휴지통으로 옮기고 원장에서 지웁니다. 무엇이 지워지는지 먼저 보여 줍니다.")
                    .accessibilityIdentifier("erase-unlisted")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
