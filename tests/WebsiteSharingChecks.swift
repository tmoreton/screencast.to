import Foundation
import os

private nonisolated final class MockSharingService: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock(initialState: 0)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        precondition(request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        precondition(url.path == "/api/sharing/anonymous" && url.query == nil)
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 128)
            while stream.hasBytesAvailable {
                let n = stream.read(&bytes, maxLength: bytes.count)
                guard n > 0 else { break }
                body.append(contentsOf: bytes.prefix(n))
            }
        }
        precondition(body == Data("{}".utf8))
        let id = Self.requests.withLock { count in count += 1; return count }
        let status = url.host == "limited.example" ? 429 : 200
        let expiresAt = Int(Date().timeIntervalSince1970) + (url.host == "expired.example" ? -10 : 900)
        let data = try! JSONSerialization.data(withJSONObject: [
            "serviceToken": "anonymous-\(id)", "expiresAt": expiresAt
        ])
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
struct SharingChecks {
    @MainActor
    static func main() async throws {
        func manager(_ host: String) -> WebsiteSharingManager {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MockSharingService.self]
            return WebsiteSharingManager(
                endpoint: URL(string: "https://\(host)/api/sharing/anonymous"),
                configuration: configuration
            )
        }

        let sharing = manager("uploads.example")
        precondition(MockSharingService.requests.withLock { $0 } == 0)
        async let first = sharing.serviceToken()
        async let second = sharing.serviceToken()
        let tokens = try await [first, second]
        precondition(tokens == ["anonymous-1", "anonymous-1"])
        sharing.invalidate("different-token")
        let cached = try await sharing.serviceToken()
        precondition(cached == tokens[0])
        sharing.invalidate(cached)
        let refreshed = try await sharing.serviceToken()
        precondition(refreshed == "anonymous-2")
        do {
            _ = try await manager("expired.example").serviceToken()
            preconditionFailure("Expired tokens must be rejected")
        } catch UploadError.malformedResponse {}
        do {
            _ = try await manager("limited.example").serviceToken()
            preconditionFailure("Rate limits must be respected")
        } catch UploadError.signFailed(429) {}
        do {
            _ = try await WebsiteSharingManager(endpoint: nil).serviceToken()
            preconditionFailure("Unconfigured builds cannot request tokens")
        } catch UploadError.uploadNotConfigured {}
        print("Anonymous upload checks passed for request privacy, caching, expiry, rejection and rate limits.")
    }
}
