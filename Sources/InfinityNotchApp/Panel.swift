import SwiftUI
import AppKit
import InfinityCore

/// Keep the data source next to the percentage. A model-window estimate and Claude's own
/// status line can use different denominators.
private struct ContextLine: View {
    let session: SessionInfo
    let canSnap: Bool
    var body: some View {
        let percent = session.contextUsage
        HStack(spacing: 6) {
            Text(PanelModel.unsnappedLabel(session))
            Spacer(minLength: 2)
            if let percent {
                ProgressView(value: percent, total: 100)
                    .progressViewStyle(.linear).frame(width: 56)
                    .tint(percent >= ContextSample.warning ? Color.orange : Color.mint)
                    .accessibilityHidden(true)
            }
            Text(ContextSample.label(percent)).monospacedDigit().fixedSize()
                .accessibilityIdentifier("context-meter")
        }.font(.caption)
        if let percent {
            HStack(spacing: 6) {
                Text(ContextSample.originLabel(session.contextSource)).foregroundStyle(.secondary)
                if percent >= ContextSample.warning && session.unsnappedContent > 0 && canSnap {
                    Label("Quick Snap 권장", systemImage: "bolt.fill").foregroundStyle(.orange)
                }
            }.font(.caption)
        }
    }
}

struct PanelView: View {
    @ObservedObject var model: PanelModel
    let expanded: Bool
    let gap: CGFloat
    let barHeight: CGFloat

    private var states: [Stone: StoneState] {
        Dictionary(uniqueKeysWithValues: Stone.allCases.map { ($0, model.state(of: $0)) })
    }

    var body: some View {
        VStack(spacing: 0) {
            StoneRail(states: states, gap: gap, height: barHeight,
                      sessions: expanded || !model.showsSessionRail ? [] : model.dashboard.ongoing)
            if expanded, model.gauntletPage != nil {
                GauntletInspection(model: model)
            } else if expanded, !model.settings, let card = model.current, let detail = model.detail, detail.session == card.id {
                SourcesView(model: model, card: card, detail: detail)
            } else if expanded {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 10) {
                        Text("Infinity Notch").font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
                        Spacer()
                        // Development bundle only: in the installed app it would put made-up records beside real ones.
                        if !model.settings && RuntimePaths.isDevelopmentBundle {
                            Button("개발용 예시(MOCK) 추가") { model.example() }
                                .font(.caption).disabled(model.busy || !model.ready)
                        }
                        Button {
                            model.settings.toggle()
                            if model.settings { model.loadPolicy() }
                        } label: {
                            Image(systemName: model.settings ? "arrow.backward" : "slider.horizontal.3")
                        }.help(model.settings ? "세션으로 돌아가기" : "수집 설정")
                         .accessibilityLabel(model.settings ? "세션으로 돌아가기" : "수집 설정")
                         .accessibilityIdentifier("panel-settings").disabled(model.busy)
                        Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                            .help("종료").accessibilityLabel("종료")
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                    if !model.settings && model.cards.count < 2 {
                        LiveGauntlet(sequence: model.sequence?.session == model.current?.id ? model.sequence : nil,
                                  states: states)
                            .overlay(alignment: .bottomTrailing) {
                                Button { model.gauntletPage = .session } label: {
                                    Label("건틀렛 확대", systemImage: "arrow.up.left.and.arrow.down.right")
                                }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                            }
                    }
                    Divider()
                    if model.settings { PolicyView(model: model) } else {
                    if let card = model.current {
                        HStack {
                            Text("세션 \(model.cards.count)개").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            if model.cards.count >= 2 {
                                Button("건틀렛 확대") { model.gauntletPage = .session }.buttonStyle(.plain).font(.caption)
                            }
                            let session = card.session
                            let readable = model.policy.allowsPanelText(agent: session.agentType, sessionId: session.sessionId,
                                                                         root: session.projectRoot)
                            Button { model.openCodexHandoff() } label: {
                                Label("Codex 인계", systemImage: "arrow.up.right.square")
                            }
                            .buttonStyle(.plain).font(.caption.weight(.semibold)).foregroundStyle(Color.cyan)
                            .disabled(model.busy || !model.ready || !readable)
                            .accessibilityIdentifier("panel-codex-handoff")
                            .help("저장된 할 일을 선택합니다. 확인 화면에서 직접 인계할 때만 새 세션을 엽니다.")
                            Button {
                                model.showSources(card)
                            } label: {
                                Label("출처·인계 보기", systemImage: "doc.text.magnifyingglass")
                            }.buttonStyle(.plain).font(.caption).disabled(model.busy || !readable)
                        }
                    }
                    ScrollViewReader { scroll in
                        SessionShortcuts(model: model, scroll: scroll)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                if !model.ready && !model.busy { Button("저장소 다시 열기") { model.start() } }
                                if model.spoolFailures > 0 { Text("처리 보류 \(model.spoolFailures)건 · 원본 스풀 유지, 5초 후 재시도").foregroundStyle(.orange) }
                                ForEach(model.conflicts) { conflict in
                                    Text("공개 충돌 · " + conflict.path).font(.headline)
                                    Text(conflict.detail).font(.caption)
                                    Button("편집본 보존 후 자동 갱신 재개…") {
                                        let alert = NSAlert()
                                        alert.messageText = "편집본을 보존하고 위키를 재생성할까요?"
                                        alert.informativeText = conflict.path + "\n현재 편집본은 같은 폴더의 .edited- 파일에, 교체 중 발생했던 편집본은 Brain의 .inotch/kept-edits에 보존합니다."
                                        alert.addButton(withTitle: "취소")
                                        alert.addButton(withTitle: "보존 후 재생성")
                                        if alert.runModal() == .alertSecondButtonReturn { model.archive(conflict) }
                                    }.disabled(model.busy)
                                    Button("고정 파일 유지 · 이후 세대에만 저장…") {
                                        let alert = NSAlert()
                                        alert.messageText = "이 경로의 자동 갱신을 중지할까요?"
                                        alert.informativeText = conflict.path + "\n현재 파일을 보존합니다. 이 경로의 새 내용은 스냅 세대에서 확인할 수 있습니다."
                                        alert.addButton(withTitle: "취소")
                                        alert.addButton(withTitle: "고정 파일 유지")
                                        if alert.runModal() == .alertSecondButtonReturn { model.keep(conflict) }
                                    }.disabled(model.busy)
                                }
                                if model.cards.isEmpty { Text("관측된 세션이 없습니다.").foregroundStyle(.secondary) }
                                ProjectSessions(model: model)
                                if let card = model.current {
                                    if let prompt = card.session.lastPrompt {
                                        Text(String(prompt.prefix(80))).font(.callout).lineLimit(2)
                                    }
                                    if let visible = model.displayCards.first(where: { $0.id == card.id }) {
                                        ContextLine(session: visible.session, canSnap: model.wikiEnabled(card))
                                    }
                                    Text("최근 출처 · \(card.source)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(card.source)
                                }
                                if let notice = model.awayNotice {
                                    Text(notice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                        .accessibilityIdentifier("away-notice")
                                }
                                if !model.message.isEmpty { Text(model.message).font(.caption).fixedSize(horizontal: false, vertical: true) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Divider()
                    HStack {
                        Button { model.openBrainHome() } label: {
                            Label {
                                Text("세컨드 브레인 열기")
                            } icon: {
                                if let image = Bundle.main.image(forResource: "second-brain@2x") {
                                    Image(nsImage: image).resizable().scaledToFit().frame(width: 23, height: 18)
                                } else { Image(systemName: "books.vertical") }
                            }
                        }.buttonStyle(.plain).help("프로젝트의 스톤, 결정과 근거 보기")
                        Button { model.openGraph() } label: {
                            Label("관계 그래프", systemImage: "point.3.connected.trianglepath.dotted")
                        }.buttonStyle(.plain).disabled(model.current == nil)
                        Spacer()
                        Button { model.snap() } label: {
                            Label(model.processing ? "저장 중…" : "Quick Snap", systemImage: "bolt.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .foregroundStyle(Color(white: 0.10))
                                .background(Color(red: 0.87, green: 0.76, blue: 0.58), in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain)
                         .disabled(model.busy || model.current == nil || model.current.map { !model.wikiEnabled($0) } == true)
                         .help(model.current.map { model.wikiEnabled($0) } == false ? PanelModel.wikiOff : "현재 세션의 새 기록을 위키에 저장")
                    }.disabled(!model.ready)
                    }
                }.padding(.top, 8).padding([.horizontal, .bottom], 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(expanded ? Color(red: 0.075, green: 0.078, blue: 0.085) : .black)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .environment(\.colorScheme, .dark)
    }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class HoverHost: NSHostingView<PanelView> {
    var hover: ((Bool) -> Void)?
    /// Development checks drive the panel themselves. The real pointer passing over the notch while a check runs
    /// must not collapse or expand it (that made checks fail whenever the Mac was in use).
    static var ignoresPointer = false
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { if !Self.ignoresPointer { hover?(true) } }
    override func mouseExited(with event: NSEvent) { if !Self.ignoresPointer { hover?(false) } }
}

