import Foundation

/// A version of this app, such as 1.4.0.
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    private let major: Int, minor: Int, patch: Int

    /// Accepts "1.4.0" and "v1.4.0" only, so that nothing else from a server can reach the screen.
    public init?(_ text: String) {
        guard let match = text.wholeMatch(of: #/v?([0-9]{1,4})\.([0-9]{1,4})\.([0-9]{1,4})/#),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3)
        else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
}

/// The app's published releases on GitHub.
public enum AppRelease {
    /// The page to download from. It is fixed here rather than taken from the server's reply.
    public static let page = URL(string: "https://github.com/armuk/ssd-health/releases/latest")!
    static let latest = URL(string: "https://api.github.com/repos/armuk/ssd-health/releases/latest")!

    /// The newest release, leaving out drafts and pre-releases. Nil when nothing is published.
    public static func latestVersion() async throws -> AppVersion? {
        let (status, body) = try await Download.get(latest)
        if status == 404 { return nil }
        guard status == 200 else { throw Download.Failure(description: "GitHub answered \(status).") }
        guard let version = version(in: body) else {
            throw Download.Failure(description: "GitHub's answer could not be read.")
        }
        return version
    }

    static func version(in json: Data) -> AppVersion? {
        struct Release: Decodable { let tag_name: String }
        return (try? JSONDecoder().decode(Release.self, from: json)).flatMap { AppVersion($0.tag_name) }
    }
}
