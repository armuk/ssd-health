import Foundation

/// Downloads small files with firm limits, because a server's reply can't be trusted to be sensible.
enum Download {
    struct Failure: LocalizedError, CustomStringConvertible {
        let description: String
        var errorDescription: String? { description }
    }

    /// The most a reply may hold. SANDISK's firmware list is about 50 KB.
    static let sizeLimit = 1_000_000
    /// The longest the whole download may take, in seconds.
    static let timeLimit: TimeInterval = 30

    static func get(_ url: URL) async throws -> (status: Int, body: Data) {
        // An ephemeral session keeps no cookies or cache.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = timeLimit
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let (bytes, response) = try await session.bytes(from: url, delegate: SameSiteRedirects())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (status, try await collect(bytes, limit: sizeLimit))
    }

    static func collect<Bytes: AsyncSequence>(
        _ bytes: Bytes, limit: Int
    ) async throws -> Data where Bytes.Element == UInt8 {
        var body = Data()
        for try await byte in bytes {
            guard body.count < limit else { throw Failure(description: "The server's reply was too large.") }
            body.append(byte)
        }
        return body
    }

    static func allowsRedirect(from old: URL?, to new: URL?) -> Bool {
        guard let old, let new else { return false }
        return new.scheme == "https" && new.host == old.host
    }

    /// Without a redirect to follow, the redirect itself is the reply, and its status is an error.
    private final class SameSiteRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? {
            Download.allowsRedirect(from: task.originalRequest?.url, to: request.url) ? request : nil
        }
    }
}
