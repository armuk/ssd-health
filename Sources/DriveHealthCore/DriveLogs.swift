import Foundation

public struct SelfTestResult: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case short, extended, other }
    public enum Outcome: Equatable, Sendable { case passed, stopped, failed }

    public let kind: Kind
    public let outcome: Outcome
    /// The drive's power-on hours when the test finished.
    public let powerOnHours: UInt64
}

public struct SelfTestLog: Equatable, Sendable {
    public static let size = 564

    /// How far a running test has got. Nil when none is running.
    public let runningPercent: Int?
    /// Newest first.
    public let results: [SelfTestResult]

    init(runningPercent: Int?, results: [SelfTestResult]) {
        self.runningPercent = runningPercent
        self.results = results
    }

    init?(_ bytes: [UInt8]) {
        guard bytes.count >= Self.size else { return nil }
        runningPercent = bytes[0] & 0xF == 0 ? nil : Int(bytes[1] & 0x7F)
        results = (0..<20).compactMap { index in
            let start = 4 + 28 * index
            let code = bytes[start] >> 4
            // Code 0 is not a valid test, and result 15 marks an unused entry.
            guard code != 0, bytes[start] & 0xF != 0xF else { return nil }
            let outcome: SelfTestResult.Outcome = switch bytes[start] & 0xF {
            case 0: .passed
            case 5, 6, 7: .failed
            default: .stopped
            }
            return SelfTestResult(
                kind: code == 1 ? .short : code == 2 ? .extended : .other, outcome: outcome,
                powerOnHours: bytes.littleEndian(at: start + 4, bytes: 8))
        }
    }
}

public struct ErrorLogEntry: Equatable, Identifiable, Sendable {
    static let size = 64

    /// Counts up over the life of the drive.
    public let id: UInt64
    public let statusType: UInt8
    public let statusCode: UInt8

    init?(_ bytes: [UInt8]) {
        guard bytes.count >= Self.size else { return nil }
        id = bytes.littleEndian(at: 0, bytes: 8)
        // Zero marks an unused entry.
        guard id != 0 else { return nil }
        let status = bytes.littleEndian(at: 12, bytes: 2) >> 1
        statusCode = UInt8(status & 0xFF)
        statusType = UInt8((status >> 8) & 0x7)
    }

    public var message: String {
        switch (statusType, statusCode) {
        case (0, 0x01): "The drive was sent a command it doesn't know"
        case (0, 0x02): "The drive was sent a command with an invalid value"
        case (0, 0x06): "Internal error"
        case (2, 0x80): "Data could not be written"
        case (2, 0x81): "Data could not be read"
        case (2, 0x82), (2, 0x83), (2, 0x84): "Data failed its integrity check"
        default: String(format: "Error type %d, code 0x%02x", statusType, statusCode)
        }
    }
}

/// The logs a drive keeps about itself.
public struct DriveLogs: Equatable, Sendable {
    /// Nil when the log can't be read.
    public let selfTests: SelfTestLog?
    /// Newest first. Nil when the log can't be read.
    public let errors: [ErrorLogEntry]?

    init(selfTests: SelfTestLog?, errors: [ErrorLogEntry]?) {
        self.selfTests = selfTests
        self.errors = errors
    }

    /// Nil when the drive is gone or gives no access. This blocks, so call it off the main thread.
    public static func read(drive id: UInt64) throws -> DriveLogs? {
        guard let drive = try Drive.all().first(where: { $0.id == id }) else { return nil }
        return try drive.withSMART { connection in
            let controller = ControllerInfo(try connection.controllerBytes())
            let entries = min(controller?.errorLogCapacity ?? 1, 64)
            let errors = try? connection.logPage(0x01, length: entries * ErrorLogEntry.size)
            // Asking a drive for a log it doesn't have would add to its error log.
            let tests = controller?.supportsSelfTest == true
                ? try? connection.logPage(0x06, length: SelfTestLog.size) : nil
            return DriveLogs(
                selfTests: tests.flatMap(SelfTestLog.init), errors: errors.map(parseErrors))
        }
    }

    static func parseErrors(_ bytes: [UInt8]) -> [ErrorLogEntry] {
        stride(from: 0, to: bytes.count - ErrorLogEntry.size + 1, by: ErrorLogEntry.size)
            .compactMap { ErrorLogEntry(Array(bytes[$0..<$0 + ErrorLogEntry.size])) }
            .sorted { $0.id > $1.id }
    }
}
