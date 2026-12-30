import Foundation
import SQLite3
import CryptoKit

public enum Hashing {
    private static let hex = Array("0123456789abcdef".utf8)
    public static func sha256Hex(_ data: Data) -> String {
        var text = [UInt8]()
        text.reserveCapacity(64)
        for byte in SHA256.hash(data: data) {
            text.append(hex[Int(byte >> 4)])
            text.append(hex[Int(byte & 15)])
        }
        return String(decoding: text, as: UTF8.self)
    }
    public static func sha256Hex(_ s: String) -> String { sha256Hex(Data(s.utf8)) }
}

public struct SQLiteError: Error, CustomStringConvertible {
    public let code: Int32
    public let message: String
    public var description: String { "SQLite(\(code)): \(message)" }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLValue: Equatable {
    case int(Int64), text(String), null
}

/// Minimal single-connection SQLite wrapper (system libsqlite3, DECISIONS D06).
public final class SQLiteDB {
    private var handle: OpaquePointer?
    public let path: String

    public init(path: String, readOnly: Bool = false) throws {
        self.path = path
        var h: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let rc = sqlite3_open_v2(path, &h, flags | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let h else {
            let msg = h.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(h)
            throw SQLiteError(code: rc, message: msg)
        }
        handle = h
        sqlite3_busy_timeout(h, 3000)
        if !readOnly { try exec("PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON; PRAGMA synchronous = FULL;") }
    }

    deinit { sqlite3_close_v2(handle) }

    public func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw SQLiteError(code: rc, message: msg)
        }
    }

    @discardableResult
    public func run(_ sql: String, _ args: [SQLValue] = []) throws -> Int {
        let st = try prepare(sql, args)
        defer { sqlite3_finalize(st) }
        let rc = sqlite3_step(st)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw lastError(rc) }
        return Int(sqlite3_changes(handle))
    }

    public func query(_ sql: String, _ args: [SQLValue] = []) throws -> [[String: SQLValue]] {
        var rows: [[String: SQLValue]] = []
        try forEachRow(sql, args) { rows.append($0) }
        return rows
    }

    /// 대량 조회에서 변환이 끝난 행은 바로 놓는다. 열 이름은 쿼리당 한 번만 읽는다.
    func forEachRow(_ sql: String, _ args: [SQLValue] = [], _ visit: ([String: SQLValue]) throws -> Void) throws {
        let st = try prepare(sql, args)
        defer { sqlite3_finalize(st) }
        let columns = (0..<sqlite3_column_count(st)).map { String(cString: sqlite3_column_name(st, $0)) }
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw lastError(rc) }
            var row = Dictionary<String, SQLValue>(minimumCapacity: columns.count)
            for (offset, name) in columns.enumerated() {
                let i = Int32(offset)
                switch sqlite3_column_type(st, i) {
                case SQLITE_INTEGER: row[name] = .int(sqlite3_column_int64(st, i))
                case SQLITE_NULL: row[name] = .null
                default: row[name] = .text(String(cString: sqlite3_column_text(st, i)))
                }
            }
            try visit(row)
        }
    }

    /// Runs `body` inside BEGIN IMMEDIATE … COMMIT; rolls back on any thrown error.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let r = try body()
            try exec("COMMIT")
            return r
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String, _ args: [SQLValue]) throws -> OpaquePointer? {
        var st: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &st, nil)
        guard rc == SQLITE_OK else { throw lastError(rc) }
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case .int(let v): sqlite3_bind_int64(st, idx, v)
            case .text(let s): sqlite3_bind_text(st, idx, s, -1, SQLITE_TRANSIENT)
            case .null: sqlite3_bind_null(st, idx)
            }
        }
        return st
    }

    private func lastError(_ rc: Int32) -> SQLiteError {
        SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(handle)))
    }
}

public extension Dictionary where Key == String, Value == SQLValue {
    func str(_ k: String) -> String? { if case .text(let s)? = self[k] { return s }; return nil }
    func int(_ k: String) -> Int64? { if case .int(let v)? = self[k] { return v }; return nil }
}

public extension SQLValue {
    static func opt(_ s: String?) -> SQLValue { s.map { .text($0) } ?? .null }
}
