import Foundation

/// How a drive's firmware compares with the newest version SANDISK lists for a model.
public enum FirmwareComparison: Equatable, Sendable {
    case same, listIsNewer, driveIsNewer
    /// The two versions follow different numbering, so neither can be called newer.
    case unclear
}

public enum FirmwareStatus: Equatable, Sendable {
    case listed(newest: String, FirmwareComparison)
    /// SANDISK has no entry for this model. `sibling` is the model it replaced, if that is listed.
    case notListed(sibling: Sibling?)

    public struct Sibling: Equatable, Sendable {
        public let model: String
        public let newest: String
        public let comparison: FirmwareComparison
    }

    /// The version to update to, only when SANDISK lists one for this exact model.
    public var availableUpdate: String? {
        if case .listed(let newest, .listIsNewer) = self { newest } else { nil }
    }
}

/// The list of firmware versions that SANDISK Dashboard for Windows uses.
///
/// Fetching it downloads one fixed file that covers every model, so nothing about the drive is sent.
/// SANDISK doesn't document the file, so it could move or change.
public struct FirmwareCatalog: Equatable, Sendable {
    static let url = URL(
        string: "https://sddashboarddownloads.sandisk.com/wdDashboard/config/devices/lista_devices.xml")!

    /// Versions by model, oldest first.
    let versions: [String: [String]]

    public init?(xml: Data) {
        let reader = Reader()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        guard parser.parse() else { return nil }
        // Leaving out only the odd version could make an older one look like the newest.
        versions = reader.versions.filter { $0.value.allSatisfy(Self.isPlausible) }
        guard !versions.isEmpty else { return nil }
    }

    /// Versions are shown in notifications, so anything that doesn't look like one is refused.
    static func isPlausible(_ version: String) -> Bool {
        version.wholeMatch(of: #/[A-Za-z0-9._\-]{1,16}/#) != nil
    }

    public static func download() async throws -> FirmwareCatalog {
        let (status, body) = try await Download.get(url)
        guard status == 200 else {
            throw Download.Failure(description: "SANDISK's server answered \(status).")
        }
        guard let catalog = FirmwareCatalog(xml: body) else {
            throw Download.Failure(description: "SANDISK's firmware list could not be read.")
        }
        return catalog
    }

    /// Whether the list could cover this drive: it holds SANDISK and Western Digital drives only.
    public static func covers(_ controller: ControllerInfo) -> Bool {
        [0x15B7, 0x101C].contains(controller.pciVendorID)
    }

    public func status(model: String, firmware: String) -> FirmwareStatus {
        if let listed = versions[model], let newest = listed.last {
            return .listed(newest: newest, Self.compare(firmware, with: listed))
        }
        let sibling = Self.predecessor(of: model).flatMap { name in
            versions[name].flatMap { listed in
                listed.last.map {
                    FirmwareStatus.Sibling(
                        model: name, newest: $0, comparison: Self.compare(firmware, with: listed))
                }
            }
        }
        return .notListed(sibling: sibling)
    }

    /// The Optimus GX 7100 replaced the WD_BLACK SN7100 and shares its firmware numbering.
    private static func predecessor(of model: String) -> String? {
        let name = "Sandisk Optimus GX 7100 "
        return model.hasPrefix(name) ? "WD_BLACK SN7100 " + model.dropFirst(name.count) : nil
    }

    static func compare(_ firmware: String, with listed: [String]) -> FirmwareComparison {
        guard let newest = listed.last else { return .unclear }
        if firmware == newest { return .same }
        if listed.contains(firmware) { return .listIsNewer }
        // "7615M0WD" and "7619M0WD" differ only in the leading number, so they can be ordered.
        guard let mine = split(firmware), let theirs = split(newest),
              mine.prefix == theirs.prefix, mine.suffix == theirs.suffix
        else { return .unclear }
        return mine.number < theirs.number ? .listIsNewer : .driveIsNewer
    }

    private static func split(_ version: String) -> (prefix: String, number: Int, suffix: String)? {
        guard let match = version.wholeMatch(of: #/(\D*)(\d+)(.*)/#), let number = Int(match.2)
        else { return nil }
        return (String(match.1), number, String(match.3))
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var versions: [String: [String]] = [:]
        private var model: String?
        private var url: String?

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String]
        ) {
            if name == "lista_device" { model = attributes["model"] }
            if name == "url" { url = "" }
        }

        func parser(_ parser: XMLParser, foundCharacters text: String) { url? += text }

        func parser(
            _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
        ) {
            guard name == "url", let text = url else { return }
            url = nil
            // As in wdDashboard/firmware/<model>/<version>/device_properties.xml
            let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/")
            if let model, parts.count >= 2 {
                versions[model, default: []].append(String(parts[parts.count - 2]))
            }
        }
    }
}
