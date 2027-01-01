import XCTest
@testable import StremioTV

/// Chargement des catalogues contre un faux add-on local (aucun réseau).
@MainActor
final class CatalogLoadingTests: XCTestCase {
    private let base = "https://addon.stub"

    override func setUp() async throws {
        StubProtocol.pages = [:]
        StubProtocol.requested = []
        URLProtocol.registerClass(StubProtocol.self)
    }

    override func tearDown() async throws { URLProtocol.unregisterClass(StubProtocol.self) }

    private func page(_ ids: Range<Int>) -> String {
        "{\"metas\":[" + ids.map { "{\"id\":\"tt\($0)\",\"type\":\"movie\",\"name\":\"F\($0)\"}" }.joined(separator: ",") + "]}"
    }

    /// Cinemeta renvoie 49 titres par page, pas 100 : « Tout voir » s'arrêtait là.
    func testShortPagesDoNotEndTheCatalog() async {
        StubProtocol.pages = [
            "/catalog/movie/top.json": page(0..<49),
            "/catalog/movie/top/skip=49.json": page(49..<98),
            "/catalog/movie/top/skip=98.json": page(0..<0),
        ]
        let model = CatalogGridViewModel()
        await model.open(base: base, type: "movie", catalogId: "top")
        XCTAssertEqual(model.metas.count, 49)
        await model.loadMore()
        XCTAssertEqual(model.metas.count, 98)
        XCTAssertFalse(model.reachedEnd)
        await model.loadMore()
        XCTAssertEqual(model.metas.count, 98)
        XCTAssertTrue(model.reachedEnd)
    }

    func testGenreIsSentToTheAddon() async {
        StubProtocol.pages = ["/catalog/movie/top/genre=Sci-Fi.json": page(0..<3)]
        let model = CatalogGridViewModel()
        await model.open(base: base, type: "movie", catalogId: "top", genre: "Sci-Fi")
        XCTAssertEqual(model.metas.count, 3)
    }

    /// Les onglets préparent leurs pages à l'avance : la première tâche est
    /// annulée en route, et la grille restait vide pour toujours.
    func testCatalogStillLoadsWhenTheScreenGoesAwayAndComesBack() async {
        StubProtocol.pages = ["/catalog/movie/top.json": page(0..<5)]
        let model = CatalogGridViewModel()
        let first = Task { await model.open(base: base, type: "movie", catalogId: "top") }
        await Task.yield()
        first.cancel()
        await model.open(base: base, type: "movie", catalogId: "top")
        await first.value
        XCTAssertEqual(model.metas.count, 5)
        XCTAssertFalse(model.isLoading)
    }

    /// Aller-retour rapide entre deux genres : la première réponse, en retard,
    /// ne doit pas s'ajouter à celle qui compte.
    func testLateAnswerOfTheSameGenreIsIgnored() async {
        StubProtocol.pages = [
            "/catalog/movie/top/genre=A.json": page(0..<5),
            "/catalog/movie/top/genre=B.json": page(10..<12),
        ]
        let model = CatalogGridViewModel()
        StubProtocol.delay = 0.1
        defer { StubProtocol.delay = 0 }
        var choices: [Task<Void, Never>] = []
        for genre in ["A", "B", "A"] {
            choices.append(Task { await model.open(base: base, type: "movie", catalogId: "top", genre: genre) })
            try? await Task.sleep(for: .milliseconds(20))
        }
        for choice in choices { await choice.value }
        XCTAssertEqual(model.metas.map(\.id), (0..<5).map { "tt\($0)" })
        await model.loadMore()
        XCTAssertEqual(StubProtocol.requested.last, "/catalog/movie/top/genre=A&skip=5.json")
    }

    func testFailureCanBeRetried() async {
        let model = CatalogGridViewModel()
        await model.open(base: base, type: "movie", catalogId: "top")
        XCTAssertTrue(model.failed)
        StubProtocol.pages = ["/catalog/movie/top.json": page(0..<2)]
        await model.retry()
        XCTAssertFalse(model.failed)
        XCTAssertEqual(model.metas.count, 2)
    }
}

/// Répond aux requêtes vers `addon.stub` ; toute page inconnue donne une 404.
private final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var pages: [String: String] = [:]
    nonisolated(unsafe) static var requested: [String] = []
    nonisolated(unsafe) static var delay: TimeInterval = 0

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "addon.stub" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.path(percentEncoded: false)
        Self.requested.append(path)
        if Self.delay > 0 { Thread.sleep(forTimeInterval: Self.delay) }
        let body = Self.pages[path]
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
