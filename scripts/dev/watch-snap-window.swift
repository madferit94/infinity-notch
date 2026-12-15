import Foundation
import CoreGraphics
// Development aid: watches an app process (pid, seconds) and captures its snap action window from OUTSIDE with
// screencapture -l. In-app captures read the Metal drawable back and cannot tell whether it reached the screen.
// Build: swiftc -O scripts/dev/watch-snap-window.swift -o /tmp/watch-snap ; needs Screen Recording permission.
let pid = Int32(CommandLine.arguments[1])!
let deadline = Date().addingTimeInterval(Double(CommandLine.arguments[2])!)
var last = ""
var seenAction = false
var goneSince: Date?
var index = 0
func stamp() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f.string(from: Date()) }
while Date() < deadline {
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    var rows: [String] = []
    var action: Int?
    for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid {
        let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
        let id = w[kCGWindowNumber as String] as? Int ?? 0
        let layer = w[kCGWindowLayer as String] as? Int ?? 0
        let alpha = w[kCGWindowAlpha as String] as? Double ?? 0
        let (x, y, wd, h) = (Int(b["X"] ?? 0), Int(b["Y"] ?? 0), Int(b["Width"] ?? 0), Int(b["Height"] ?? 0))
        rows.append("id=\(id) layer=\(layer) alpha=\(String(format: "%.2f", alpha)) \(wd)x\(h)@\(x),\(y)")
        if wd >= 160 && wd == h && layer > 25 { action = id }
    }
    let now = rows.sorted().joined(separator: " | ")
    if now != last { print(stamp(), now); fflush(stdout); last = now }
    if let action {
        seenAction = true; goneSince = nil
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", String(action), String(format: "shots/%04d.png", index)]
        try? p.run(); p.waitUntilExit(); index += 1
    } else {
        if seenAction {
            if goneSince == nil { goneSince = Date() }
            if Date().timeIntervalSince(goneSince!) > 4 { print(stamp(), "actionEnded shots=\(index)"); exit(0) }
        }
        usleep(80_000)
    }
}
print(stamp(), "timeout seenAction=\(seenAction)")
