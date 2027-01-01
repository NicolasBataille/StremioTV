import XCTest
@testable import StremioTV

/// Épisodes à venir, reprise et ordre des épisodes : les règles de Stremio.
final class SeriesGuideTests: XCTestCase {
    private let now = DateParsing.date(from: "2027-01-01T12:00:00.000Z")!

    private func video(_ season: Int, _ episode: Int, _ released: String) -> MetaVideo {
        MetaVideo(id: "tt1:\(season):\(episode)", title: "T\(season)\(episode)", season: season, episode: episode,
                  released: released, thumbnail: nil)
    }

    /// Deux épisodes sortis, deux à venir, un hors-série donné en premier par l'add-on.
    private var videos: [MetaVideo] {
        [
            video(0, 1, "2026-01-01T00:00:00.000Z"),
            video(1, 2, "2026-12-28T00:00:00.000Z"), video(1, 1, "2026-12-25T00:00:00.000Z"),
            video(1, 3, "2027-01-04T00:00:00.000Z"), video(1, 4, "2027-01-11T00:00:00.000Z"),
        ]
    }

    private func state(_ videoId: String?, offset: UInt64 = 0, duration: UInt64 = 1_000_000, watched: String? = nil) throws -> LibraryItemState {
        var fields = ["\"timeOffset\":\(offset)", "\"duration\":\(duration)"]
        if let videoId { fields.append("\"video_id\":\"\(videoId)\"") }
        if let watched { fields.append("\"watched\":\"\(watched)\"") }
        return try JSONDecoder().decode(LibraryItemState.self, from: Data("{\(fields.joined(separator: ","))}".utf8))
    }

    func testEpisodesAreOrderedWithSpecialsLast() {
        let guide = SeriesGuide(videos: videos, state: nil, now: now)
        XCTAssertEqual(guide.videos.map(\.id), ["tt1:1:1", "tt1:1:2", "tt1:1:3", "tt1:1:4", "tt1:0:1"])
        XCTAssertEqual(guide.seasons, [1, 0])
    }

    func testUnreleasedEpisodeIsUpcomingWithItsDate() {
        let guide = SeriesGuide(videos: videos, state: nil, now: now)
        let expected = DateParsing.date(from: "2027-01-04T00:00:00.000Z")!
        XCTAssertEqual(guide.state(of: guide.videos[2]), .upcoming(expected))
        XCTAssertEqual(guide.state(of: guide.videos[1]), .available)
        XCTAssertEqual(guide.nextUpcoming?.id, "tt1:1:3")
    }

    func testEpisodeWithoutDateIsNotUpcoming() {
        let undated = MetaVideo(id: "a", title: nil, season: 1, episode: 1, released: nil, thumbnail: nil)
        XCTAssertFalse(undated.isUpcoming(now: now))
    }

    func testStartsWithFirstReleasedEpisode() {
        let guide = SeriesGuide(videos: videos, state: nil, now: now)
        XCTAssertEqual(guide.target, .init(video: guide.videos[0], resumeMs: 0))
    }

    func testResumesCurrentEpisodeWhereItStopped() throws {
        let guide = SeriesGuide(videos: videos, state: try state("tt1:1:1", offset: 400_000), now: now)
        XCTAssertEqual(guide.target?.video.id, "tt1:1:1")
        XCTAssertEqual(guide.target?.resumeMs, 400_000)
        XCTAssertEqual(guide.state(of: guide.videos[0]), .inProgress(0.4))
    }

    func testFinishedEpisodeLeadsToTheNextOne() throws {
        let guide = SeriesGuide(videos: videos, state: try state("tt1:1:1", offset: 950_000), now: now)
        XCTAssertEqual(guide.target, .init(video: guide.videos[1], resumeMs: 0))
        XCTAssertEqual(guide.state(of: guide.videos[0]), .watched)
    }

    func testNeverLeadsToAnUnreleasedEpisodeNorToSpecials() {
        let guide = SeriesGuide(videos: videos, state: nil, now: now)
        XCTAssertNil(guide.nextReleased(after: "tt1:1:2"))
        XCTAssertEqual(guide.following("tt1:1:2")?.id, "tt1:1:3")
        XCTAssertNil(guide.following("tt1:1:4"), "après le dernier épisode, pas de bascule vers les hors-série")
    }

    func testSeriesWithoutAnyReleasedEpisodeHasNothingToPlay() {
        let guide = SeriesGuide(videos: [video(1, 1, "2027-03-01T00:00:00.000Z")], state: nil, now: now)
        XCTAssertNil(guide.target)
        XCTAssertEqual(guide.nextUpcoming?.id, "tt1:1:1")
    }

    // MARK: Champ « watched » du compte

    func testWatchedFieldDecodesBits() {
        // Bits 1,1,1,0,0,1 compressés avec zlib (Python), ancre = 6e épisode.
        let ids = (1...10).map { "tt1:1:\($0)" }
        XCTAssertEqual(WatchedField.watchedIds(field: "tt1:1:6:6:eJxTZwAAAFAAKA==", orderedIds: ids),
                       ["tt1:1:1", "tt1:1:2", "tt1:1:3", "tt1:1:6"])
    }

    func testWatchedFieldFollowsItsAnchorWhenEpisodesAreAdded() {
        // Un épisode ajouté en tête depuis l'enregistrement : tout se décale d'un rang.
        let ids = ["tt1:1:0"] + (1...10).map { "tt1:1:\($0)" }
        XCTAssertEqual(WatchedField.watchedIds(field: "tt1:1:6:6:eJxTZwAAAFAAKA==", orderedIds: ids),
                       ["tt1:1:1", "tt1:1:2", "tt1:1:3", "tt1:1:6"])
    }

    func testWatchedFieldIgnoresGarbage() {
        XCTAssertTrue(WatchedField.watchedIds(field: nil, orderedIds: ["a"]).isEmpty)
        XCTAssertTrue(WatchedField.watchedIds(field: "a:b", orderedIds: ["a"]).isEmpty)
        XCTAssertTrue(WatchedField.watchedIds(field: "a:1:pas du base64 !", orderedIds: ["a"]).isEmpty)
    }
}
