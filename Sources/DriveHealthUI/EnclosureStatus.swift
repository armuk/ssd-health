import DriveHealthCore
import Foundation

/// The speed of an enclosure's link, next to the fastest it has reached on this Mac.
struct EnclosureStatus: Equatable, Sendable {
    let link: EnclosureLink
    let fastest: Int

    var isSlow: Bool { link.gigabitsPerSecond < fastest }

    var warning: String {
        "\(link.name) is connected at \(link.gigabitsPerSecond) Gb/s, but has reached \(fastest) Gb/s "
            + "before. Check the cable, or try another port."
    }
}

/// Remembers the fastest link of each enclosure.
struct FastestLinks {
    private static let key = "fastestLinks"
    let defaults: UserDefaults

    func status(of link: EnclosureLink) -> EnclosureStatus {
        var fastest = defaults.dictionary(forKey: Self.key) as? [String: Int] ?? [:]
        let best = max(fastest[link.name] ?? 0, link.gigabitsPerSecond)
        if fastest[link.name] != best {
            fastest[link.name] = best
            defaults.set(fastest, forKey: Self.key)
        }
        return EnclosureStatus(link: link, fastest: best)
    }
}
