import Foundation

public enum PanelDisplayMode: String, Codable, CaseIterable {
    case builtIn, primary, all

    public var title: String {
        switch self {
        case .builtIn: return "내장 우선"
        case .primary: return "주 화면"
        case .all: return "모든 화면"
        }
    }

    public static func load(from support: URL) throws -> Self {
        let url = support.appendingPathComponent("display.json")
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .builtIn
        }
    }

    public func save(to support: URL) throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try AtomicFile.write(try JSONEncoder().encode(self), to: support.appendingPathComponent("display.json"))
    }
}
