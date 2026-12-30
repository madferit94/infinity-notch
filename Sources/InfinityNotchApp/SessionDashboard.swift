import SwiftUI
import InfinityCore

extension SessionInfo {
    /// Display label: an unconfirmed live status is shown as "확인 불가", never as a live state.
    var displayLabel: String { unconfirmed ? "확인 불가" : status.monitorLabel }
    fileprivate var displaySymbol: String { unconfirmed ? "questionmark.circle" : status.symbol }
    fileprivate var displayTint: Color { unconfirmed ? .secondary : status.tint }
    fileprivate var displayPriority: Int { unconfirmed ? 3 : status.priority }
}

extension SessionStatus {
    var monitorLabel: String {
        switch self {
        case .waitingApproval: return "승인 대기"
        case .waitingInput: return "입력 대기"
        case .toolExecuting: return "도구 실행"
        case .running: return "작업 중"
        case .idle: return "대기"
        case .completed: return "종료"
        case .disconnected: return "연결 끊김"
        case .error: return "오류"
        case .unknown: return "상태 미상"
        }
    }

    fileprivate var priority: Int {
        switch self {
        case .waitingApproval, .error: return 0
        case .waitingInput: return 1
        case .running, .toolExecuting: return 2
        case .idle, .unknown: return 3
        case .disconnected, .completed: return 4
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .waitingApproval: return "hand.raised.fill"
        case .waitingInput: return "bubble.left.fill"
        case .running: return "waveform"
        case .toolExecuting: return "terminal"
        case .error: return "exclamationmark.triangle.fill"
        case .disconnected: return "bolt.slash"
        case .idle: return "circle"
        case .completed: return "checkmark"
        case .unknown: return "questionmark"
        }
    }

    fileprivate var tint: Color {
        switch self {
        case .waitingApproval: return Color(red: 1, green: 0.75, blue: 0.37)
        case .error: return .red
        case .waitingInput: return Color(red: 0.72, green: 0.66, blue: 0.98)
        case .toolExecuting, .running: return Color(red: 0.49, green: 0.82, blue: 0.74)
        default: return .secondary
        }
    }
}

struct SessionDashboard {
    struct Project: Identifiable {
        let id: String
        let title: String
        let cards: [Engine.Card]
    }
    let ongoing: [Engine.Card]
    let projects: [Project]

    // 프로젝트별 표시 순서를 따라간다. 오래된 상태는 실제 응답 대기로 세지 않는다.
    struct Attention: Identifiable {
        let status: SessionStatus
        let keys: [String]
        var id: String { status.rawValue }

        func next(after current: String?) -> String? {
            guard let current, let index = keys.firstIndex(of: current) else { return keys.first }
            return keys[(index + 1) % keys.count]
        }
    }

    var attention: [Attention] {
        let visible = projects.flatMap(\.cards).filter { !$0.session.unconfirmed }
        return [SessionStatus.waitingApproval, .waitingInput, .error].compactMap { status in
            let keys = visible.filter { $0.session.status == status }.map(\.id)
            return keys.isEmpty ? nil : Attention(status: status, keys: keys)
        }
    }

    init(_ cards: [Engine.Card]) {
        let ordered = cards.sorted { lhs, rhs in
            let a = lhs.session, b = rhs.session
            if a.displayPriority != b.displayPriority { return a.displayPriority < b.displayPriority }
            if a.lastEventAt != b.lastEventAt { return (a.lastEventAt ?? .distantPast) > (b.lastEventAt ?? .distantPast) }
            return a.number < b.number
        }
        ongoing = ordered.filter { $0.session.status != .completed && $0.session.status != .disconnected }
        let groups = Dictionary(grouping: ordered, by: { $0.session.projectId })
        let roots = Set(cards.map { $0.session.projectRoot })
        let names = Dictionary(grouping: roots, by: { URL(fileURLWithPath: $0).lastPathComponent })
        var seen = Set<String>()
        projects = ordered.compactMap { card in
            let s = card.session
            guard seen.insert(s.projectId).inserted, let members = groups[s.projectId] else { return nil }
            let name = URL(fileURLWithPath: s.projectRoot).lastPathComponent
            return Project(id: s.projectId, title: names[name]?.count == 1 ? name : s.projectRoot, cards: members)
        }
    }
}

/// Bounded to two indicators per side so an arbitrary number of sessions cannot cover the camera.
struct SessionWing: View {
    let sessions: [Engine.Card]
    let trailing: Bool
    var body: some View {
        let count = sessions.count
        let visible = Array(sessions.prefix(count > 4 ? 3 : 4))
        let split = (visible.count + 1) / 2
        let wing = trailing ? Array(visible.dropFirst(split)) : Array(visible.prefix(split))
        HStack(spacing: 3) {
            ForEach(wing) { card in
                let s = card.session
                let title = "\(s.agentType.title) \(s.number) · \(s.displayLabel)" +
                    (s.contextUsage == nil ? "" : " · " + ContextSample.label(s.contextUsage) +
                     (s.contextSource == .codex ? " · 추정" : ""))
                HStack(spacing: 2) {
                    Image(systemName: s.displaySymbol)
                    Text(String(s.number)).monospacedDigit()
                }
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(s.displayTint).frame(minWidth: 21)
                .padding(.vertical, 3).background(s.displayTint.opacity(0.12), in: Capsule())
                .overlay(alignment: .topTrailing) {
                    if let value = s.contextUsage, value >= ContextSample.warning {
                        Circle().fill(Color.orange).frame(width: 5, height: 5)
                    }
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(title)
                .help(title + " · " + s.sessionId + (s.hasMockEvents ? " · 개발용 예시(MOCK)" : ""))
            }
            if trailing && count > 4 {
                Text("+\(count - visible.count)").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary).accessibilityLabel("다른 세션 \(count - visible.count)개")
            }
        }.lineLimit(1).minimumScaleFactor(0.65).frame(width: 58)
    }
}

extension PanelModel {
    func selectSession(_ key: String) {
        guard !processing, cards.contains(where: { $0.id == key }) else { return }
        detail = nil
        selection = key
        message = ""
    }

    /// 클릭 시점의 최신 목록을 사용한다. 선택만 바꾸며 저장과 인계는 실행하지 않는다.
    func nextSession(needing status: SessionStatus) -> String? {
        guard !processing, let group = dashboard.attention.first(where: { $0.status == status }),
              let key = group.next(after: current?.id) else { return nil }
        selectSession(key)
        return key
    }
}

struct SessionShortcuts: View {
    @ObservedObject var model: PanelModel
    let scroll: ScrollViewProxy

    var body: some View {
        let groups = model.dashboard.attention
        if model.cards.count > 1 && !groups.isEmpty {
            HStack(spacing: 7) {
                ForEach(groups) { group in
                    let status = group.status
                    Button {
                        if let key = model.nextSession(needing: status) {
                            scroll.scrollTo(key, anchor: .center)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: status.symbol)
                            Text(status.monitorLabel)
                            Text(String(group.keys.count)).monospacedDigit().fontWeight(.bold)
                        }
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(status.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(status.tint).disabled(model.processing)
                    .accessibilityIdentifier("next-session-" + group.id)
                    .accessibilityLabel("\(status.monitorLabel) \(group.keys.count)개")
                    .accessibilityHint("해당 상태의 다음 세션으로 이동")
                    .help("다음 " + status.monitorLabel + " 세션 선택")
                }
                Spacer(minLength: 0)
            }.font(.caption.weight(.medium)).lineLimit(1)
        }
    }
}

struct ProjectSessions: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        ForEach(model.dashboard.projects) { project in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                    Text(project.title).lineLimit(1).truncationMode(.middle)
                    Text("· \(project.cards.count)").monospacedDigit()
                    Spacer()
                    if let first = project.cards.first, !model.wikiEnabled(first) {
                        Label("상태 보기만 · 위키 저장 꺼짐", systemImage: "eye")
                            .font(.caption2).accessibilityIdentifier("wiki-off-" + project.id)
                    } else if project.cards.count > 1 {
                        Button("프로젝트 스냅") { model.snapProject(project.id) }
                            .buttonStyle(.borderless).disabled(model.busy || !project.cards.contains { $0.session.unsnappedCount > 0 })
                            .help("이 프로젝트에서 새 기록이 있는 세션을 한 번에 저장")
                    }
                }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(project.cards) { card in
                    let s = card.session
                    let selected = model.current?.id == card.id
                    Button {
                        model.selectSession(card.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selected ? "circle.inset.filled" : "circle")
                                .font(.caption2).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text("\(s.agentType.title) \(s.number)").fontWeight(.semibold)
                                    if let percent = s.contextUsage, !s.unconfirmed {
                                        Text(ContextSample.short(percent, source: s.contextSource)).font(.caption2).monospacedDigit()
                                            .foregroundStyle(percent >= ContextSample.warning ? Color.orange : Color.secondary)
                                            .help(ContextSample.originLabel(s.contextSource))
                                            .accessibilityLabel(ContextSample.label(percent) +
                                                (s.contextSource == .codex ? " · 추정" : ""))
                                    }
                                    if s.viaPaseo { Text("Paseo 경유").font(.caption2).foregroundStyle(.secondary) }
                                    if s.hasMockEvents { Text("개발용 예시(MOCK)").font(.caption2).foregroundStyle(.secondary) }
                                }
                                Text(s.lastPrompt ?? (s.sessionId.hasPrefix(PaseoLink.placeholderPrefix)
                                        ? "Paseo 에이전트 " + String(s.sessionId.dropFirst(PaseoLink.placeholderPrefix.count).prefix(7))
                                        : s.sessionId)).lineLimit(1).truncationMode(.middle)
                                    .font(.caption).foregroundStyle(.secondary)
                                if let seen = s.lastEventAt {
                                    Text("마지막 확인 " + seen.formatted(date: .omitted, time: .standard))
                                        .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                                }
                            }
                            Spacer(minLength: 4)
                            if s.unconfirmed {
                                Label("확인 불가", systemImage: "questionmark.circle")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .help("오랫동안 소식이 없거나 Paseo 연결을 확인하지 못했습니다. 마지막으로 본 상태: " + s.status.monitorLabel)
                            } else {
                                Label(s.status.monitorLabel, systemImage: s.status.symbol)
                                    .font(.caption).foregroundStyle(s.status.tint)
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
                        .background(.white.opacity(selected ? 0.08 : 0.02), in: RoundedRectangle(cornerRadius: 5))
                    }.buttonStyle(.plain).disabled(model.processing)
                        .contextMenu {
                            Button("목록에서 삭제", role: .destructive) { model.hideSession(card) }
                                .disabled(model.busy || model.processing)
                        }
                        .accessibilityIdentifier("session-row-" + s.sessionKey)
                        .accessibilityValue(s.displayLabel)
                        .help(s.projectRoot + " · " + s.sessionId)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(card.id)
                }
            }
        }
    }
}
