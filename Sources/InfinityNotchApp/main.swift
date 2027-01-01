import AppKit
import SwiftUI
import InfinityCore

final class Delegate: NSObject, NSApplicationDelegate {
    let model = PanelModel()
    let sounds = LocalCuePlayer()
    struct Surface {
        let displayID: CGDirectDisplayID
        let panel: NotchPanel
        let host: HoverHost
        let screen: NSScreen
    }
    var surfaces: [Surface] = []
    var actionWindow: SnapActionWindow?
    /// The screen is locked or asleep: save as usual, but open no snap window and play no sound.
    var screenHidden = false
    var panel: NotchPanel { surfaces[0].panel }
    var host: HoverHost { surfaces[0].host }
    var timer: Timer?
    let initialFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
    /// What the checks test about focus: this app is not the one in front. Which other app is in front may change
    /// while a check runs (the person at the Mac switches apps), and that is not this app taking focus.
    var focusLeftAlone: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() }
    var preview: String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--render-preview"), i + 1 < args.count else { return nil }
        return args[i+1]
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        if let i = CommandLine.arguments.firstIndex(of: "--render-visuals") {
            do {
                guard i + 1 < CommandLine.arguments.count else { exit(64) }
                try VisualCapture().run(at: URL(fileURLWithPath: CommandLine.arguments[i+1]))
            } catch {
                fputs("시각 검사 실패 · \(error)\n", stderr)
                exit(1)
            }
            exit(0)
        }
        model.restoreDisplays()
        installSnapAction()
        rebuildSurfaces()
        model.sessionRailChanged = { [weak self] in
            guard let self else { return }
            for surface in surfaces where !surface.host.rootView.expanded { place(surface, expanded: false) }
        }
        model.changeDisplays = { [weak self] in self?.rebuildSurfaces() }
        layout(preview != nil)
        if let preview {
            guard !surfaces.isEmpty else { exit(1) }
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            do {
                guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
                try data.write(to: URL(fileURLWithPath: preview))
            } catch { exit(1) }
            NSApp.terminate(nil)
            return
        }
        model.start()
        if CommandLine.arguments.contains("--audition-sounds") { auditionSounds() }
        if CommandLine.arguments.contains("--check-brain-home") { checkBrainHome() }
        if CommandLine.arguments.contains("--check-compact-support") { checkCompactSupport() }
        if CommandLine.arguments.contains("--check-first-run") { checkFirstRun() }
        if CommandLine.arguments.contains("--check-graph") { checkGraph() }
        if CommandLine.arguments.contains("--check-graph-files") { checkGraphFiles() }
        if CommandLine.arguments.contains("--check-auto-snap") { checkAutoSnap() }
        // Runs like the real app in an isolated folder so that a script can drive it from the terminal
        // (scripts/check-terminal.py). Ends when the script leaves a "stop" file, or after two minutes.
        if CommandLine.arguments.contains("--check-serve") {
            let stop = RuntimePaths().support.deletingLastPathComponent().appendingPathComponent("stop")
            let started = Date()
            Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
                if FileManager.default.fileExists(atPath: stop.path) { exit(0) }
                if Date().timeIntervalSince(started) > 120 { exit(1) }
            }
        }
        if CommandLine.arguments.contains("--check-sessions") { checkSessionDashboard() }
        if CommandLine.arguments.contains("--check-erase") { checkEraseFlow() }
        if CommandLine.arguments.contains("--check-paseo-status") { checkPaseoStatus() }
        if CommandLine.arguments.contains("--check-paseo-link") { checkPaseoLink() }
        if CommandLine.arguments.contains("--check-freshness") { checkFreshness() }
        if CommandLine.arguments.contains("--check-workflow") { checkLiveWorkflow() }
        // Plays the preview once. scripts/check-snap-visible.py captures it from outside this process.
        if CommandLine.arguments.contains("--check-preview") {
            DispatchQueue.main.asyncAfter(deadline: .now()+1) { [self] in model.previewAction?() }
            DispatchQueue.main.asyncAfter(deadline: .now()+9) { [self] in exit(actionWindow == nil ? 0 : 1) }
        }
        // Opens the panel four times and leaves it open, for the same outside capture.
        if CommandLine.arguments.contains("--check-panel") {
            for i in 0..<4 {
                DispatchQueue.main.asyncAfter(deadline: .now()+1+Double(i)*3) { [self] in print("panelOpen"); fflush(stdout); layout(true) }
                DispatchQueue.main.asyncAfter(deadline: .now()+3.4+Double(i)*3) { [self] in layout(false) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now()+13.5) { exit(0) }
        }
        if CommandLine.arguments.contains("--check-window-keys") { checkWindowKeys() }
        if CommandLine.arguments.contains("--check-reopen") { checkReopenedWorkflow() }
        refreshScreenVisibility()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshScreenVisibility()
            self?.model.poll()
        }
        if CommandLine.arguments.contains("--measure-mock") {
            measureMock()
        }
        if CommandLine.arguments.contains("--check-launch") {
            afterStorage { [self] in checkRestoredPanel() }
        }
    }

    private func checkRestoredPanel() {
        guard model.ready, !surfaces.isEmpty else { exit(1) }
        // Session restoration can widen the collapsed rail. Compare both frames with the same dashboard loaded.
        layout(false)
        let collapsed = panel.frame
        host.hover?(true)
        let expandedHeight = panel.frame.height
        let originalWindow = panel.windowNumber
        rebuildSurfaces()
        guard panel.windowNumber == originalWindow, host.rootView.expanded, panel.frame.height == expandedHeight else { exit(1) }
        print("checkDisplayRefresh=true")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let listed = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]])?
                .contains { ($0[kCGWindowNumber as String] as? Int) == panel.windowNumber } == true
            host.hover?(false)
            let focus = front != getpid() && !panel.isKeyWindow
            let layoutOK = expandedHeight > collapsed.height && panel.frame == collapsed
            print("visible=\(panel.isVisible) windowListed=\(listed) key=\(panel.isKeyWindow) appPID=\(getpid()) frontBefore=\(initialFront ?? -1) frontAfter=\(front ?? -1) frame=\(collapsed) restoredFrame=\(panel.frame) sessionRail=\(model.showsSessionRail) expandedHeight=\(expandedHeight) storageReady=\(model.ready)")
            let ok = listed && panel.isVisible && layoutOK && focus && model.ready
            print("checkLaunch=\(ok)")
            guard ok else { exit(1) }
            rebuildSurfaces(on: [])
            guard surfaces.isEmpty else { exit(1) }
            applicationDidChangeScreenParameters(Notification(name: NSApplication.didChangeScreenParametersNotification))
            guard surfaces.first?.panel.isVisible == true, !host.rootView.expanded else { exit(1) }
            print("checkDisplayReattach=true")
            if CommandLine.arguments.contains("--check-mock") {
                checkExample()
            } else { exit(0) }
        }
    }

    func afterStorage(timeout: Double = 8, _ action: @escaping () -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func check() {
            if !model.busy { action(); return }
            guard Date() < deadline else { exit(1) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { check() }
        }
        check()
    }

    private func checkExample() {
        guard ProcessInfo.processInfo.environment["INOTCH_BRAIN"] != nil, model.cards.isEmpty else { exit(1) }
        layout(true)
        model.gauntletPage = .allStones
        captureVisiblePanel(as: "gauntlet-preview-window.png")
        model.setSnapSize(SnapActionSize(160))
        model.previewAction?()
        DispatchQueue.main.asyncAfter(deadline: .now()+1.05) { [self] in
            guard let rehearsal = actionWindow, rehearsal.isRehearsal, rehearsal.panel.frame.width == 160,
                  rehearsal.panel.ignoresMouseEvents, !rehearsal.panel.isKeyWindow, focusLeftAlone else {
                print("rehearsalCheckFailed window=\(actionWindow != nil) rehearsal=\(actionWindow?.isRehearsal ?? false) width=\(actionWindow?.panel.frame.width ?? 0) key=\(actionWindow?.panel.isKeyWindow ?? false) focusLeftAlone=\(focusLeftAlone)")
                exit(1)
            }
            do { try captureAppWindow(rehearsal.panel,name:"size-160-window.png") } catch { exit(1) }
            model.setSnapSize(SnapActionSize(800))
            let screen = surfaces[0].screen.frame
            let expected = SnapActionSize(800).frame(screen: screen, notch: panel.frame)
            print("actionMeasured=\(rehearsal.panel.frame) requested=\(expected)")
            guard abs(rehearsal.panel.frame.minX-expected.minX) <= 1,
                  abs(rehearsal.panel.frame.minY-expected.minY) <= 1, rehearsal.panel.frame.size == expected.size,
                  (try? SnapActionSize.load(from: RuntimePaths().support))?.points == 800 else { exit(1) }
            print("checkActionSize=160,\(Int(expected.width))")
            model.setSnapSize(.fitScreen)
            let fit = SnapActionSize.fitScreen.frame(screen: screen, notch: panel.frame)
            guard rehearsal.panel.frame.size == fit.size else { exit(1) }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.16) { [self] in
                do { try captureAppWindow(rehearsal.panel,name:"size-fit-window.png") } catch { exit(1) }
                print("checkFitScreen=\(Int(fit.width))")
                model.setSnapSize(.standard)
                closeAction(restore:false)
                layout(true)
                model.gauntletPage = nil
                checkSnapAndSources()
            }
        }
    }

    private func checkSnapAndSources() {
        guard model.cards.isEmpty, model.sequence == nil, model.ready, !model.busy else { exit(1) }
        print("checkGauntletPreview=true")
        model.example()
        afterStorage { [self] in
            // "수집 중" lasts 0.55 s after arrival; under load the storage wait can outlast it, so check what was shown.
            guard let card = model.current, card.session.hasMockEvents, card.session.unsnappedCount == 4,
                  Stone.allCases.allSatisfy({ card.states[$0] == .active && model.collectingSeen[card.id]?.contains($0) == true }) else {
                print("collectingCheckFailed cards=\(model.cards.count) unsnapped=\(model.current?.session.unsnappedCount ?? -1) states=\(Stone.allCases.map { model.state(of: $0).rawValue })")
                exit(1)
            }
            print("checkCollecting=true")
            model.snap()
            afterStorage { [self] in
                guard model.current?.session.unsnappedCount == 0,
                      model.current?.states.values.allSatisfy({ $0 == .synced }) == true else {
                    print("postSnapStateFailed unsnapped=\(model.current?.session.unsnappedCount ?? -1)")
                    exit(1)
                }
                let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                guard let playback = model.sequence, playback.outcome == .verified,
                      let release = playback.snapSoundTime(reducedMotion: reduced) else {
                    print("verifiedPlaybackMissing outcome=\(model.sequence?.outcome?.rawValue ?? "none")")
                    exit(1)
                }
                guard let start = playback.dissolveStart(reduced: reduced) else { exit(1) }
                for (offset, name) in [(-0.09, "hand-intact"), (GauntletDissolve.duration * 0.45, "stone-fade"),
                                       (GauntletDissolve.duration + 0.23, "stone-saved")] {
                    let delay = max(0, start + offset - ProcessInfo.processInfo.systemUptime)
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
                        guard let action = actionWindow, action.started == playback.started else { exit(1) }
                        do { try captureAppWindow(action.panel, name: name + ".png") }
                        catch { exit(1) }
                    }
                }
                // A bundled or user-supplied seating sound changes the release time.
                let delay = max(0, release + 0.68 - ProcessInfo.processInfo.systemUptime)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
                    let now = ProcessInfo.processInfo.systemUptime
                    guard model.sequence?.frame(at: now, reduced: reduced).phase == .complete,
                          panel.isVisible, !panel.isKeyWindow else {
                        print("snapFrameCheckFailed elapsedSinceRelease=\(now-release) phase=\(String(describing: model.sequence?.frame(at: now, reduced: reduced).phase)) visible=\(panel.isVisible) key=\(panel.isKeyWindow)")
                        exit(1)
                    }
                    guard let action = actionWindow, !action.isRehearsal, action.panel.ignoresMouseEvents,
                          !action.panel.isKeyWindow, !host.rootView.expanded, action.panel.frame.width == CGFloat(model.snapSize.points),
                          focusLeftAlone else {
                        print("actionWindowCheckFailed width=\(actionWindow?.panel.frame.width ?? 0) expected=\(model.snapSize.points) expanded=\(host.rootView.expanded) focusLeftAlone=\(focusLeftAlone)")
                        exit(1)
                    }
                    do { try captureAppWindow(action.panel, name: "snap-action-window.png") }
                    catch { print("actionCaptureFailed=\(error)"); exit(1) }
                    print("checkActionWindow=true")
                    afterActionDismissed { [self] in
                        layout(true)
                        captureVisiblePanel(as: "verified-window.png")
                        model.gauntletPage = .session
                        captureVisiblePanel(as: "gauntlet-window.png")
                        model.gauntletPage = nil
                        model.showSources(card)
                        afterStorage { [self] in
                            guard let detail = model.detail, detail.session == card.id, detail.handoff == nil, detail.handoffNote == Engine.handoffDenied,
                                  detail.sources.count == 4, detail.sources.allSatisfy({ $0.state == "verified" }),
                                  detail.sources.contains(where: { $0.event.verification == .userStated }) else { exit(1) }
                            captureVisiblePanel(as: "sources-window.png")
                            print("checkVerifiedSources=true")
                            model.snap()
                            afterStorage { [self] in
                                guard model.sequence?.outcome == .noop else { exit(1) }
                                print("checkMockSnap=true")
                                print("checkRepeatNoop=true")
                                afterActionDismissed { [self] in layout(true); checkOpenSourceUpdates(card) }
                            }
                        }
                    }
                }
            }
        }
    }

    func captureVisiblePanel(as name: String) {
        guard panel.isVisible, !panel.isKeyWindow, host.rootView.expanded else { print("captureWindowStateFailed=\(name)"); exit(1) }
        do { try captureAppWindow(panel, name: name) } catch { print("captureFailed=\(name) \(error)"); exit(1) }
    }
    private func afterActionDismissed(_ done: @escaping () -> Void) {
        let deadline = ProcessInfo.processInfo.systemUptime+7
        func check() {
            if actionWindow == nil { print("checkActionDismissed=true"); done(); return }
            guard ProcessInfo.processInfo.systemUptime < deadline else { print("actionDismissTimeout=true"); exit(1) }
            DispatchQueue.main.asyncAfter(deadline: .now()+0.05) { check() }
        }
        check()
    }

    func applicationDidChangeScreenParameters(_ note: Notification) {
        rebuildSurfaces()
    }
    func rebuildSurfaces(on screens: [NSScreen] = NSScreen.screens) {
        let targets: [NSScreen]
        switch model.displays {
        case .all: targets = screens
        case .primary: targets = Array(screens.prefix(1))
        case .builtIn:
            let builtIn = screens.first { screen in
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
                return CGDisplayIsBuiltin(id.uint32Value) != 0
            }
            targets = (builtIn ?? screens.first).map { [$0] } ?? []
        }
        var remaining = Dictionary(uniqueKeysWithValues: surfaces.map { ($0.displayID, $0) })
        var next: [Surface] = []
        for screen in targets {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            if let kept = remaining.removeValue(forKey: id.uint32Value) {
                let surface = Surface(displayID: id.uint32Value, panel: kept.panel, host: kept.host, screen: screen)
                place(surface, expanded: kept.host.rootView.expanded)
                next.append(surface)
                continue
            }
            // Never start from an empty content rect: on macOS 26 such a window does not composite the
            // Metal gauntlet after it is resized. place(_:expanded:) sets the real frame below.
            let panel = NotchPanel(contentRect: NSRect(x: screen.frame.midX, y: screen.frame.maxY-1, width: 1, height: 1),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.hidesOnDeactivate = false
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            let host = HoverHost(rootView: PanelView(model: model, expanded: false, gap: 0, barHeight: 24))
            host.sizingOptions = []
            host.hover = { [weak self, weak panel] expanded in
                guard let self, let surface = self.surfaces.first(where: { $0.panel === panel }), self.actionWindow?.source != surface.displayID else { return }
                self.place(surface, expanded: expanded)
            }
            panel.contentView = host
            let surface = Surface(displayID: id.uint32Value, panel: panel, host: host, screen: screen)
            next.append(surface)
            place(surface, expanded: false)
            if preview == nil { panel.orderFrontRegardless() }
        }
        surfaces = next
        repositionAction()
        for removed in remaining.values { removed.panel.orderOut(nil) }
    }
    func layout(_ expanded: Bool) {
        if let surface = surfaces.first { place(surface, expanded: expanded) }
    }
    func place(_ surface: Surface, expanded: Bool) {
        let screen = surface.screen
        let g = PanelGeometry(screen: screen.frame, inset: screen.safeAreaInsets.top,
                              left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea,
                              menuHeight: NSStatusBar.system.thickness, expanded: expanded, sessionWings: model.showsSessionRail)
        surface.host.rootView = PanelView(model: model, expanded: expanded, gap: g.gap, barHeight: g.bar)
        surface.panel.setFrame(g.frame, display: true)
        model.panelExpanded(surfaces.contains { $0.host.rootView.expanded })
    }
}
umask(0o077)
let diagnosticFlags: Set<String> = ["--measure-mock", "--audition-sounds", "--check-brain-home", "--check-compact-support", "--check-first-run", "--check-graph", "--check-graph-files", "--check-auto-snap", "--check-serve", "--check-sessions", "--check-erase", "--check-paseo-status", "--check-paseo-link", "--check-freshness", "--check-workflow", "--check-preview", "--check-panel", "--check-window-keys", "--check-reopen", "--check-launch", "--render-preview", "--render-visuals"]
if !diagnosticFlags.isDisjoint(with: CommandLine.arguments),
   ["INOTCH_BRAIN", "INOTCH_SUPPORT"].contains(where: { ProcessInfo.processInfo.environment[$0]?.hasPrefix("/") != true }) {
    fputs("개발 검사에는 독립된 Brain 및 Support 절대경로가 필요합니다.\n", stderr)
    exit(64)
}
HoverHost.ignoresPointer = !diagnosticFlags.isDisjoint(with: CommandLine.arguments)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = Delegate()
app.delegate = delegate
app.run()

