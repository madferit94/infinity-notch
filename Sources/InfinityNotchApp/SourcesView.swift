import AppKit
import SwiftUI
import InfinityCore

struct SourcesView: View {
    @ObservedObject var model: PanelModel
    let card: Engine.Card
    let detail: PanelModel.Detail
    var handoffBoard: NSPasteboard = .general
    @State private var expandedSource: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { model.detail = nil } label: { Image(systemName: "chevron.backward") }
                    .accessibilityLabel("세션으로 돌아가기").help("세션으로 돌아가기")
                Text("이벤트 출처").font(.system(size: 17, weight: .semibold))
                Spacer()
                if card.session.hasMockEvents { Text("개발용 예시(MOCK)").font(.caption).foregroundStyle(.secondary) }
            }.buttonStyle(.plain)
            HStack(spacing: 5) {
                Image(systemName: "folder")
                Text(URL(fileURLWithPath: card.session.projectRoot).lastPathComponent).lineLimit(1)
                Text("·")
                Text(card.session.agentType.title + " / " + card.session.sessionId)
                    .lineLimit(1).truncationMode(.middle)
            }.font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("최근 이벤트").font(.caption.weight(.semibold))
                Spacer()
                Text("\(detail.sources.count)건").font(.caption.monospacedDigit())
            }.foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(detail.sources) { source in
                        sourceRow(source)
                        Divider()
                    }
                    if detail.sources.isEmpty { Text("저장된 이벤트가 없습니다.").foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("프로젝트 인계 문서").font(.caption.weight(.semibold))
                    if let handoff = detail.handoff {
                        Text(handoff.snapshot).font(.caption2.monospaced()).lineLimit(1)
                    } else {
                        Text(detail.handoffNote ?? "검증된 최신 스냅 없음").font(.caption)
                    }
                }.foregroundStyle(.secondary)
                Spacer()
                Button { model.copyHandoff(card, to: handoffBoard) } label: { Label("인계 명령 복사", systemImage: "doc.on.doc") }
                    .accessibilityIdentifier("copy-project-handoff")
                    .controlSize(.small).disabled(detail.handoff == nil || model.busy)
            }
            if !model.message.isEmpty { Text(model.message).font(.caption).lineLimit(2).help(model.message) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
    }

    private func sourceRow(_ source: SourceRecord) -> some View {
        let event = source.event
        let open = expandedSource == source.id
        return VStack(alignment: .leading, spacing: 5) {
            Button {
                expandedSource = open ? nil : source.id
            } label: {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: symbol(event.eventType)).frame(width: 17).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(title(event)).font(.callout.weight(.semibold))
                            Spacer()
                            Text(event.timestamp, format: .dateTime.month().day().hour().minute())
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2)
                        }
                        if let excerpt = source.excerpt {
                            Text(excerpt).lineLimit(open ? nil : 2).font(.callout)
                        }
                        HStack(spacing: 5) {
                            Image(systemName: source.state == "verified" ? "checkmark.circle" : "circle")
                            Text(status(source.state))
                            Text("·")
                            Text(evidence(event.verification))
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityValue(open ? "펼쳐짐" : "접힘")
            if open {
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.sourceName + " · " + event.eventType.rawValue)
                    Text(source.id).font(.caption2.monospaced()).textSelection(.enabled)
                    if source.state == "verified" {
                        SourceLocationView(model: model, source: source)
                    }
                }.font(.caption).foregroundStyle(.secondary).padding(.leading, 26)
            }
        }.padding(.vertical, 8)
    }

    private func status(_ value: String?) -> String {
        switch value {
        case "verified": return "저장 검증 완료"
        case "needs_attention": return "공개 확인 필요"
        case "committed": return "공개 대기"
        case nil: return "미스냅"
        default: return value ?? ""
        }
    }

    /// A prompt is "사용자 요청" only when the person typed it; an orchestrator can deliver another agent's text.
    private func title(_ event: CommonEvent) -> String {
        guard event.eventType == .promptSubmitted, event.verification != .userStated else { return event.eventType.sourceTitle }
        return event.isAgentNotification ? "다른 에이전트의 알림" : "다른 에이전트가 보낸 요청"
    }

    private func evidence(_ value: VerificationStatus) -> String {
        switch value {
        case .observed: return "관측 기록"
        case .userStated: return "사용자 진술"
        case .agentClaim: return "에이전트 보고"
        case .userConfirmed: return "사용자 확인"
        case .unknown: return "근거 미상"
        }
    }

    private func symbol(_ type: EventType) -> String {
        switch type {
        case .orchestratorLinked: return "link"
        case .statusObserved: return "dot.radiowaves.left.and.right"
        case .promptSubmitted: return "text.bubble"
        case .toolStarted, .toolCompleted, .toolFailed: return "terminal"
        case .turnStopped: return "text.quote"
        default: return "circle.dotted"
        }
    }

}

extension EventType {
    var sourceTitle: String {
        switch self {
        case .orchestratorLinked: return "Paseo 세션 연결"
        case .statusObserved: return "상태 확인"
        case .promptSubmitted: return "사용자 요청"
        case .toolStarted: return "도구 실행 시작"
        case .toolCompleted: return "도구 실행 완료"
        case .toolFailed: return "도구 실행 실패"
        case .turnStopped: return "응답 종료"
        case .sessionStarted: return "세션 시작"
        case .sessionEnded: return "세션 종료"
        case .sessionDisconnected: return "세션 연결 해제"
        case .approvalRequested: return "승인 요청"
        case .turnInterrupted: return "응답 중단"
        case .compactStarted: return "컨텍스트 압축 시작"
        case .compactCompleted: return "컨텍스트 압축 완료"
        case .subagentStarted: return "하위 에이전트 시작"
        case .subagentStopped: return "하위 에이전트 종료"
        }
    }
}

private struct SourceLocationView: View {
    let model: PanelModel
    let source: SourceRecord
    @State private var location: VerifiedSourceLocation?
    @State private var failed = false
    @State private var revealRequest = 0
    @State private var checking = true

    var body: some View {
        Group {
            if let location {
                Button("원본 \(location.line)행 · Finder에서 보기") { checking = true; revealRequest += 1 }
                    .controlSize(.small).disabled(checking).help(location.file.path)
            } else if failed {
                Text("원본 파일과 이벤트를 대조할 수 없습니다.")
            } else {
                Text("원본 대조 중…")
            }
        }
        .task(id: revealRequest) {
            let requested = revealRequest > 0
            do {
                let match = try await model.locateSource(source)
                guard !Task.isCancelled else { return }
                location = match
                failed = match == nil
                if requested, let match { NSWorkspace.shared.activateFileViewerSelecting([match.file]) }
            } catch {
                guard !Task.isCancelled else { return }
                location = nil
                failed = true
            }
            checking = false
        }
    }
}
