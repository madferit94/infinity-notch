import Foundation
import CoreGraphics

/// Side of the square presentation window in logical screen points.
public struct SnapActionSize: Equatable {
    public static let range = 160...800
    public static let standard = Self(384)
    public static let fitScreen = Self(Self.range.upperBound, fitsScreen: true)
    public let fitsScreen: Bool
    public let points: Int
    public init(_ points: Int) { self.init(points, fitsScreen: false) }
    private init(_ points: Int, fitsScreen: Bool) {
        self.fitsScreen = fitsScreen
        self.points = max(Self.range.lowerBound, min(Self.range.upperBound, points))
    }
    public func frame(screen: CGRect, notch: CGRect) -> CGRect {
        let limit = min(screen.width, max(0, notch.minY-screen.minY))
        let side = fitsScreen ? limit : min(CGFloat(points), limit)
        let x = max(screen.minX, min(notch.midX-side/2,screen.maxX-side))
        return CGRect(x: x, y: notch.minY-side, width: side, height: side)
    }
    public static func load(from support: URL) throws -> Self {
        let file = support.appendingPathComponent("snap-size.json")
        do {
            let data = try Data(contentsOf: file)
            if (try? JSONDecoder().decode(String.self, from: data)) == "screen" { return .fitScreen }
            return try Self(JSONDecoder().decode(Int.self, from: data))
        }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return .standard }
    }
    public func save(to support: URL) throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let data = fitsScreen ? try JSONEncoder().encode("screen") : try JSONEncoder().encode(points)
        try AtomicFile.write(data, to: support.appendingPathComponent("snap-size.json"))
    }
}

/// How much of a snap is shown and heard. Kept beside the snap size, in the support folder.
public struct SnapPresentation: Codable, Equatable, Sendable {
    /// The sounds of arriving stones and of a snap.
    public var sounds: Bool
    /// A snap the app starts by itself (auto snap) also opens the snap scene. Off unless the person asks for it:
    /// ordinary work is not to be interrupted and no large window is to appear by itself (USER_BRIEF §6). The save
    /// still shows in the notch, where the stones change, and in the panel's status line.
    public var autoSnapScene: Bool

    public init(sounds: Bool = true, autoSnapScene: Bool = false) {
        self.sounds = sounds; self.autoSnapScene = autoSnapScene
    }
    /// A file written by another version may lack a key; a missing key means the default, not an unreadable file.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sounds = try values.decodeIfPresent(Bool.self, forKey: .sounds) ?? true
        autoSnapScene = try values.decodeIfPresent(Bool.self, forKey: .autoSnapScene) ?? false
    }

    /// Whether a snap opens the scene outside the panel. One the person started always does.
    public func showsScene(auto: Bool) -> Bool { !auto || autoSnapScene }

    public static func load(from support: URL) throws -> Self {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: support.appendingPathComponent("snap-presentation.json"))) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return Self() }
    }
    public func save(to support: URL) throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AtomicFile.write(encoder.encode(self), to: support.appendingPathComponent("snap-presentation.json"))
    }
}
