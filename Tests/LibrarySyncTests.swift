import XCTest
@testable import StremioTV

private typealias LibraryItem = StremioTV.LibraryItem

/// Écritures sur le compte Stremio, contre un faux compte en mémoire. Le compte
/// est partagé avec les autres apps : rien de ce qu'il contient ne doit se perdre.
@MainActor
final class LibrarySyncTests: XCTestCase {
    private var key: String? = "clé-de-test"

    override func setUp() async throws { FakeAccount.reset() }

    private func makeStore() -> LibraryStore {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeAccount.self]
        return LibraryStore(api: StremioAPIClient(session: URLSession(configuration: configuration)),
                            authKey: { [weak self] in self?.key })
    }

    private func film(offset: Int = 0, duration: Int = 100_000) -> [String: Any] {
        [
            "_id": "tt1", "name": "Film", "type": "movie", "poster": "https://image.stub/1.jpg",
            "removed": false, "temp": false, "_ctime": "2026-01-01T00:00:00.000Z", "_mtime": "2026-06-01T00:00:00.000Z",
            "behaviorHints": ["defaultVideoId": "tt1", "hasScheduledVideos": false, "autre": [1, 2.5, "x"]],
            "state": [
                "lastWatched": "2026-06-01T00:00:00.000Z", "timeWatched": 0, "timeOffset": offset,
                "overallTimeWatched": 5000, "timesWatched": 3, "flaggedWatched": 0, "duration": duration,
                "video_id": "tt1", "watched": "tt1:1:eJxjBAAAAgAC", "noNotif": true, "futur": ["a": 1],
            ],
        ]
    }

    private func watch(_ store: LibraryStore, _ offset: UInt64, duration: UInt64 = 100_000) async {
        await store.recordProgress(metaId: "tt1", type: "movie", name: "Film", poster: nil,
                                   videoId: "tt1", timeOffsetMs: offset, durationMs: duration)
    }

    private func state(_ id: String) -> [String: Any] { FakeAccount.items[id]?["state"] as? [String: Any] ?? [:] }

    // MARK: Ne rien perdre

    /// Bibliothèque pas encore arrivée : l'app envoyait un élément vierge, qui
    /// remplaçait celui du compte.
    func testWritingBeforeTheLibraryIsLoadedKeepsWhatTheAccountHolds() async {
        FakeAccount.items["tt1"] = film()
        await watch(makeStore(), 20_000)

        let sent = FakeAccount.items["tt1"]!
        XCTAssertEqual(FakeAccount.puts, 1)
        XCTAssertEqual(sent["removed"] as? Bool, false, "le film reste dans la bibliothèque")
        XCTAssertEqual(sent["temp"] as? Bool, false)
        XCTAssertEqual(sent["poster"] as? String, "https://image.stub/1.jpg")
        XCTAssertEqual(sent["_ctime"] as? String, "2026-01-01T00:00:00.000Z")
        XCTAssertEqual(sent["behaviorHints"] as? NSDictionary, film()["behaviorHints"] as? NSDictionary)
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 20_000)
        XCTAssertEqual(state("tt1")["timesWatched"] as? Int, 3)
        XCTAssertEqual(state("tt1")["watched"] as? String, "tt1:1:eJxjBAAAAgAC")
        XCTAssertEqual(state("tt1")["noNotif"] as? Bool, true)
        XCTAssertEqual(state("tt1")["futur"] as? NSDictionary, ["a": 1])
    }

    func testNothingIsSentWhenTheAccountCannotBeRead() async {
        FakeAccount.items["tt1"] = film()
        FakeAccount.failsReads = true
        let store = makeStore()
        await store.refresh()
        await watch(store, 20_000)
        await store.setSaved(metaId: "tt1", type: "movie", name: "Film", poster: nil, saved: false)
        XCTAssertEqual(FakeAccount.puts, 0)
        XCTAssertTrue(store.hasLoaded)
    }

    func testProgressMadeOnAnotherDeviceIsNotOverwritten() async {
        FakeAccount.items["tt1"] = film(offset: 10_000)
        let store = makeStore()
        await store.refresh()
        FakeAccount.items["tt1"] = film(offset: 60_000)      // regardé ailleurs
        await store.setSaved(metaId: "tt1", type: "movie", name: "Film", poster: nil, saved: true)
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 60_000)
    }

    func testRefusedWriteIsFollowedByAFreshRead() async {
        FakeAccount.items["tt1"] = film()
        let store = makeStore()
        await store.refresh()
        FakeAccount.refusesWrites = true
        await watch(store, 20_000)
        FakeAccount.refusesWrites = false
        let reads = FakeAccount.reads
        await watch(store, 40_000)
        XCTAssertEqual(FakeAccount.reads, reads + 1)
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 40_000)
    }

    /// Sortie de veille sans réseau : l'app ignore qu'un film est à 1 h 20, le
    /// lance au début, puis découvre la vraie position au premier envoi.
    func testUnknownPositionFoundOnTheAccountIsKept() async throws {
        FakeAccount.items["tt1"] = film(offset: 80_000)
        FakeAccount.failsReads = true
        let store = makeStore()
        await store.refresh()
        let session = try await play(store)
        FakeAccount.failsReads = false
        session.playerDidProgress(videoId: "tt1", offset: 20_000, duration: 100_000)
        try await eventually { FakeAccount.reads == 2 && store.item(for: "tt1")?.state.timeOffset == 80_000 }
        XCTAssertEqual(FakeAccount.puts, 0)
        session.playerDidProgress(videoId: "tt1", offset: 84_000, duration: 100_000)
        try await eventually { self.state("tt1")["timeOffset"] as? Int == 84_000 }
    }

    func testOpeningATitleReadsItWhenTheLibraryCouldNotBe() async {
        FakeAccount.items["tt1"] = film(offset: 80_000)
        FakeAccount.failsReads = true
        let store = makeStore()
        await store.refresh()
        XCTAssertFalse(store.isRead("tt1"))
        FakeAccount.failsReads = false
        await store.ensureRead("tt1")
        XCTAssertEqual(store.item(for: "tt1")?.state.timeOffset, 80_000)
    }

    /// Saison cochée depuis le téléphone pendant que la télé lit un épisode.
    func testChangesMadeElsewhereDuringPlaybackSurvive() async {
        FakeAccount.items["tt1"] = film()
        let store = makeStore()
        await store.refresh()
        await watch(store, 20_000)
        var changed = FakeAccount.items["tt1"]!
        var changedState = state("tt1")
        changedState["watched"] = "coché ailleurs"
        changed["state"] = changedState
        changed["_mtime"] = "2099-01-01T00:00:00.000Z"
        FakeAccount.items["tt1"] = changed
        await watch(store, 40_000)
        XCTAssertEqual(state("tt1")["watched"] as? String, "coché ailleurs")
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 40_000)
    }

    /// Réécrire un champ qu'on n'a pas su lire reviendrait à l'effacer.
    func testUnreadableItemIsNeverRewritten() async {
        var item = film()
        var itemState = item["state"] as! [String: Any]
        itemState["overallTimeWatched"] = "beaucoup"
        item["state"] = itemState
        FakeAccount.items["tt1"] = item
        FakeAccount.items["tt3"] = ["_id": 3]
        FakeAccount.items["tt4"] = ["_id": "tt4", "name": "Autre", "type": "movie", "_mtime": "2026-01-01T00:00:00Z"]
        let store = makeStore()
        await store.refresh()
        XCTAssertEqual(Set(store.items.map(\.id)), ["tt1", "tt4"], "un élément illisible n'empêche pas les autres")
        await watch(store, 20_000)
        await store.setSaved(metaId: "tt3", type: "movie", name: "Film", poster: nil, saved: true)
        XCTAssertEqual(FakeAccount.puts, 0)
    }

    func testAnotherAccountStartsFromNothing() async {
        FakeAccount.items["tt1"] = film(offset: 50_000)
        let store = makeStore()
        await store.refresh()
        await watch(store, 60_000)
        store.clear()
        key = "autre-compte"
        FakeAccount.items = [:]
        await watch(store, 20_000)
        XCTAssertEqual(state("tt1")["timesWatched"] as? Int, 0)
        XCTAssertEqual(FakeAccount.items["tt1"]?["temp"] as? Bool, true)
    }

    /// Une clé peut rester dans le Trousseau alors qu'on navigue sans compte.
    func testGuestNeverTouchesTheAccount() async {
        FakeAccount.items["tt1"] = film()
        let store = makeStore()
        store.usesAccount = false
        await store.refresh()
        await watch(store, 20_000)
        XCTAssertEqual(FakeAccount.puts + FakeAccount.reads, 0)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testUnknownTitleIsCreatedOutsideTheLibrary() async {
        let store = makeStore()
        await watch(store, 20_000)
        XCTAssertEqual(FakeAccount.items["tt1"]?["removed"] as? Bool, true)
        XCTAssertEqual(FakeAccount.items["tt1"]?["temp"] as? Bool, true)
        XCTAssertEqual(store.continueWatching.map(\.id), ["tt1"])
    }

    /// Retiré de la bibliothèque puis regardé : doit revenir dans « Reprendre ».
    func testRemovedTitleBecomesTemporaryWhenWatched() async {
        var item = film()
        item["removed"] = true
        FakeAccount.items["tt1"] = item
        let store = makeStore()
        await watch(store, 20_000)
        XCTAssertEqual(FakeAccount.items["tt1"]?["temp"] as? Bool, true)
        XCTAssertEqual(store.continueWatching.map(\.id), ["tt1"])
    }

    // MARK: « Vu », selon les règles de Stremio

    func testFilmCountsAsWatchedOnceAfterSeventyPercent() async {
        FakeAccount.items["tt1"] = film()
        let store = makeStore()
        for offset in stride(from: 20_000, through: 60_000, by: 20_000) { await watch(store, UInt64(offset)) }
        XCTAssertEqual(state("tt1")["flaggedWatched"] as? Int, 0)
        await watch(store, 80_000)
        await watch(store, 100_000)
        XCTAssertEqual(state("tt1")["flaggedWatched"] as? Int, 1)
        XCTAssertEqual(state("tt1")["timesWatched"] as? Int, 4)
        XCTAssertEqual(state("tt1")["overallTimeWatched"] as? Int, 105_000)
    }

    func testSkippingToTheEndDoesNotCountAsWatched() async {
        FakeAccount.items["tt1"] = film()
        let store = makeStore()
        await watch(store, 10_000)
        await watch(store, 95_000)
        XCTAssertEqual(state("tt1")["flaggedWatched"] as? Int, 0)
        XCTAssertEqual(state("tt1")["timesWatched"] as? Int, 3)
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 95_000)
    }

    private let videos = [(1, 1), (1, 2), (0, 1), (1, 3)].map { (season: Int, episode: Int) in
        MetaVideo(id: "tt2:\(season):\(episode)", title: nil, season: season, episode: episode, released: nil, thumbnail: nil)
    }

    private func watchEpisode(_ store: LibraryStore, _ id: String, videos: [MetaVideo]) async {
        for offset in stride(from: UInt64(0), through: 100_000, by: 20_000) {
            await store.recordProgress(metaId: "tt2", type: "series", name: "Série", poster: nil,
                                       videoId: id, timeOffsetMs: offset, durationMs: 100_000, videos: videos)
        }
    }

    func testWatchedEpisodesAreTickedOneByOne() async throws {
        let store = makeStore()
        await watchEpisode(store, "tt2:1:1", videos: videos)
        await watchEpisode(store, "tt2:1:3", videos: videos)
        let field = try XCTUnwrap(state("tt2")["watched"] as? String)
        XCTAssertTrue(field.hasPrefix("tt2:1:3:4:"), "ancre : dernier épisode vu et son rang, hors-série compté en premier")
        XCTAssertEqual(WatchedField.watchedIds(field: field, orderedIds: WatchedField.order(videos)), ["tt2:1:1", "tt2:1:3"])
        XCTAssertEqual(state("tt2")["timesWatched"] as? Int, 2)
    }

    /// Sans la liste des épisodes, impossible de cocher : l'épisode ne doit pas
    /// être déclaré vu à moitié.
    func testEpisodeIsLeftUntouchedWithoutTheEpisodeList() async {
        let store = makeStore()
        await watchEpisode(store, "tt2:1:1", videos: [])
        XCTAssertNil(state("tt2")["watched"])
        XCTAssertEqual(state("tt2")["flaggedWatched"] as? Int, 0)
    }

    /// Exemple des tests officiels (`stremio-watched-bitfield`).
    func testOfficialWatchedFieldSurvivesAChange() throws {
        let videos = (1...9).map { (episode: Int) in
            MetaVideo(id: "tt2934286:1:\(episode)", title: nil, season: 1, episode: episode, released: nil, thumbnail: nil)
        }
        let official = "tt2934286:1:5:5:eJyTZwAAAEAAIA=="
        let ids = WatchedField.order(videos)
        let before = WatchedField.watchedIds(field: official, orderedIds: ids)
        XCTAssertTrue(before.contains("tt2934286:1:5"))
        XCTAssertFalse(before.contains("tt2934286:1:6"))
        XCTAssertEqual(WatchedField.marking("tt2934286:1:5", in: official, videos: videos), official)
        let changed = try XCTUnwrap(WatchedField.marking("tt2934286:1:6", in: official, videos: videos))
        XCTAssertEqual(WatchedField.watchedIds(field: changed, orderedIds: ids), before.union(["tt2934286:1:6"]))
    }

    func testUnreadableWatchedFieldIsNeverReplaced() {
        XCTAssertNil(WatchedField.marking("tt2:1:1", in: "tt2:9:9:40:eJyTZwAAAEAAIA==", videos: videos))
        XCTAssertNil(WatchedField.marking("tt2:1:1", in: "illisible", videos: videos))
        XCTAssertNotNil(WatchedField.marking("tt2:1:1", in: "undefined:1:eJwDAAAAAAE=", videos: videos))
    }

    // MARK: Séance de lecture

    private func play(_ store: LibraryStore, resumeMs: UInt64 = 0) async throws -> PlaybackSession {
        let meta = try JSONDecoder().decode(MetaDetail.self, from: Data(#"{"id":"tt1","type":"movie","name":"Film"}"#.utf8))
        let stream = try JSONDecoder().decode(StreamItem.self, from: Data(#"{"url":"https://video.stub/a.mp4","name":"A"}"#.utf8))
        let session = PlaybackSession(meta: meta, video: nil, resumeMs: resumeMs, stream: stream, addons: [], library: store)
        session.start()
        try await eventually { session.request != nil }
        return session
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    /// Le lecteur annonce encore sa position en disparaissant.
    func testFinishedFilmDoesNotComeBackToContinueWatching() async throws {
        FakeAccount.items["tt1"] = film()
        let store = makeStore()
        let session = try await play(store)
        session.playerDidProgress(videoId: "tt1", offset: 95_000, duration: 100_000)
        session.close()
        session.playerDidProgress(videoId: "tt1", offset: 96_000, duration: 100_000)
        try await eventually { self.state("tt1")["timeOffset"] as? Int == 0 && FakeAccount.puts == 2 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 0)
        XCTAssertTrue(store.continueWatching.isEmpty)
    }

    func testLastPositionIsKeptWhenLeavingMidFilm() async throws {
        FakeAccount.items["tt1"] = film()
        let session = try await play(makeStore())
        session.playerDidProgress(videoId: "tt1", offset: 40_000, duration: 100_000)
        session.close()
        session.playerDidProgress(videoId: "tt1", offset: 52_000, duration: 100_000)
        try await eventually { self.state("tt1")["timeOffset"] as? Int == 52_000 }
    }

    /// Clips d'erreur des add-ons debrid : 30 s pile (mesuré sur Torrentio).
    func testDebridMessageIsNotTakenForTheTitle() {
        func request(resume: UInt64 = 0, expected: UInt64?) -> PlaybackRequest {
            PlaybackRequest(url: URL(string: "https://video.stub/a.mp4")!, metaId: "tt1", type: "series", name: "", poster: nil,
                            videoId: "tt1:1:1", resumeOffsetMs: resume, subtitles: [], expectedMs: expected)
        }
        XCTAssertTrue(request(expected: 45 * 60_000).isPlaceholder(durationMs: 30_000))
        XCTAssertTrue(request(expected: nil).isPlaceholder(durationMs: 30_000))
        XCTAssertTrue(request(resume: 30 * 60_000, expected: nil).isPlaceholder(durationMs: 120_000))
        XCTAssertTrue(request(expected: 30_000).isPlaceholder(durationMs: 30_000), "durée faussée par un ancien clip")
        XCTAssertFalse(request(expected: 45 * 60_000).isPlaceholder(durationMs: 0), "durée pas encore connue")
        XCTAssertFalse(request(expected: 45 * 60_000).isPlaceholder(durationMs: 44 * 60_000))
        XCTAssertFalse(request(expected: 3 * 60_000).isPlaceholder(durationMs: 110_000), "vrai court métrage")
        XCTAssertFalse(request(resume: 20 * 60_000, expected: nil).isPlaceholder(durationMs: 45 * 60_000))
    }

    func testDebridMessageLeavesTheAccountAloneAndIsExplained() async throws {
        FakeAccount.items["tt1"] = film(offset: 40_000)
        let store = makeStore()
        await store.refresh()
        let session = try await play(store, resumeMs: 40_000)
        session.playerDidGetPlaceholder()
        XCTAssertEqual(session.phase, .failed(.notReady))
        session.close()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(FakeAccount.puts, 0)
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 40_000)
    }

    func testRuntimeFormatsAreUnderstood() {
        XCTAssertEqual(DurationLabel.milliseconds("142 min"), 142 * 60_000)
        XCTAssertEqual(DurationLabel.milliseconds("2h 22min"), 142 * 60_000)
        XCTAssertEqual(DurationLabel.milliseconds("2 h"), 120 * 60_000)
        XCTAssertEqual(DurationLabel.milliseconds("45"), 45 * 60_000)
        XCTAssertNil(DurationLabel.milliseconds("inconnue"))
        XCTAssertEqual(DurationLabel.runtime("1h 05min"), "1 h 05")
    }

    func testEpisodeKnownOnlyByTheAccountCanBeResumed() {
        let state = LibraryItemState(timeOffset: 60_000, duration: 100_000, videoId: "tt1:2:5")
        let video = MetaVideo(inProgress: state)
        XCTAssertEqual(video?.id, "tt1:2:5")
        XCTAssertEqual(video?.season, 2)
        XCTAssertEqual(video?.episode, 5)
        XCTAssertNil(MetaVideo(inProgress: LibraryItemState(timeOffset: 1, videoId: "tt1:2:5")))
    }

    func testCutStreamIsRetriedOnceAtTheSamePosition() async throws {
        FakeAccount.items["tt1"] = film()
        let session = try await play(makeStore())
        let first = session.request?.id
        session.playerDidProgress(videoId: "tt1", offset: 40_000, duration: 100_000)
        session.playerDidFail()
        XCTAssertEqual(session.phase, .playing)
        XCTAssertNotEqual(session.request?.id, first)
        XCTAssertEqual(session.request?.resumeOffsetMs, 40_000)
        session.playerDidProgress(videoId: "tt1", offset: 41_000, duration: 100_000)
        session.playerDidFail()
        XCTAssertEqual(session.phase, .failed(.allFailed))
        try await eventually { FakeAccount.puts == 2 && self.state("tt1")["timeOffset"] as? Int == 41_000 }
    }
}

/// Faux compte Stremio : `datastoreGet` et `datastorePut` en mémoire.
private final class FakeAccount: URLProtocol {
    nonisolated(unsafe) static var items: [String: [String: Any]] = [:]
    nonisolated(unsafe) static var reads = 0
    nonisolated(unsafe) static var puts = 0
    nonisolated(unsafe) static var failsReads = false
    nonisolated(unsafe) static var refusesWrites = false

    static func reset() { items = [:]; reads = 0; puts = 0; failsReads = false; refusesWrites = false }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let request = request
        DispatchQueue.main.async { self.answer(request) }
    }

    private func answer(_ request: URLRequest) {
        guard let url = request.url, let body = Self.body(of: request) else { return }
        var status = 200
        var reply: [String: Any] = [:]
        if url.lastPathComponent == "datastoreGet" {
            Self.reads += 1
            let ids = body["ids"] as? [String] ?? []
            let wantsAll = body["all"] as? Bool ?? false
            if Self.failsReads { status = 503 }
            reply["result"] = wantsAll ? Array(Self.items.values) : ids.compactMap { Self.items[$0] }
        } else if Self.refusesWrites {
            reply["error"] = ["message": "refusé", "code": 0]
        } else {
            Self.puts += 1
            for item in body["changes"] as? [[String: Any]] ?? [] {
                if let id = item["_id"] as? String { Self.items[id] = item }
            }
            reply["result"] = ["success": true]
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: reply)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    /// URLSession transmet le corps sous forme de flux.
    private static func body(of request: URLRequest) -> [String: Any]? {
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data(), chunk = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&chunk, maxLength: chunk.count), count > 0 { data.append(contentsOf: chunk[..<count]) }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
