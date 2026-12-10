import Foundation
import XCTest

@MainActor
final class LinkPreviewTests: XCTestCase {
    private let host = "\(UUID().uuidString.lowercased()).example.com"
    private let loader = LinkPreviewLoader(protocolClasses: [PreviewURLProtocol.self])
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC")!

    override func tearDown() async throws {
        PreviewURLProtocol.removeFixtures(for: host)
    }

    func testDirectImageWithoutAnExtensionPreservesTheQuery() async throws {
        let address = url("/render?key=a%2Fb%3D&width=120")
        stub(address, mime: "image/png", data: png)

        let preview = try await loader.load(address)
        guard case .image(let image) = preview.content else {
            return XCTFail("Expected an image preview")
        }
        XCTAssertEqual(image.width, 1)
        XCTAssertEqual(image.height, 1)
        let request = try XCTUnwrap(PreviewURLProtocol.requests(for: address).first)
        XCTAssertEqual(request.url?.absoluteString, address.absoluteString)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testWebpagePrefersOpenGraphAndLoadsTheRelativeCover() async throws {
        let address = url("/article")
        let destination = url("/posts/article")
        let cover = url("/posts/cover?size=large")
        PreviewURLProtocol.stub(address) { $0.redirect(to: destination) }
        stubHTML(destination, """
            <html><head>
            <title>Fallback</title>
            <meta content='Mars &amp; Earth' property='og:title'>
            <meta property="og:description" content="Notes on both planets">
            <meta property="og:image" content="cover?size=large">
            </head><body></body></html>
            """)
        stub(cover, mime: "image/png", data: png)

        let preview = try await loader.load(address)
        guard case .webpage(let title, let description, let image) = preview.content else {
            return XCTFail("Expected a webpage preview")
        }
        XCTAssertEqual(title, "Mars & Earth")
        XCTAssertEqual(description, "Notes on both planets")
        XCTAssertEqual(image?.width, 1)
        XCTAssertEqual(PreviewURLProtocol.requests(for: cover).count, 1)
    }

    func testPagesOnTheSameHostKeepTheirOwnTitlesWithAHostFallback() async throws {
        let examples = [(url("/one"), "<title>First page</title>", "First page"),
                        (url("/two"), "<title>Second page</title>", "Second page"),
                        (url("/three"), "<p>A page without a title</p>", host)]
        let store = LinkPreviewStore(loader: loader)
        for (address, html, expectedTitle) in examples {
            stubHTML(address, html)

            let preview = try await store.load(address)
            guard case .webpage(let title, let description, let image) = preview.content else {
                return XCTFail("Expected a webpage preview")
            }
            XCTAssertEqual(title, expectedTitle)
            XCTAssertNil(description)
            XCTAssertNil(image)
        }
    }

    func testCoverFailureKeepsTheTitle() async throws {
        let address = url("/post")
        stubHTML(address, "<head><title>Visible title</title><meta property='og:image' content='/missing'></head>")
        stub(url("/missing"), mime: "text/html", data: Data(), status: 404)

        let preview = try await loader.load(address)
        guard case .webpage(let title, _, let image) = preview.content else {
            return XCTFail("Expected a webpage preview")
        }
        XCTAssertEqual(title, "Visible title")
        XCTAssertNil(image)
    }

    func testOfflineFailureCanBeRetried() async throws {
        let address = url("/offline")
        let store = LinkPreviewStore(loader: loader)
        PreviewURLProtocol.stub(address) { $0.fail(.notConnectedToInternet) }

        await expectFailure { try await store.load(address) }
        XCTAssertNil(store.cached(address))

        stubHTML(address, "<title>Back online</title>")
        let preview = try await store.load(address, retry: true)
        guard case .webpage(let title, _, _) = preview.content else {
            return XCTFail("Expected a webpage preview")
        }
        XCTAssertEqual(title, "Back online")
        XCTAssertEqual(PreviewURLProtocol.requests(for: address).count, 2)
    }

    func testInvalidAndOversizedImagesFail() async {
        let invalid = url("/invalid")
        let oversized = url("/oversized")
        stub(invalid, mime: "image/png", data: Data("not an image".utf8))
        stub(oversized, mime: "image/png", data: png, headers: ["Content-Length": "10485761"])

        await expectFailure { try await loader.load(invalid) }
        await expectFailure { try await loader.load(oversized) }
    }

    func testRedirectsValidateTheDestinationAndLimitHops() async {
        let secure = URLRequest(url: url("/destination"))
        let insecure = URLRequest(url: URL(string: "http://\(host)/destination")!)
        let local = URLRequest(url: URL(string: "https://localhost/destination")!)

        XCTAssertEqual(LinkPreviewLoader.redirectRequest(secure, count: 1)?.url, secure.url)
        XCTAssertNil(LinkPreviewLoader.redirectRequest(insecure, count: 1))
        XCTAssertNil(LinkPreviewLoader.redirectRequest(local, count: 1))
        XCTAssertNil(LinkPreviewLoader.redirectRequest(secure, count: 20))
    }

    func testStoreSharesTheRequestAndCachesTheResult() async throws {
        let address = url("/shared")
        let store = LinkPreviewStore(loader: loader)
        PreviewURLProtocol.stub(address) { response in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) {
                response.respond(mime: "text/html", data: Data("<title>Shared</title>".utf8))
            }
        }

        async let first = store.load(address)
        async let second = store.load(address)
        _ = try await (first, second)
        XCTAssertNotNil(store.cached(address))
        _ = try await store.load(address)
        XCTAssertEqual(PreviewURLProtocol.requests(for: address).count, 1)
    }

    func testCancellingTheOnlyConsumerStopsTheRequest() async {
        let address = url("/pending")
        let store = LinkPreviewStore(loader: loader)
        let started = expectation(description: "request started")
        let stopped = expectation(description: "request stopped")
        PreviewURLProtocol.stub(address, onStop: { stopped.fulfill() }) { _ in started.fulfill() }

        let load = Task { try await store.load(address) }
        let startedResult = await XCTWaiter.fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(startedResult, .completed)
        load.cancel()
        let stoppedResult = await XCTWaiter.fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(stoppedResult, .completed)
        if case .success = await load.result {
            XCTFail("Expected the cancelled load to fail")
        }
        XCTAssertNil(store.cached(address))
    }

    func testQueuedPreviewRechecksVisibilityBeforeStarting() async throws {
        let store = LinkPreviewStore(loader: loader)
        let started = expectation(description: "all three request slots are occupied")
        started.expectedFulfillmentCount = 3
        let blockers = (1...3).map { index in
            let address = url("/blocked-\(index)")
            PreviewURLProtocol.stub(address) { _ in started.fulfill() }
            return Task { try await store.load(address) }
        }
        defer { blockers.forEach { $0.cancel() } }
        guard await XCTWaiter.fulfillment(of: [started], timeout: 2) == .completed else {
            return XCTFail("Expected all three requests to start")
        }

        let address = url("/scrolled-out")
        stubHTML(address, "<title>Available for manual loading</title>")
        let waiting = expectation(description: "automatic load entered the queue")
        var visible = true
        let queued = Task {
            waiting.fulfill()
            return try await store.load(address, shouldStart: { visible })
        }
        let waitingResult = await XCTWaiter.fulfillment(of: [waiting], timeout: 2)
        XCTAssertEqual(waitingResult, .completed)
        visible = false
        blockers[0].cancel()

        switch await queued.result {
        case .failure(is CancellationError): break
        default: XCTFail("Expected the invisible preview to be cancelled")
        }
        XCTAssertTrue(PreviewURLProtocol.requests(for: address).isEmpty)

        _ = try await store.load(address)
        XCTAssertEqual(PreviewURLProtocol.requests(for: address).count, 1)
    }

    private func url(_ path: String) -> URL {
        URL(string: "https://\(host)\(path)")!
    }

    private func stubHTML(_ url: URL, _ html: String) {
        stub(url, mime: "text/html; charset=utf-8", data: Data(html.utf8))
    }

    private func stub(_ url: URL, mime: String, data: Data, status: Int = 200, headers: [String: String] = [:]) {
        PreviewURLProtocol.stub(url) { $0.respond(mime: mime, data: data, status: status, headers: headers) }
    }

    private func expectFailure(_ operation: () async throws -> LinkPreview, line: UInt = #line) async {
        do {
            _ = try await operation()
            XCTFail("Expected the preview to fail", line: line)
        } catch {}
    }
}

private final class PreviewURLProtocol: URLProtocol, @unchecked Sendable {
    private struct Fixture {
        let start: @Sendable (PreviewURLProtocol) -> Void
        let stop: @Sendable () -> Void
        var requests: [URLRequest] = []
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var fixtures: [URL: Fixture] = [:]

    static func stub(
        _ url: URL,
        onStop: @escaping @Sendable () -> Void = {},
        onStart: @escaping @Sendable (PreviewURLProtocol) -> Void
    ) {
        lock.withLock {
            fixtures[url] = Fixture(start: onStart, stop: onStop, requests: fixtures[url]?.requests ?? [])
        }
    }

    static func requests(for url: URL) -> [URLRequest] {
        lock.withLock { fixtures[url]?.requests ?? [] }
    }

    static func removeFixtures(for host: String) {
        lock.withLock { fixtures = fixtures.filter { $0.key.host != host } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return fail(.badURL) }
        let start = Self.lock.withLock {
            Self.fixtures[url]?.requests.append(request)
            return Self.fixtures[url]?.start
        }
        guard let start else { return fail(.resourceUnavailable) }
        start(self)
    }

    override func stopLoading() {
        guard let url = request.url else { return }
        let stop = Self.lock.withLock { Self.fixtures[url]?.stop }
        stop?()
    }

    func respond(mime: String, data: Data, status: Int = 200, headers: [String: String] = [:]) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers.merging(["Content-Type": mime]) { original, _ in original }
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    func fail(_ code: URLError.Code) {
        client?.urlProtocol(self, didFailWithError: URLError(code))
    }

    func redirect(to destination: URL) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": destination.absoluteString]
        )!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
    }
}
