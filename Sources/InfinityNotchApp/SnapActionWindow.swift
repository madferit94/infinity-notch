import AppKit
import SwiftUI
import InfinityCore

private final class ActionContent: ObservableObject {
    @Published var sequence: SnapSequence
    @Published var states: [Stone: StoneState]
    let rehearsal: Bool
    let cadence = CommandLine.arguments.contains("--check-launch") ? RenderCadence() : nil
    init(_ sequence: SnapSequence, _ states: [Stone: StoneState], rehearsal: Bool) {
        self.sequence = sequence
        self.states = states
        self.rehearsal = rehearsal
    }
}

private struct ActionView: View {
    @ObservedObject var content: ActionContent
    var body: some View {
        GeometryReader { geometry in
            LiveGauntlet(sequence: content.sequence, states: content.states, height: geometry.size.height,
                         outside: true, rehearsal: content.rehearsal, cadence: content.cadence)
                .environment(\.colorScheme, .dark)
        }
    }
}

/// Independent of hover tracking. A slow write can keep this window in the contact pose.
final class SnapActionWindow {
    let panel: NotchPanel
    let source: CGDirectDisplayID
    let wasExpanded: Bool
    var ended: (() -> Void)?
    var scheduleSnapSound: ((TimeInterval) -> (() -> Void)?)?
    var seatingSound: LocalCuePlayer.Playback?
    private let content: ActionContent
    private var closeWork: DispatchWorkItem?
    private var cancelScheduledSound: (() -> Void)?
    private var generation = 0
    var started: TimeInterval { content.sequence.started }
    var isRehearsal: Bool { content.rehearsal }

    init(sequence: SnapSequence, states: [Stone: StoneState], rehearsal: Bool, surface: Delegate.Surface,
         size: SnapActionSize) {
        content = ActionContent(sequence, states, rehearsal: rehearsal)
        source = surface.displayID
        wasExpanded = surface.host.rootView.expanded
        // Create the window at its real size. A window created with an empty content rect and resized later
        // never composites its Metal layer on macOS 26: the label shows but the gauntlet stays invisible.
        panel = NotchPanel(contentRect: Self.frame(on: surface, size: size), styleMask: [.borderless,.nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue+1)
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let host = NSHostingView(rootView: ActionView(content: content))
        host.sizingOptions = []
        panel.contentView = host
        resize(on: surface, size: size)
        panel.orderFrontRegardless()
        if rehearsal { scheduleClose(after: sequence.earliestActionRelease+1.95-ProcessInfo.processInfo.systemUptime) }
    }
    private static func frame(on surface: Delegate.Surface, size: SnapActionSize) -> NSRect {
        let screen = surface.screen
        let notch = PanelGeometry(screen: screen.frame, inset: screen.safeAreaInsets.top,
                                  left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea,
                                  menuHeight: NSStatusBar.system.thickness, expanded: false)
        return size.frame(screen: screen.frame, notch: notch.frame)
    }
    func resize(on surface: Delegate.Surface, size: SnapActionSize) {
        panel.setFrame(Self.frame(on: surface, size: size), display: true)
    }
    func finish(_ sequence: SnapSequence) {
        content.sequence = sequence
        let terminal: StoneState? = sequence.outcome == .verified ? .synced :
            (sequence.outcome == .failed || sequence.outcome == .needsAttention ? .error : nil)
        if let terminal {
            for stone in sequence.participants { content.states[stone] = terminal }
        }
        let now = ProcessInfo.processInfo.systemUptime
        if sequence.outcome != .verified {
            seatingSound?.cancel()
            seatingSound = nil
        }
        if !isRehearsal, cancelScheduledSound == nil,
           let time = sequence.snapSoundTime(reducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
            cancelScheduledSound = scheduleSnapSound?(max(time, seatingSound?.endsAt ?? time))
        }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let start = sequence.dissolveStart(reduced: reduced) {
            scheduleClose(after: max(1.0, start + GauntletDissolve.duration + 0.80 - now))
        } else {
            scheduleClose(after: 1.05)
        }
    }
    private func scheduleClose(after delay: TimeInterval) {
        closeWork?.cancel()
        generation += 1
        let id = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == id else { return }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                self.ended?()
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.19
                    self.panel.animator().alphaValue = 0
                }
                // A nonactivating window can leave the compositor before its
                // animation completion handler runs. Own its lifetime explicitly.
                DispatchQueue.main.asyncAfter(deadline: .now()+0.20) { [weak self] in
                    guard let self, self.generation == id else { return }
                    self.ended?()
                }
            }
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now()+delay, execute: work)
    }
    func dismiss() {
        generation += 1
        cancelScheduledSound?()
        seatingSound?.cancel()
        seatingSound = nil
        cancelScheduledSound = nil
        closeWork?.cancel()
        if !isRehearsal, content.sequence.outcome == .verified, let probe = content.cadence {
            let intervals = probe.intervals
            let gpu = probe.dissolveGPU.sorted()
            if let peak = gpu.last {
                print("dissolveGPU frames=\(gpu.count) medianMS=\(gpu[gpu.count / 2]) maxMS=\(peak)")
            }
            let out = RuntimePaths().support.deletingLastPathComponent().appendingPathComponent("action-cadence.json")
            if let data = try? JSONEncoder().encode(intervals) { try? data.write(to: out, options: .withoutOverwriting) }
        }
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

extension Delegate {
    func installSnapAction() {
        model.stonesActivated = { [weak self] stones in
            guard let self, !self.screenHidden, self.model.presentation.sounds else { return }
            self.sounds.activate(stones)
        }
        model.seatingSoundDuration = { [weak self] in self?.sounds.prepare(.seated)?.duration ?? 0 }
        model.actionChanged = { [weak self] sequence in
            guard let self else { return }
            if sequence.outcome != nil {
                if self.actionWindow?.started == sequence.started { self.actionWindow?.finish(sequence) }
            } else if !self.screenHidden, !self.model.sequenceIsQuiet {
                if self.model.presentation.sounds { self.sounds.prepare(.snap) }
                self.presentAction(sequence, rehearsal: false)
            }
        }
        model.previewAction = { [weak self] in
            guard let self, !self.model.busy else { return }
            let show = SnapSequence(started: ProcessInfo.processInfo.systemUptime, session: "preview",
                                    participants: Stone.allCases, rehearsal: true)
            self.presentAction(show, rehearsal: true)
        }
        model.actionSizeChanged = { [weak self] in self?.repositionAction() }
    }
    func repositionAction() {
        guard let actionWindow else { return }
        if let surface = surfaces.first(where: { $0.displayID == actionWindow.source }) {
            actionWindow.resize(on: surface, size: model.snapSize)
        } else { closeAction(restore: false) }
    }
    func closeAction(restore: Bool) {
        guard let action = actionWindow else { return }
        actionWindow = nil
        action.dismiss()
        if restore, action.wasExpanded, let source = surfaces.first(where: { $0.displayID == action.source }) {
            let pointer = NSEvent.mouseLocation
            let g = PanelGeometry(screen: source.screen.frame, inset: source.screen.safeAreaInsets.top,
                                  left: source.screen.auxiliaryTopLeftArea, right: source.screen.auxiliaryTopRightArea,
                                  menuHeight: NSStatusBar.system.thickness, expanded: true)
            place(source, expanded: g.frame.contains(pointer))
        }
    }
    private func presentAction(_ sequence: SnapSequence, rehearsal: Bool) {
        let eventWindow = NSApp.currentEvent?.window
        let surface = surfaces.first { $0.panel === eventWindow }
            ?? surfaces.first { $0.screen.frame.contains(NSEvent.mouseLocation) } ?? surfaces.first
        guard let surface else { return }
        closeAction(restore: true)
        let values = Dictionary(uniqueKeysWithValues: Stone.allCases.map { stone in
            let state: StoneState = sequence.participants.contains(stone) ? .active : (sequence.mounted.contains(stone) ? .synced : .dormant)
            return (stone, state)
        })
        let action = SnapActionWindow(sequence: sequence, states: values, rehearsal: rehearsal, surface: surface, size: model.snapSize)
        actionWindow = action
        action.scheduleSnapSound = { [weak self] time in
            guard let self, self.model.presentation.sounds else { return nil }
            return self.sounds.schedule(.snap, at: time)?.cancel
        }
        if !rehearsal, model.presentation.sounds,
           let time = sequence.seatingSoundTime(reducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
            action.seatingSound = sounds.schedule(.seated, at: time)
        }
        action.ended = { [weak self, weak action] in
            guard let self, let action, self.actionWindow === action else { return }
            self.closeAction(restore: true)
        }
        place(surface, expanded: false)
    }
}
