import Foundation

/// Answers every request to `StubServer.baseURL` in place of a real server.
nonisolated final class StubServer: URLProtocol, @unchecked Sendable {
    static let baseURL = "http://stub.invalid/v1"
    nonisolated(unsafe) static var body = ""

    static func start(answering body: String) {
        URLProtocol.registerClass(self)
        self.body = body
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "stub.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
