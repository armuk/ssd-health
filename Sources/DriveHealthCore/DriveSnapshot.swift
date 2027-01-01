import Foundation

public struct Volume: Equatable, Identifiable, Sendable {
    /// The disk name, such as "disk5s1".
    public let id: String
    public let name: String
    public let fileSystem: String
    public let totalBytes: Int64
    public let freeBytes: Int64
    /// Where it is mounted.
    public let path: String
    /// Stays the same when the volume is mounted again.
    public let uuid: String?
    /// The APFS container it shares its space with, such as "disk5".
    public let container: String?
    public let isReadOnly: Bool

    public init(
        id: String, name: String, fileSystem: String, totalBytes: Int64, freeBytes: Int64,
        path: String = "", uuid: String? = nil, container: String? = nil, isReadOnly: Bool = false
    ) {
        self.id = id
        self.name = name
        self.fileSystem = fileSystem
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.path = path
        self.uuid = uuid
        self.container = container
        self.isReadOnly = isReadOnly
    }

    static func mounted() -> [Volume] {
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedNameKey, .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeUUIDStringKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes) ?? []
        return urls.compactMap { url in
            var info = statfs()
            guard statfs(url.path, &info) == 0,
                  let values = try? url.resourceValues(forKeys: keys),
                  let total = values.volumeTotalCapacity
            else { return nil }
            func text<T>(_ field: T) -> String {
                withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            }
            let device = text(info.f_mntfromname)
            guard device.hasPrefix("/dev/") else { return nil }
            let id = String(device.dropFirst("/dev/".count))
            // The "important usage" figure is the one Finder shows. It is 0 when unsupported.
            let finderFree = values.volumeAvailableCapacityForImportantUsage ?? 0
            return Volume(
                id: id,
                name: values.volumeLocalizedName ?? url.lastPathComponent,
                fileSystem: values.volumeLocalizedFormatDescription ?? "Unknown format",
                totalBytes: Int64(total),
                freeBytes: finderFree > 0 ? finderFree : Int64(values.volumeAvailableCapacity ?? 0),
                path: url.path, uuid: values.volumeUUIDString,
                container: text(info.f_fstypename) == "apfs"
                    ? id.prefixMatch(of: #/disk\d+/#).map { String($0.output) } : nil,
                // The startup volume is locked, but the space it shows is shared with everything else.
                isReadOnly: info.f_flags & UInt32(MNT_RDONLY) != 0 && url.path != "/")
        }
    }
}

/// A PCI Express link, as in "PCIe 4.0 x4".
public struct PCIeLink: Equatable, Sendable, CustomStringConvertible {
    public let generation: Int
    public let lanes: Int

    public init(generation: Int, lanes: Int) {
        self.generation = generation
        self.lanes = lanes
    }

    /// Link Status and Link Capabilities both keep speed in bits 0-3 and width in bits 4-9.
    init?(register: UInt64) {
        generation = Int(register & 0xF)
        lanes = Int((register >> 4) & 0x3F)
        guard generation > 0, lanes > 0 else { return nil }
    }

    public var description: String { "PCIe \(generation).0 x\(lanes)" }
}

/// Everything known about one drive at one moment.
public struct DriveSnapshot: Equatable, Identifiable, Sendable {
    /// Stays the same until the drive is unplugged.
    public let id: UInt64
    public let model: String
    public let interconnect: String
    public let isExternal: Bool
    public let bsdName: String?
    public let capacityBytes: UInt64?
    public let controller: ControllerInfo?
    public let health: HealthLog?
    /// Why there is no health data, when `health` is nil.
    public let healthProblem: String?
    public let volumes: [Volume]
    public let currentLink: PCIeLink?
    public let maximumLink: PCIeLink?
    public let counters: IOCounters?
    public let thunderboltBus: Int?

    public init(
        id: UInt64, model: String, interconnect: String, isExternal: Bool, bsdName: String?,
        capacityBytes: UInt64?, controller: ControllerInfo?, health: HealthLog?,
        healthProblem: String?, volumes: [Volume], currentLink: PCIeLink?, maximumLink: PCIeLink?,
        counters: IOCounters? = nil, thunderboltBus: Int? = nil
    ) {
        self.id = id
        self.model = model
        self.interconnect = interconnect
        self.isExternal = isExternal
        self.bsdName = bsdName
        self.capacityBytes = capacityBytes
        self.controller = controller
        self.health = health
        self.healthProblem = healthProblem
        self.volumes = volumes
        self.currentLink = currentLink
        self.maximumLink = maximumLink
        self.counters = counters
        self.thunderboltBus = thunderboltBus
    }

    /// Identifies the physical drive even after it is unplugged. Nil when it can't be told apart.
    public var permanentID: String? {
        guard let controller, !controller.serialNumber.isEmpty else { return nil }
        return "\(controller.model) \(controller.serialNumber)"
    }

    public var verdict: HealthVerdict? {
        health.map { HealthVerdict(health: $0, controller: controller) }
    }

    /// Reads every physical drive, external drives first. This blocks, so call it off the main thread.
    public static func readAll() throws -> [DriveSnapshot] {
        let volumes = Volume.mounted()
        return try Drive.all()
            .filter { $0.interconnect != "Virtual Interface" }
            .map { DriveSnapshot(drive: $0, mountedVolumes: volumes) }
            .sorted { ($0.isExternal ? 0 : 1, $0.model, $0.id) < ($1.isExternal ? 0 : 1, $1.model, $1.id) }
    }

    init(drive: Drive, mountedVolumes: [Volume]) {
        var controller: ControllerInfo?
        var health: HealthLog?
        var problem: String?
        do {
            let reply = try drive.withSMART {
                (controller: try? $0.controllerBytes(), health: try $0.healthBytes())
            }
            if let reply {
                controller = reply.controller.flatMap(ControllerInfo.init)
                health = HealthLog(reply.health)
                if health == nil { problem = "The drive returned an empty health report." }
            } else if drive.interconnect == "USB" {
                problem = "macOS can't read health data over USB. "
                    + "Use a Thunderbolt or USB4 port, cable and enclosure."
            } else {
                problem = "macOS doesn't offer health data for this drive."
            }
        } catch {
            problem = "The health data could not be read. \(error.localizedDescription)"
        }

        let diskNames = drive.diskNames()
        self.init(
            id: drive.id, model: drive.model, interconnect: drive.interconnect,
            isExternal: drive.location == "External", bsdName: drive.bsdName,
            capacityBytes: drive.capacityBytes, controller: controller, health: health,
            healthProblem: problem,
            volumes: mountedVolumes.filter { diskNames.contains($0.id) },
            currentLink: drive.pciRegister("IOPCIExpressLinkStatus").flatMap(PCIeLink.init),
            maximumLink: drive.pciRegister("IOPCIExpressLinkCapabilities").flatMap(PCIeLink.init),
            counters: drive.ioCounters(), thunderboltBus: drive.thunderboltBus())
    }
}
