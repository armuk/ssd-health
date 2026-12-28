import Foundation
import SQLite3

/// A thin wrapper around one SQLite connection. Values are always bound, never put into the SQL text.
final class Database {
    struct Failure: LocalizedError, CustomStringConvertible {
        let description: String
        var errorDescription: String? { description }
    }

    enum Value {
        case integer(Int64), real(Double), text(String), null

        static func optional(_ value: Double?) -> Value { value.map(Value.real) ?? .null }
        static func date(_ value: Date) -> Value { .integer(Int64(value.timeIntervalSince1970)) }
    }

    /// The current row of a query. Don't keep it.
    struct Row {
        fileprivate let statement: OpaquePointer

        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func real(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func optionalReal(_ column: Int32) -> Double? { isNull(column) ? nil : real(column) }
        func date(_ column: Int32) -> Date { Date(timeIntervalSince1970: real(column)) }
        /// Empty when the value is NULL.
        func text(_ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }
    }

    private let handle: OpaquePointer

    init(path: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw Failure(description: "Could not open the history file")
        }
        self.handle = handle
    }

    deinit { sqlite3_close(handle) }

    /// Runs one or more statements that take no values.
    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw lastError() }
    }

    func run(_ sql: String, _ values: [Value] = []) throws {
        try query(sql, values) { _ in }
    }

    func query(_ sql: String, _ values: [Value] = [], _ body: (Row) -> Void) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared
        else { throw lastError() }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() { bind(value, at: Int32(index + 1), in: statement) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: body(Row(statement: statement))
            case SQLITE_DONE: return
            default: throw lastError()
            }
        }
    }

    /// The first value of the first row. Zero when there is none.
    func integer(_ sql: String, _ values: [Value] = []) throws -> Int64 {
        var result: Int64 = 0
        try query(sql, values) { result = $0.integer(0) }
        return result
    }

    /// Keeps all of the changes that `body` makes, or none of them if it fails.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func bind(_ value: Value, at index: Int32, in statement: OpaquePointer) {
        switch value {
        case .integer(let number): sqlite3_bind_int64(statement, index, number)
        case .real(let number): sqlite3_bind_double(statement, index, number)
        case .null: sqlite3_bind_null(statement, index)
        case .text(let text):
            // SQLITE_TRANSIENT, which makes SQLite copy the text.
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, index, text, -1, transient)
        }
    }

    private func lastError() -> Failure { Failure(description: String(cString: sqlite3_errmsg(handle))) }
}
