import XCTest
@testable import StremioTV

/// Particularités relevées dans les réponses réelles de Cinemeta.
final class CinemetaDecodingTests: XCTestCase {
    private func meta(_ json: String) throws -> MetaDetail {
        try XCTUnwrap(try JSONDecoder().decode(MetaResponse.self, from: Data(json.utf8)).meta)
    }

    /// Les épisodes arrivent avec `name`/`number`, pas `title`/`episode`.
    func testEpisodeNamesAreRead() throws {
        let detail = try meta("""
        {"meta":{"id":"tt1","type":"series","name":"S","videos":[
          {"id":"tt1:1:3","name":"The Midnight Duel","season":1,"number":3,"firstAired":"2027-01-04T02:00:00.000Z","overview":"…"}]}}
        """)
        let video = try XCTUnwrap(detail.videos?.first)
        XCTAssertEqual(video.displayTitle, "S1E3 · The Midnight Duel")
        XCTAssertEqual(video.code, "S1 · É3")
        XCTAssertNotNil(video.releaseDate)
    }

    func testUnannouncedEpisodeGetsAReadableTitle() {
        let video = MetaVideo(id: "a", title: "TBA", season: 2, episode: 4, released: nil, thumbnail: nil)
        XCTAssertEqual(video.cleanTitle, "Épisode 4")
    }

    /// Un épisode illisible ne doit pas vider toute la fiche.
    func testOneBrokenEpisodeDoesNotBreakTheOthers() throws {
        let detail = try meta("""
        {"meta":{"id":"tt1","type":"series","name":"S","videos":[{"season":1},{"id":"tt1:1:2","season":"1","episode":"2"}]}}
        """)
        XCTAssertEqual(detail.videos?.map(\.id), ["tt1:1:2"])
        XCTAssertEqual(detail.videos?.first?.episode, 2)
    }

    func testPlaceholderSynopsisIsDropped() throws {
        XCTAssertNil(try meta("""
        {"meta":{"id":"tt1","type":"series","name":"S","description":"Plot unknown."}}
        """).description)
    }

    func testUpcomingMovie() throws {
        let now = DateParsing.date(from: "2027-01-01T12:00:00.000Z")!
        let movie = try meta("""
        {"meta":{"id":"tt2","type":"movie","name":"F","released":"2027-05-01T00:00:00.000Z"}}
        """)
        XCTAssertTrue(movie.isUpcomingMovie(now: now))
        XCTAssertFalse(movie.isUpcomingMovie(now: now.addingTimeInterval(200 * 86_400)))
    }
}
