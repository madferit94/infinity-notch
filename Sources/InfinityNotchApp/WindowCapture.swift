import AppKit
import InfinityCore

/// Capture only our own window. AppKit's bitmap cache omits the Metal drawable,
/// so composite that viewport's native snapshot at its actual view coordinates.
func captureAppWindow(_ window: NSWindow, name: String) throws {
    guard window.isVisible, !window.isKeyWindow, let host = window.contentView else { throw CocoaError(.coderInvalidValue) }
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.coderInvalidValue) }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    guard let base = bitmap.cgImage, let ctx = CGContext(data: nil,width: base.width,height: base.height,bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.coderInvalidValue) }
    ctx.scaleBy(x: CGFloat(base.width)/host.bounds.width, y: CGFloat(base.height)/host.bounds.height)
    ctx.draw(base,in: CGRect(origin: .zero,size: host.bounds.size))
    func drawMetal(_ view: NSView) {
        if let scene = view as? GauntletViewport, !scene.isHiddenOrHasHiddenAncestor {

            var rect = scene.convert(scene.bounds,to: host)
            if host.isFlipped { rect.origin.y = host.bounds.height-rect.maxY }
            if let cg = scene.captureDrawable() { ctx.draw(cg,in: rect) }
        } else { for sub in view.subviews { drawMetal(sub) } }
    }
    drawMetal(host)
    guard let cg = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: cg).representation(using: .png,properties: [:])
    else { throw CocoaError(.coderInvalidValue) }
    try png.write(to: RuntimePaths().support.deletingLastPathComponent().appendingPathComponent(name), options: .withoutOverwriting)
}

// A SwiftUI accessibility tree may be lazy until a client asks for this process's windows.
private let ownWindowAccessibility: AXError = {
    var windows: CFTypeRef?
    return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows)
}()

extension NSWindow {
    func diagnosticControl(_ id: String, trace: Bool = false) -> NSObject? {
        _ = ownWindowAccessibility
        var pending: [NSObject] = [self]
        if let contentView { pending.append(contentView) }
        let seen = NSHashTable<NSObject>(options: [.objectPointerPersonality, .strongMemory])
        var identifiers: [String] = []
        while let node = pending.popLast() {
            guard !seen.contains(node) else { continue }
            seen.add(node)
            func attribute(_ name: String) -> Any? {
                let selector = NSSelectorFromString(name)
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            if let identifier = attribute("accessibilityIdentifier") as? String {
                if identifier == id { return node }
                if trace { identifiers.append(identifier) }
            }
            if let children = attribute("accessibilityChildren") as? [NSObject] { pending += children }
            if let view = node as? NSView { pending += view.subviews }
        }
        if trace { print("windowControls=\(seen.count) ids=\(identifiers) ownAX=\(ownWindowAccessibility.rawValue)") }
        return nil
    }
}
