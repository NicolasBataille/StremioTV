import CoreImage
import XCTest
@testable import StremioTV

/// Connexion en scannant un code. Le faux service répond comme le vrai
/// (`link.stremio.com`) : la même erreur avant la validation et pour un code périmé.
@MainActor
final class DeviceLinkTests: XCTestCase {
    override func setUp() async throws { StubLinkService.reset() }

    private func makeAPI() -> StremioAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubLinkService.self]
        return StremioAPIClient(session: URLSession(configuration: configuration))
    }

    func testKeyArrivesOnceTheCodeIsValidated() async {
        let link = DeviceLink(api: makeAPI(), pollInterval: .milliseconds(5))
        StubLinkService.validatedAfter = 3
        let key = await link.waitForKey()
        XCTAssertEqual(key, "clé-reçue")
        XCTAssertEqual(link.code, LinkCode(code: "5VR8", link: "https://link.stremio.com/5VR8"))
        XCTAssertEqual(StubLinkService.readCodes, ["5VR8", "5VR8", "5VR8"], "un seul code, demandé jusqu'à la validation")
    }

    /// Un réseau qui tombe pendant l'attente ne fait pas perdre le code affiché.
    func testNetworkLossWhileWaitingKeepsTheCode() async {
        let link = DeviceLink(api: makeAPI(), pollInterval: .milliseconds(5))
        StubLinkService.failingReads = 2
        StubLinkService.validatedAfter = 4
        let key = await link.waitForKey()
        XCTAssertEqual(key, "clé-reçue")
        XCTAssertEqual(StubLinkService.created, 1)
        XCTAssertFalse(link.isUnavailable)
    }

    /// Quitter l'écran arrête les demandes.
    func testLeavingTheScreenStopsAsking() async {
        let link = DeviceLink(api: makeAPI(), pollInterval: .milliseconds(5))
        let waiting = Task { await link.waitForKey() }
        while StubLinkService.readCodes.isEmpty { await Task.yield() }
        waiting.cancel()
        let key = await waiting.value
        XCTAssertNil(key)
        let asked = StubLinkService.readCodes.count
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(StubLinkService.readCodes.count, asked)
    }

    /// Le QR code affiché se relit, et mène à la bonne adresse.
    func testQRCodeCanBeRead() throws {
        let image = try XCTUnwrap(QRCode.image("https://link.stremio.com/5VR8"))
        let code = CIImage(cgImage: image).transformed(by: .init(scaleX: 12, y: 12).translatedBy(x: 4, y: 4))
        let framed = code.composited(over: CIImage(color: .white).cropped(to: code.extent.insetBy(dx: -48, dy: -48)))
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let found = detector?.features(in: framed).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(found, ["https://link.stremio.com/5VR8"])
    }
}

private final class StubLinkService: URLProtocol {
    nonisolated(unsafe) static var created = 0
    nonisolated(unsafe) static var readCodes: [String] = []
    nonisolated(unsafe) static var validatedAfter = Int.max
    nonisolated(unsafe) static var failingReads = 0

    static func reset() { created = 0; readCodes = []; validatedAfter = .max; failingReads = 0 }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let request = request
        DispatchQueue.main.async { self.answer(request) }
    }

    private func answer(_ request: URLRequest) {
        guard let url = request.url, url.host() == "link.stremio.com" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body: String
        if url.path() == "/api/v2/create", query.contains(URLQueryItem(name: "type", value: "Create")) {
            Self.created += 1
            body = #"{"result":{"success":true,"code":"5VR8","link":"https://link.stremio.com/5VR8","qrcode":"https://link.stremio.com/qr?data=x"}}"#
        } else {
            Self.readCodes.append(query.first { $0.name == "code" }?.value ?? "")
            if Self.readCodes.count <= Self.failingReads {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            body = Self.readCodes.count >= Self.validatedAfter
                ? #"{"result":{"authKey":"clé-reçue"}}"#
                : #"{"error":{"message":"Invalid or expired token","code":101}}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
