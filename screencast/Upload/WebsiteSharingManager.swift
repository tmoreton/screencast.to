import Foundation

/// Free website builds request a short-lived upload token only when the user
/// shares a recording. Nothing is persisted between app launches.
@MainActor
final class WebsiteSharingManager {
    static let shared = WebsiteSharingManager(endpoint: UploadConfig.websiteTokenEndpoint)

    private struct Token: Decodable {
        let serviceToken: String
        let expiresAt: Int64

        var isUsable: Bool {
            !serviceToken.isEmpty && Double(expiresAt) > Date().timeIntervalSince1970 + 30
        }
    }

    private let endpoint: URL?
    private let session: URLSession
    private var cached: Token?
    private var pending: Task<Token, Error>?

    init(endpoint: URL?, configuration: URLSessionConfiguration = .ephemeral) {
        self.endpoint = endpoint
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func serviceToken() async throws -> String {
        if let cached, cached.isUsable { return cached.serviceToken }
        if let pending { return try await pending.value.serviceToken }
        guard let endpoint else { throw UploadError.uploadNotConfigured }

        // Multiple recordings can be shared at once. Reuse one request.
        let task = Task { [session] in
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)

            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw UploadError.signFailed((response as? HTTPURLResponse)?.statusCode ?? -1)
            }
            guard let token = try? JSONDecoder().decode(Token.self, from: data), token.isUsable else {
                throw UploadError.malformedResponse
            }
            return token
        }
        pending = task
        defer { pending = nil }
        let token = try await task.value
        cached = token
        return token.serviceToken
    }

    func invalidate(_ rejectedToken: String) {
        if cached?.serviceToken == rejectedToken { cached = nil }
    }
}

private nonisolated final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
