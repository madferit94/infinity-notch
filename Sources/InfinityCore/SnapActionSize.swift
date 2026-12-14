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
