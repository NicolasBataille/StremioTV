import UIKit
import XCTest
@testable import StremioTV

private typealias LibraryItem = StremioTV.LibraryItem

/// « Reprendre » à l'accueil, et logos des titres.
@MainActor
final class HomeResumeTests: XCTestCase {
    override func setUp() async throws {
        CinemetaStub.metas = [:]
        URLProtocol.registerClass(CinemetaStub.self)
    }

    override func tearDown() async throws { URLProtocol.unregisterClass(CinemetaStub.self) }

    private func item(_ id: String, _ type: String, video: String, offset: UInt64) -> LibraryItem {
        var item = LibraryItem(autoCreatedId: id, type: type, name: id, poster: nil)
        item.state = LibraryItemState(timeOffset: offset, duration: 1_000_000, videoId: video)
        return item
    }

    private func serie(_ id: String, _ released: [String]) -> String {
        let videos = released.enumerated().map { index, date in
            "{\"id\":\"\(id):1:\(index + 1)\",\"season\":1,\"episode\":\(index + 1),\"released\":\"\(date)\"}"
        }
        return "{\"meta\":{\"id\":\"\(id)\",\"type\":\"series\",\"name\":\"S\",\"videos\":[\(videos.joined(separator: ","))]}}"
    }

    /// Une autre app laisse un épisode à 98 % : « 1 min restantes » n'aide personne.
    func testEpisodeStoppedInTheCreditsGivesWayToTheNextOne() async {
        let past = "2020-01-01T00:00:00.000Z", future = "2090-01-01T00:00:00.000Z"
        CinemetaStub.metas = ["tt1": serie("tt1", [past, past]), "tt2": serie("tt2", [past, future])]
        let items = [
            item("tt1", "series", video: "tt1:1:1", offset: 980_000),
            item("tt2", "series", video: "tt2:1:1", offset: 980_000),
            item("tt3", "series", video: "tt3:1:1", offset: 980_000),
            item("tt4", "movie", video: "tt4", offset: 980_000),
            item("tt5", "movie", video: "tt5", offset: 500_000),
        ]
        let model = HomeViewModel()
        XCTAssertEqual(model.awaitingNextEpisode(items), ["tt1", "tt2", "tt3"])
        await model.loadNextEpisodes(model.awaitingNextEpisode(items))
        XCTAssertEqual(model.awaitingNextEpisode(items), [], "une série introuvable n'est pas redemandée sans fin")

        let shown = model.resumable(items)
        XCTAssertEqual(shown.map(\.id), ["tt1", "tt3", "tt5"], "ni série à jour, ni film terminé")
        XCTAssertEqual(shown[0].state.videoId, "tt1:1:2")
        XCTAssertEqual(shown[0].remainingLabel, "Épisode suivant")
        XCTAssertEqual(shown[1].state.timeOffset, 980_000, "série inconnue : laissée telle quelle")
        XCTAssertEqual(shown[2].state.timeOffset, 500_000)
    }

    /// 4 s d'un clip d'erreur de 30 s étaient affichées
    /// « 1 min restantes », barre à 12 %.
    func testErrorClipLeftByAnotherAppIsNotShownAsProgress() async {
        var film = item("tt6", "movie", video: "tt6", offset: 4_000)
        film.state.duration = 30_000
        XCTAssertNil(film.remainingLabel)
        XCTAssertEqual(film.progress, 0)
        XCTAssertEqual(film.resumeMs, 0)

        film.state.timeOffset = 30_000
        var serie = item("tt7", "series", video: "tt7:1:1", offset: 30_000)
        serie.state.duration = 30_000
        let model = HomeViewModel()
        XCTAssertEqual(model.awaitingNextEpisode([serie]), [])
        XCTAssertEqual(model.resumable([film, serie]).map(\.id), ["tt6", "tt7"], "clip fini ≠ titre fini")

        let episode = try? JSONDecoder().decode(MetaVideo.self, from: Data(#"{"id":"tt7:1:1","season":1,"episode":1,"released":"2020-01-01T00:00:00.000Z"}"#.utf8))
        let guide = SeriesGuide(videos: [episode].compactMap { $0 }, state: serie.state)
        XCTAssertEqual(guide.target?.video.id, "tt7:1:1")
        XCTAssertEqual(guide.target?.resumeMs, 0)
        XCTAssertEqual(guide.videos.first.map(guide.state(of:)), .available)
    }

    /// Un logo sans transparence s'affichait comme un rectangle blanc.
    func testOpaqueLogoIsReplacedByTheWrittenTitle() {
        func image(opaque: Bool) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.opaque = false
            return UIGraphicsImageRenderer(size: CGSize(width: 200, height: 80), format: format).image { context in
                (opaque ? UIColor.white : .clear).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 200, height: 80))
                UIColor.red.setFill()
                for x in stride(from: 10, to: 190, by: 30) { context.fill(CGRect(x: x, y: 20, width: 15, height: 40)) }
            }
        }
        XCTAssertNil(LogoTreatment.apply(to: image(opaque: true)))
        XCTAssertNotNil(LogoTreatment.apply(to: image(opaque: false)))
    }
}

private final class CinemetaStub: URLProtocol {
    nonisolated(unsafe) static var metas: [String: String] = [:]

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix("strem.io") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let id = url.deletingPathExtension().lastPathComponent
        let body = Self.metas[id]
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
