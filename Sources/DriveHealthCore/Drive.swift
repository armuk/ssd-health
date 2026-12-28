import Foundation
import IOKit

/// Cumulative I/O counters that macOS keeps for a drive since it was attached.
public struct IOCounters: Equatable, Sendable {
    public let bytesRead: UInt64
    public let bytesWritten: UInt64
    public let reads: UInt64
    public let writes: UInt64
    /// The time taken by all operations added together.
    public let readNanoseconds: UInt64
    public let writeNanoseconds: UInt64

    public init(
        bytesRead: UInt64, bytesWritten: UInt64, reads: UInt64, writes: UInt64,
        readNanoseconds: UInt64 = 0, writeNanoseconds: UInt64 = 0
    ) {
        self.bytesRead = bytesRead
        self.bytesWritten = bytesWritten
        self.reads = reads
        self.writes = writes
        self.readNanoseconds = readNanoseconds
        self.writeNanoseconds = writeNanoseconds
    }
}

/// A physical block storage device that macOS can see.
public final class Drive {
    private let device: io_service_t
    /// The registry entry that offers NVMe SMART access, if there is one.
    private let smartService: io_service_t?

    /// Stays the same until the drive is unplugged.
    public let id: UInt64
    public let model: String
    /// For example "PCI-Express", "Apple Fabric" or "USB".
    public let interconnect: String
    /// "Internal" or "External".
    public let location: String
    public let bsdName: String?
    public let capacityBytes: UInt64?

    public var supportsNVMeSMART: Bool { smartService != nil }

    /// Takes ownership of `device`.
    private init(device: io_service_t) {
        self.device = device
        smartService = Self.findSMARTService(from: device)
        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(device, &id)
        self.id = id

        let deviceInfo = Self.property("Device Characteristics", of: device) as? [String: Any]
        let protocolInfo = Self.property("Protocol Characteristics", of: device) as? [String: Any]
        let name = (deviceInfo?["Product Name"] as? String)?.cleaned() ?? ""
        model = name.isEmpty ? "Unknown drive" : name
        interconnect = protocolInfo?["Physical Interconnect"] as? String ?? "Unknown"
        location = protocolInfo?["Physical Interconnect Location"] as? String ?? "Unknown"
        bsdName = Self.childProperty("BSD Name", of: device) as? String
        capacityBytes = (Self.childProperty("Size", of: device) as? NSNumber)?.uint64Value
    }

    deinit {
        IOObjectRelease(device)
        if let smartService { IOObjectRelease(smartService) }
    }

    public static func all() throws -> [Drive] {
        var iterator: io_iterator_t = 0
        let result = IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOBlockStorageDevice"), &iterator)
        guard result == kIOReturnSuccess else { throw IOKitError(code: result) }
        defer { IOObjectRelease(iterator) }

        var drives: [Drive] = []
        while case let device = IOIteratorNext(iterator), device != 0 {
            drives.append(Drive(device: device))
        }
        return drives
    }

    /// The counters of every drive, by drive id. Asks macOS only, so it never wakes a drive.
    public static func allCounters() throws -> [UInt64: IOCounters] {
        try all().reduce(into: [:]) { $0[$1.id] = $1.ioCounters() }
    }

    /// Opens a SMART connection for `body` only, which must not keep it. Returns nil when macOS offers
    /// no NVMe SMART access for this drive.
    public func withSMART<T>(_ body: (SMARTConnection) throws -> T) throws -> T? {
        guard let smartService else { return nil }
        let connection = try SMARTConnection(service: smartService)
        defer { connection.close() }
        return try body(connection)
    }

    public func ioCounters() -> IOCounters? {
        guard let stats = Self.childProperty("Statistics", of: device) as? [String: Any]
        else { return nil }
        func counter(_ key: String) -> UInt64? { (stats[key] as? NSNumber)?.uint64Value }
        guard let bytesRead = counter("Bytes (Read)"),
              let bytesWritten = counter("Bytes (Write)"),
              let reads = counter("Operations (Read)"),
              let writes = counter("Operations (Write)")
        else { return nil }
        return IOCounters(
            bytesRead: bytesRead, bytesWritten: bytesWritten, reads: reads, writes: writes,
            readNanoseconds: counter("Total Time (Read)") ?? 0,
            writeNanoseconds: counter("Total Time (Write)") ?? 0)
    }

    /// The names of the whole disk, its partitions and any APFS volumes inside them.
    func diskNames() -> Set<String> {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(
            device, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator
        ) == kIOReturnSuccess else { return [] }
        defer { IOObjectRelease(iterator) }

        var names: Set<String> = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            if let name = Self.property("BSD Name", of: entry) as? String { names.insert(name) }
        }
        return names
    }

    /// The Thunderbolt bus the drive is on. Apple silicon Macs have one PCI Express controller for each
    /// Thunderbolt bus, named "apciec" and the bus number.
    func thunderboltBus() -> Int? {
        var current = device
        IOObjectRetain(current)
        while true {
            var name = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(current, &name)
            let text = String(cString: name)
            var parent: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            if text.hasPrefix("apciec"), let bus = Int(text.dropFirst("apciec".count)) {
                if result == kIOReturnSuccess { IOObjectRelease(parent) }
                return bus
            }
            guard result == kIOReturnSuccess else { return nil }
            current = parent
        }
    }

    /// Reads a register that macOS publishes on the nearest PCI device above the drive.
    func pciRegister(_ name: String) -> UInt64? {
        let value = IORegistryEntrySearchCFProperty(
            device, kIOServicePlane, name as CFString, kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
        return (value as? NSNumber)?.uint64Value
    }

    /// The capability can sit on the block storage device or on one of its parents.
    private static func findSMARTService(from device: io_service_t) -> io_service_t? {
        var current = device
        IOObjectRetain(current)
        while true {
            if property("NVMe SMART Capable", of: current) as? Bool == true { return current }
            var parent: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            guard result == kIOReturnSuccess else { return nil }
            current = parent
        }
    }

    private static func property(_ key: String, of entry: io_registry_entry_t) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }

    /// Finds the first match at or below `entry`, which is the whole disk rather than a partition.
    private static func childProperty(_ key: String, of entry: io_registry_entry_t) -> Any? {
        IORegistryEntrySearchCFProperty(
            entry, kIOServicePlane, key as CFString, kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively))
    }
}
