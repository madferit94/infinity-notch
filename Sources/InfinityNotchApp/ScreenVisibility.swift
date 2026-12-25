import AppKit
import CoreGraphics

/// Whether anyone can see the screen. While it is locked or asleep the app still saves, but shows and plays nothing:
/// a snap window opened on a locked screen stayed up, and stone and snap sounds would play to an empty room.
enum ScreenVisibility {
    /// Set by a development check to play "the user is away" without locking the Mac. Nil in the app.
    nonisolated(unsafe) static var simulated: Bool?

    static var isHidden: Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return true }
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if session["CGSSessionScreenIsLocked"] as? Bool == true { return true }
        return session["kCGSSessionOnConsoleKey"] as? Bool == false      // another user has the console
    }
}

extension Delegate {
    /// Called once a second with the poll. Development checks ignore the real screen state so that they behave the
    /// same whether or not the Mac is being watched.
    func refreshScreenVisibility() {
        let hidden = ScreenVisibility.simulated ?? (!HoverHost.ignoresPointer && ScreenVisibility.isHidden)
        guard hidden != screenHidden else { return }
        screenHidden = hidden
        model.screenHidden = hidden
        if hidden {
            closeAction(restore: false)
        } else {
            // The notch geometry AppKit reports while the screen is locked is not the real one (an app started
            // under the lock screen placed its panel too low). Lay everything out again once the screen is back.
            rebuildSurfaces()
            repositionAction()
            // Saves made while nobody was watching showed nothing; say now that they happened.
            model.reportSnapsWhileAway()
        }
    }
}
