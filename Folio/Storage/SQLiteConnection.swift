import Foundation
import SQLite3

struct SQLiteError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum SQLiteValue {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

protocol SQLiteBindable {
    var sqliteValue: SQLiteValue { get }
}

extension String: SQLiteBindable { var sqliteValue: SQLiteValue { .text(self) } }
extension Int: SQLiteBindable { var sqliteValue: SQLiteValue { .integer(Int64(self)) } }
extension Bool: SQLiteBindable { var sqliteValue: SQLiteValue { .integer(self ? 1 : 0) } }
extension Double: SQLiteBindable { var sqliteValue: SQLiteValue { .real(self) } }
extension Data: SQLiteBindable { var sqliteValue: SQLiteValue { .blob(self) } }
extension Date: SQLiteBindable { var sqliteValue: SQLiteValue { .real(timeIntervalSince1970) } }
extension Optional: SQLiteBindable where Wrapped: SQLiteBindable {
    var sqliteValue: SQLiteValue { self?.sqliteValue ?? .null }
}

/// Column access for the row a statement is currently positioned on.
struct SQLiteRow {
    fileprivate let statement: OpaquePointer

    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func bool(_ column: Int32) -> Bool { int(column) != 0 }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func date(_ column: Int32) -> Date { Date(timeIntervalSince1970: double(column)) }
    func string(_ column: Int32) -> String { optionalString(column) ?? "" }

    func optionalString(_ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(statement, column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    func data(_ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
}

/// Minimal wrapper over the system SQLite library.
final class SQLiteConnection {
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(url.path(percentEncoded: false), &handle, flags, nil) == SQLITE_OK else {
            let message = lastErrorMessage
            sqlite3_close_v2(handle)
            handle = nil
            throw SQLiteError(message: message)
        }
        sqlite3_busy_timeout(handle, 5000)
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    private var lastErrorMessage: String {
        guard let handle else { return "Could not open the database." }
        return String(cString: sqlite3_errmsg(handle))
    }

    var changedRowCount: Int { Int(sqlite3_changes64(handle)) }

    /// Runs one or more statements that take no bindings.
    func executeScript(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw SQLiteError(message: lastErrorMessage)
        }
    }

    func execute(_ sql: String, _ bindings: [any SQLiteBindable] = []) throws {
        try withStatement(sql, bindings) { statement in
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW { status = sqlite3_step(statement) }
            guard status == SQLITE_DONE else { throw SQLiteError(message: lastErrorMessage) }
        }
    }

    func query<Element>(
        _ sql: String,
        _ bindings: [any SQLiteBindable] = [],
        _ transform: (SQLiteRow) throws -> Element
    ) throws -> [Element] {
        try withStatement(sql, bindings) { statement in
            var elements: [Element] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: elements.append(try transform(SQLiteRow(statement: statement)))
                case SQLITE_DONE: return elements
                default: throw SQLiteError(message: lastErrorMessage)
                }
            }
        }
    }

    func transaction<Result>(_ work: () throws -> Result) throws -> Result {
        try executeScript("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try executeScript("COMMIT")
            return result
        } catch {
            try? executeScript("ROLLBACK")
            throw error
        }
    }

    private func withStatement<Result>(
        _ sql: String,
        _ bindings: [any SQLiteBindable],
        _ body: (OpaquePointer) throws -> Result
    ) throws -> Result {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteError(message: lastErrorMessage)
        }
        defer { sqlite3_finalize(statement) }

        for (offset, binding) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32
            switch binding.sqliteValue {
            case .null:
                status = sqlite3_bind_null(statement, index)
            case .integer(let value):
                status = sqlite3_bind_int64(statement, index, value)
            case .real(let value):
                status = sqlite3_bind_double(statement, index, value)
            case .text(let value):
                status = sqlite3_bind_text(statement, index, value, Int32(value.utf8.count), Self.transient)
            case .blob(let value):
                status = value.withUnsafeBytes {
                    sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(value.count), Self.transient)
                }
            }
            guard status == SQLITE_OK else { throw SQLiteError(message: lastErrorMessage) }
        }
        return try body(statement)
    }
}
