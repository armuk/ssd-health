import Foundation

extension [UInt8] {
    /// Little-endian unsigned integer. Values wider than 64 bits saturate at `UInt64.max`.
    func littleEndian(at offset: Int, bytes count: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<count {
            let byte = UInt64(self[offset + i])
            if i < 8 {
                value |= byte << (8 * UInt64(i))
            } else if byte != 0 {
                return .max
            }
        }
        return value
    }

    func ascii(at offset: Int, bytes count: Int) -> String {
        String(decoding: self[offset..<offset + count], as: UTF8.self)
            .cleaned()
    }
}

/// The NVMe SMART / Health Information log.
public struct HealthLog: Equatable, Sendable {
    public static let size = 512

    public struct CriticalWarning: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let spareLow = CriticalWarning(rawValue: 1 << 0)
        public static let temperature = CriticalWarning(rawValue: 1 << 1)
        public static let reliabilityDegraded = CriticalWarning(rawValue: 1 << 2)
        public static let readOnly = CriticalWarning(rawValue: 1 << 3)
        public static let backupFailed = CriticalWarning(rawValue: 1 << 4)
    }

    public let criticalWarning: CriticalWarning
    public let temperatureCelsius: Int
    public let availableSparePercent: Int
    public let availableSpareThresholdPercent: Int
    /// Estimated endurance used. May exceed 100.
    public let percentageUsed: Int
    public let dataUnitsRead: UInt64
    public let dataUnitsWritten: UInt64
    public let hostReadCommands: UInt64
    public let hostWriteCommands: UInt64
    public let controllerBusyMinutes: UInt64
    public let powerCycles: UInt64
    public let powerOnHours: UInt64
    public let unsafeShutdowns: UInt64
    public let mediaErrors: UInt64
    public let errorLogEntries: UInt64
    public let warningTemperatureMinutes: UInt64
    public let criticalTemperatureMinutes: UInt64
    /// How often, and for how long, the drive slowed itself down to cool off. Drives without the
    /// counters leave them at zero.
    public let heatSlowdowns: UInt64
    public let heatSlowdownSeconds: UInt64
    /// Extra temperature sensors by number (1 to 8). Sensors the drive lacks are absent.
    public let sensorsCelsius: [Int: Int]

    public init?(_ bytes: [UInt8]) {
        guard bytes.count >= Self.size else { return nil }
        let kelvin = Int(bytes.littleEndian(at: 1, bytes: 2))
        // A drive always reports a temperature, so zero means the buffer was never filled.
        guard kelvin != 0 else { return nil }

        criticalWarning = CriticalWarning(rawValue: bytes[0])
        temperatureCelsius = kelvin - 273
        availableSparePercent = Int(bytes[3])
        availableSpareThresholdPercent = Int(bytes[4])
        percentageUsed = Int(bytes[5])
        dataUnitsRead = bytes.littleEndian(at: 32, bytes: 16)
        dataUnitsWritten = bytes.littleEndian(at: 48, bytes: 16)
        hostReadCommands = bytes.littleEndian(at: 64, bytes: 16)
        hostWriteCommands = bytes.littleEndian(at: 80, bytes: 16)
        controllerBusyMinutes = bytes.littleEndian(at: 96, bytes: 16)
        powerCycles = bytes.littleEndian(at: 112, bytes: 16)
        powerOnHours = bytes.littleEndian(at: 128, bytes: 16)
        unsafeShutdowns = bytes.littleEndian(at: 144, bytes: 16)
        mediaErrors = bytes.littleEndian(at: 160, bytes: 16)
        errorLogEntries = bytes.littleEndian(at: 176, bytes: 16)
        warningTemperatureMinutes = bytes.littleEndian(at: 192, bytes: 4)
        criticalTemperatureMinutes = bytes.littleEndian(at: 196, bytes: 4)
        // Two levels of slowing down, each with its own counters.
        heatSlowdowns = bytes.littleEndian(at: 216, bytes: 4) + bytes.littleEndian(at: 220, bytes: 4)
        heatSlowdownSeconds = bytes.littleEndian(at: 224, bytes: 4) + bytes.littleEndian(at: 228, bytes: 4)

        var sensors: [Int: Int] = [:]
        for i in 0..<8 {
            let sensorKelvin = Int(bytes.littleEndian(at: 200 + 2 * i, bytes: 2))
            if sensorKelvin != 0 { sensors[i + 1] = sensorKelvin - 273 }
        }
        sensorsCelsius = sensors
    }

    public var lifeRemainingPercent: Int { max(0, 100 - percentageUsed) }

    /// One data unit is 1000 blocks of 512 bytes.
    public var bytesRead: Double { Double(dataUnitsRead) * 512_000 }
    public var bytesWritten: Double { Double(dataUnitsWritten) * 512_000 }
}

/// The parts of the NVMe Identify Controller structure that the app shows.
public struct ControllerInfo: Equatable, Sendable {
    public static let size = 4096

    public let pciVendorID: UInt16
    public let serialNumber: String
    public let model: String
    public let firmware: String
    /// Nil for drives that predate the version field.
    public let nvmeVersion: String?
    /// Whether the drive offers the standard NVMe self-test. Nil when the drive left both its NVMe
    /// version and its whole list of optional commands blank, so a missing flag proves nothing.
    public let supportsSelfTest: Bool?
    /// The raw Optional Admin Command Support field.
    public let optionalAdminCommands: UInt16
    public let supportsTrim: Bool
    /// How many entries the error log can hold.
    public let errorLogCapacity: Int
    /// Whether the drive says it can slow itself down at temperatures that the computer sets.
    public let supportsHeatManagement: Bool
    public let warningTemperatureCelsius: Int?
    public let criticalTemperatureCelsius: Int?
    /// Nil when the drive does not report it.
    public let totalCapacityBytes: UInt64?

    public init?(_ bytes: [UInt8]) {
        guard bytes.count >= Self.size else { return nil }
        model = bytes.ascii(at: 24, bytes: 40)
        guard !model.isEmpty else { return nil }

        pciVendorID = UInt16(bytes.littleEndian(at: 0, bytes: 2))
        serialNumber = bytes.ascii(at: 4, bytes: 20)
        firmware = bytes.ascii(at: 64, bytes: 8)
        let version = bytes.littleEndian(at: 80, bytes: 4)
        nvmeVersion = version == 0
            ? nil : "\(version >> 16).\((version >> 8) & 0xFF).\(version & 0xFF)"
        optionalAdminCommands = UInt16(bytes.littleEndian(at: 256, bytes: 2))
        supportsSelfTest = optionalAdminCommands & (1 << 4) != 0 
            ? true : (version == 0 && optionalAdminCommands == 0 ? nil : false)
        errorLogCapacity = Int(bytes[262]) + 1
        supportsTrim = bytes.littleEndian(at: 520, bytes: 2) & (1 << 2) != 0

        supportsHeatManagement = bytes[322] & 1 != 0
        func celsius(_ offset: Int) -> Int? {
            let kelvin = Int(bytes.littleEndian(at: offset, bytes: 2))
            return kelvin == 0 ? nil : kelvin - 273
        }
        warningTemperatureCelsius = celsius(266)
        criticalTemperatureCelsius = celsius(268)
        let capacity = bytes.littleEndian(at: 280, bytes: 16)
        totalCapacityBytes = capacity == 0 ? nil : capacity
    }
}
