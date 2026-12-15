import AppKit
import InfinityCore

extension Delegate {
    /// ⌘W / ⌘M on the second brain and graph windows, and "목록에서 삭제" on a session row (development examples).
    /// Key events go through NSApp.sendEvent, the same route a real key press takes inside the app.
    func checkWindowKeys() {
        afterStorage { [self] in
            guard model.ready, model.cards.isEmpty else { fputs("windowKeys: start ready=\(model.ready) cards=\(model.cards.count)\n", stderr); exit(1) }
            model.example()
            afterStorage { [self] in
                guard let card = model.cards.first else { fputs("windowKeys: no example\n", stderr); exit(1) }
                Task { @MainActor in
                    @MainActor func settle() async { try? await Task.sleep(for: .milliseconds(700)) }
                    @MainActor func press(_ code: UInt16, _ text: String, in window: NSWindow) {
                        // Korean input source: the character is Hangul, the key code is still W or M.
                        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { exit(1) }
                        if NSApp.keyWindow === window { NSApp.sendEvent(event); print("route=sendEvent") }
                        else { _ = window.performKeyEquivalent(with: event); print("route=window(notKey)") }
                    }
                    @MainActor func cycle(_ name: String, _ window: @MainActor () -> NSWindow?, reopen: @MainActor () -> Void) async {
                        guard let w = window() else { fputs("windowKeys: \(name) missing\n", stderr); exit(1) }
                        press(AppWindow.minimizeKey, "ㅡ", in: w)
                        await settle()
                        guard w.isMiniaturized else { fputs("windowKeys: \(name) not minimized\n", stderr); exit(1) }
                        reopen()
                        await settle()
                        guard !w.isMiniaturized, w.isVisible else { fputs("windowKeys: \(name) not restored\n", stderr); exit(1) }
                        press(AppWindow.closeKey, "ㅈ", in: w)
                        await settle()
                        guard !w.isVisible else { fputs("windowKeys: \(name) not closed\n", stderr); exit(1) }
                        print("windowKeys \(name)=minimize,restore,close")
                    }
                    model.openBrainHome()
                    await settle()
                    await cycle("home", { model.homeWindow }, reopen: { model.openBrainHome() })
                    model.selection = card.id
                    model.openGraph()
                    for _ in 0..<40 where model.graphWindow?.window.isVisible != true { try? await Task.sleep(for: .milliseconds(100)) }
                    await cycle("graph", { model.graphWindow?.window }, reopen: { model.graphWindow?.window.bringForward() })
                    model.hideSession(card)
                    for _ in 0..<40 where !model.cards.isEmpty || model.busy { try? await Task.sleep(for: .milliseconds(100)) }
                    guard model.cards.isEmpty, model.message.hasPrefix("목록에서 삭제") else {
                        fputs("windowKeys: hide failed cards=\(model.cards.count) message=\(model.message)\n", stderr); exit(1)
                    }
                    print("hiddenRow=true message=\(model.message)")
                    exit(0)
                }
            }
        }
    }
}
