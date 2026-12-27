import CNVMeSMART
import Foundation
import IOKit

public struct IOKitError: LocalizedError, CustomStringConvertible {
    public let code: IOReturn

    /// For people.
    public var errorDescription: String? {
        switch code {
        case kIOReturnNoResources, kIOReturnBusy, kIOReturnExclusiveAccess:
            "Another program is using the drive. The app will try again shortly."
        case kIOReturnNoDevice, kIOReturnNotAttached, kIOReturnOffline: "The drive was disconnected."
        case kIOReturnNotResponding, kIOReturnTimeout: "The drive didn't respond."
        case kIOReturnNotPermitted, kIOReturnNotPrivileged: "macOS didn't allow it."
        case kIOReturnUnsupported: "macOS doesn't support this for the drive."
        default: "macOS reported a problem with the drive (error \(hexCode))."
        }
    }

    /// For logs and developers.
    public var description: String {
        let message = mach_error_string(code).map { String(cString: $0) } ?? "unknown error"
        return "\(message) (\(hexCode))"
    }

    private var hexCode: String { "0x" + String(UInt32(bitPattern: code), radix: 16) }
}

/// An open, read-only SMART connection to one NVMe drive. macOS allows one per drive at a time, across
/// all programs, so these are only handed out for the length of `Drive.withSMART`.
public final class SMARTConnection {
    private let handle: OpaquePointer

    init(service: io_service_t) throws {
        var handle: OpaquePointer?
        var result = NVMeSMARTOpen(service, &handle)
        // This error means that someone else has the drive open. Reads are short, so wait for it.
        for _ in 0..<40 where result == kIOReturnNoResources {
            Thread.sleep(forTimeInterval: 0.05)
            result = NVMeSMARTOpen(service, &handle)
        }
        guard result == kIOReturnSuccess, let handle else { throw IOKitError(code: result) }
        self.handle = handle
    }

    func close() { NVMeSMARTClose(handle) }

    public func healthBytes() throws -> [UInt8] {
        try read(HealthLog.size) { NVMeSMARTReadHealth(handle, $0) }
    }

    public func controllerBytes() throws -> [UInt8] {
        try read(ControllerInfo.size) { NVMeSMARTIdentify(handle, 0, $0) }
    }

    /// `length` must be a non-zero multiple of 4.
    public func logPage(_ page: UInt8, length: Int) throws -> [UInt8] {
        try read(length) { NVMeSMARTReadLog(handle, page, $0, UInt32(length)) }
    }

    private func read(
        _ length: Int, _ body: (UnsafeMutablePointer<UInt8>) -> IOReturn
    ) throws -> [UInt8] {
        // Never hand the driver less than a page, in case it copies back more than was asked for.
        var buffer = [UInt8](repeating: 0, count: max(length, 4096))
        let result = buffer.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
        guard result == kIOReturnSuccess else { throw IOKitError(code: result) }
        return Array(buffer.prefix(length))
    }
}
