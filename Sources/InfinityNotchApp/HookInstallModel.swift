import AppKit
import InfinityCore

/// Settings action: preview, then install or remove project-scoped Codex / Claude Code hooks.
/// Nothing is written until the user presses "설치" or "제거" in the confirmation dialog.
extension PanelModel {
    static func hookHelperPath() -> String? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("inotch").path
    }

    func manageHooks(projectRoot root: String) {
        guard let bundled = Self.hookHelperPath() else { message = "번들 안의 수신기(inotch)를 찾을 수 없습니다."; return }
        withStorage { [self] engine in
            // Hooks name the fixed link in the data folder, which this app keeps pointed at its own receiver.
            guard let helper = try? HookInstaller.refreshStableHelper(support: engine.paths.support, pointingAt: bundled) else {
                DispatchQueue.main.async { self.message = "수신기 연결 파일을 만들 수 없습니다." }
                return
            }
            let installer = HookInstaller(support: engine.paths.support, helper: helper)
            let plans: [(HookInstaller.Agent, Result<HookInstaller.Plan, Error>)] = HookInstaller.Agent.allCases.map { agent in
                (agent, Result { try installer.plan(agent, project: root) })
            }
            let installed = HookInstaller.Agent.allCases.filter { installer.installed($0, project: root) }
            DispatchQueue.main.async { self.presentHookDialog(root: root, installer: installer, plans: plans, installed: installed) }
        }
    }

    private func presentHookDialog(root: String, installer: HookInstaller,
                                   plans: [(HookInstaller.Agent, Result<HookInstaller.Plan, Error>)],
                                   installed: [HookInstaller.Agent]) {
        let alert = NSAlert()
        alert.messageText = "프로젝트 훅 설치 · " + URL(fileURLWithPath: root).lastPathComponent
        var lines = [root, ""]
        var boxes: [(HookInstaller.Agent, NSButton, HookInstaller.Plan)] = []
        for (agent, result) in plans {
            switch result {
            case .success(let plan):
                let state = installed.contains(agent) ? (plan.alreadyInstalled ? "설치됨" : "설치됨(갱신 필요)") : "없음"
                lines.append("\(agent.title) · \(state)")
                lines.append("  파일: \(plan.path)\(plan.existed ? " (기존 설정 내용 보존 · 키 순서·들여쓰기는 정리됨 · 백업 후 수정)" : " (새로 만듦)")")
                lines.append("  이벤트 \(plan.addedEvents.count)종 · 기존 훅 그룹 \(plan.preservedHookGroups)개 유지")
                lines.append("  " + agent.trustStep)
                let box = NSButton(checkboxWithTitle: agent.title + " 설치/갱신", target: nil, action: nil)
                box.state = plan.alreadyInstalled ? .off : .on
                boxes.append((agent, box, plan))
            case .failure(let error):
                lines.append("\(agent.title) · 설치할 수 없음 · \(Self.describe(error))")
            }
        }
        lines.append("")
        lines.append("훅은 이 프로젝트에서 새로 시작한 세션의 이벤트를 Infinity Notch로 보냅니다. 기존 대화는 읽지 않습니다.")
        lines.append("앱을 옮기면 훅은 아무것도 하지 않고 종료합니다(에이전트를 막지 않음).")
        lines.append(".claude/settings.local.json 과 .codex/hooks.json 을 저장소에 커밋하지 않으려면 .gitignore를 확인하세요.")
        alert.informativeText = lines.joined(separator: "\n")
        if !boxes.isEmpty {
            let stack = NSStackView(views: boxes.map(\.1))
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.frame = NSRect(x: 0, y: 0, width: 300, height: CGFloat(boxes.count) * 24)
            alert.accessoryView = stack
        }
        alert.addButton(withTitle: "설치")
        alert.addButton(withTitle: "취소")
        if !installed.isEmpty { alert.addButton(withTitle: "제거") }
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            let chosen = boxes.filter { $0.1.state == .on }
            withStorage { [self] _ in
                var done: [String] = [], failed: [String] = []
                for (agent, _, plan) in chosen {
                    do { try installer.apply(plan); done.append(agent.title) }
                    catch { failed.append("\(agent.title)(\(Self.describe(error)))") }
                }
                DispatchQueue.main.async {
                    self.message = done.isEmpty && failed.isEmpty ? "변경 없음" :
                        (done.isEmpty ? "" : "훅 설치 · " + done.joined(separator: ", ") + " · 각 에이전트에서 신뢰 승인이 필요합니다. ")
                        + (failed.isEmpty ? "" : "실패 · " + failed.joined(separator: ", "))
                }
            }
        } else if response == .alertThirdButtonReturn {
            withStorage { [self] _ in
                var removed: [String] = [], failed: [String] = []
                for agent in installed {
                    do { try installer.remove(agent, project: root); removed.append(agent.title) }
                    catch { failed.append("\(agent.title)(\(Self.describe(error)))") }
                }
                DispatchQueue.main.async {
                    self.message = "훅 제거 · " + removed.joined(separator: ", ") + (failed.isEmpty ? "" : " · 실패 " + failed.joined(separator: ", "))
                }
            }
        }
    }

    static func describe(_ error: Error) -> String {
        switch error as? HookInstaller.InstallError {
        case .projectNotAllowed: return "홈 폴더나 그 상위 폴더에는 설치하지 않습니다(전역 설정이 됨)"
        case .unsafePath: return "설정 폴더가 링크이거나 파일이 아닙니다"
        case .unreadableSettings: return "기존 설정 파일을 JSON으로 읽을 수 없어 건드리지 않았습니다"
        case .changedSincePreview: return "미리보기 후 파일이 바뀌었습니다. 다시 시도하세요"
        case .invalidHelper: return "수신기 경로가 올바르지 않습니다"
        case nil: return error.localizedDescription
        }
    }
}

extension PanelModel {
    /// Copies one project's knowledge into a folder the user picks. The Brain is not modified.
    func exportProject(projectRoot root: String) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.prompt = "여기에 내보내기"
        picker.message = "선택한 폴더 안에 새 폴더(InfinityNotch-프로젝트-시각)를 만듭니다."
        guard picker.runModal() == .OK, let parent = picker.url else { return }
        let id = ProjectIdentity.projectId(root: root)
        withStorage { [self] engine in
            let text: String
            do {
                guard let store = engine.coordinator?.store else { throw CocoaError(.fileReadUnknown) }
                let result = try ProjectExport.export(store: store, brain: engine.paths.brain, projectId: id, to: parent)
                text = "내보내기 완료 · 파일 \(result.files)개 · 스냅 \(result.snapshots)건"
                    + (result.skipped.isEmpty ? "" : " · 찾지 못한 항목 \(result.skipped.count)개") + "\n" + result.folder.path
            } catch let error as ProjectExport.ExportError {
                switch error {
                case .unknownProject, .nothingToExport: text = "내보낼 스냅이 없습니다. 먼저 Quick Snap으로 저장하세요."
                case .badDestination: text = "Brain 폴더 안이나 없는 폴더로는 내보낼 수 없습니다."
                case .destinationExists: text = "같은 이름의 폴더가 이미 있습니다. 잠시 뒤 다시 시도하세요."
                }
            } catch { text = "내보내기 실패 · " + error.localizedDescription }
            DispatchQueue.main.async { self.message = text }
        }
    }
}
