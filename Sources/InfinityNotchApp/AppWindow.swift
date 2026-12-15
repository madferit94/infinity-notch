import AppKit

/// The app has no menu bar (accessory), so the usual Window menu shortcuts are handled here.
/// Key codes, not characters: with a Korean input source ⌘W arrives as "ㅈ".
final class AppWindow: NSWindow {
    static let closeKey: UInt16 = 13     // kVK_ANSI_W
    static let minimizeKey: UInt16 = 46  // kVK_ANSI_M

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command {
            switch event.keyCode {
            case Self.closeKey: performClose(nil); return true
            case Self.minimizeKey: performMiniaturize(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Opening a minimized window brings it back instead of leaving it in the Dock.
    func bringForward() {
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
