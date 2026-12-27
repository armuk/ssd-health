import Foundation

/// The Thunderbolt or USB4 link between the Mac and an enclosure.
public struct EnclosureLink: Equatable, Sendable {
    public let name: String
    public let gigabitsPerSecond: Int

    public init(name: String, gigabitsPerSecond: Int) {
        self.name = name
        self.gigabitsPerSecond = gigabitsPerSecond
    }

    /// Asks System Information for the connected devices, by Thunderbolt bus number. This takes a
    /// moment, so call it off the main thread.
    public static func readAll() -> [Int: EnclosureLink] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPThunderboltDataType", "-json"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [:] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(data)
    }

    /// A bus with several devices is left out, because it isn't clear which one holds the drive.
    static func parse(_ json: Data) -> [Int: EnclosureLink] {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let buses = root["SPThunderboltDataType"] as? [[String: Any]]
        else { return [:] }
        return buses.reduce(into: [:]) { result, bus in
            guard let name = bus["_name"] as? String,
                  let number = name.split(separator: "_").last.flatMap({ Int($0) }),
                  let devices = bus["_items"] as? [[String: Any]], devices.count == 1,
                  devices[0]["_items"] == nil,
                  let upstream = devices[0]["receptacle_upstream_ambiguous_tag"] as? [String: Any],
                  // As in "40 Gb/s".
                  let speed = (upstream["current_speed_key"] as? String)?
                      .split(separator: " ").first.flatMap({ Int($0) })
            else { return }
            let device = devices[0]["device_name_key"] as? String ?? "Enclosure"
            result[number] = EnclosureLink(name: device, gigabitsPerSecond: speed)
        }
    }
}
