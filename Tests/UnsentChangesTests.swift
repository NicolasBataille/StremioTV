import XCTest
@testable import StremioTV

private typealias LibraryItem = StremioTV.LibraryItem

/// Ce qui est fait sans réseau doit arriver sur le compte, sans effacer ce qui a
/// été fait ailleurs entre-temps.
@MainActor
final class UnsentChangesTests: XCTestCase {
    private var key: String? = "clé-de-test"
    private var defaults: UserDefaults!
    private static let suite = "tests.unsent"

    override func setUp() async throws {
        StubAccount.reset()
        defaults = UserDefaults(suiteName: Self.suite)
        defaults.removePersistentDomain(forName: Self.suite)
    }

    /// Un nouveau magasin = un redémarrage de l'app : seul le journal survit.
    private func makeStore() -> LibraryStore {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubAccount.self]
        return LibraryStore(api: StremioAPIClient(session: URLSession(configuration: configuration)),
                            authKey: { [weak self] in self?.key }, unsent: UnsentChanges(defaults: defaults))
    }

    private func put(_ id: String, _ type: String, mtime: String = "2026-06-01T00:00:00.000Z", inLibrary: Bool = true,
                     _ state: [String: Any] = [:]) {
        StubAccount.items[id] = ["_id": id, "name": "Titre", "type": type, "removed": !inLibrary, "temp": false,
                                 "_ctime": "2026-01-01T00:00:00.000Z", "_mtime": mtime, "state": state]
    }
    private func state(_ id: String) -> [String: Any] { StubAccount.items[id]?["state"] as? [String: Any] ?? [:] }

    private func watchFilm(_ store: LibraryStore, _ offsets: [UInt64], keepingPlace: Bool = false) async {
        for offset in offsets {
            await store.recordProgress(metaId: "tt1", type: "movie", name: "Film", poster: nil, videoId: "tt1",
                                       timeOffsetMs: offset, durationMs: 200_000, keepingPlace: keepingPlace)
        }
    }

    private let videos = (1...4).map { (episode: Int) in
        MetaVideo(id: "tt2:1:\(episode)", title: nil, season: 1, episode: episode, released: nil, thumbnail: nil)
    }
    private func watchEpisode(_ store: LibraryStore, _ episode: Int, upTo end: UInt64 = 200_000) async {
        for offset in stride(from: UInt64(20_000), through: end, by: 20_000) {
            await store.recordProgress(metaId: "tt2", type: "series", name: "Série", poster: nil, videoId: "tt2:1:\(episode)",
                                       timeOffsetMs: offset, durationMs: 200_000, videos: videos)
        }
    }
    private var watchedOnAccount: Set<String> {
        WatchedField.watchedIds(field: state("tt2")["watched"] as? String, orderedIds: WatchedField.order(videos))
    }

    // MARK: Le but

    func testFilmWatchedOfflineReachesTheAccountAfterARestart() async {
        put("tt1", "movie", ["timeOffset": 20_000, "duration": 200_000, "video_id": "tt1", "timesWatched": 2, "futur": "gardé"])
        let store = makeStore()
        await store.refresh()
        StubAccount.isOffline = true
        await watchFilm(store, Array(stride(from: 40_000, through: 180_000, by: 20_000)))
        XCTAssertEqual(StubAccount.puts, 0)

        StubAccount.isOffline = false
        let restarted = makeStore()
        await restarted.refresh()
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 180_000)
        XCTAssertEqual(state("tt1")["timeWatched"] as? Int, 160_000)
        XCTAssertEqual(state("tt1")["timesWatched"] as? Int, 3, "vu à plus de 70 % sans réseau : compté une fois")
        XCTAssertEqual(state("tt1")["futur"] as? String, "gardé")
        XCTAssertEqual(StubAccount.puts, 1, "un seul envoi pour tout le film")
        XCTAssertEqual(restarted.item(for: "tt1")?.state.timeOffset, 180_000)

        await makeStore().refresh()
        XCTAssertEqual(StubAccount.puts, 1, "rien ne part deux fois")
    }

    func testWhatWasWatchedOfflineStaysVisibleAfterARestart() async {
        StubAccount.isOffline = true
        await watchFilm(makeStore(), [20_000, 40_000])
        let restarted = makeStore()
        await restarted.refresh()
        XCTAssertEqual(restarted.continueWatching.map(\.id), ["tt1"])
        XCTAssertEqual(restarted.item(for: "tt1")?.state.timeOffset, 40_000)
    }

    func testSeriesWatchedOfflineTicksEpisodesAndMovesOn() async {
        let store = makeStore()
        await watchEpisode(store, 1)
        StubAccount.isOffline = true
        await watchEpisode(store, 2)
        await store.finishPlayback(metaId: "tt2", videoId: "tt2:1:2", next: videos[2])
        await watchEpisode(store, 3, upTo: 60_000)
        StubAccount.isOffline = false
        await makeStore().refresh()
        XCTAssertEqual(watchedOnAccount, ["tt2:1:1", "tt2:1:2"])
        XCTAssertEqual(state("tt2")["video_id"] as? String, "tt2:1:3")
        XCTAssertEqual(state("tt2")["timeOffset"] as? Int, 60_000)
        XCTAssertEqual(state("tt2")["timesWatched"] as? Int, 2)
    }

    /// Le réseau revient pendant que l'app est ouverte : rien à faire à la main.
    func testUnsentChangesLeaveWithTheNextOne() async {
        put("tt1", "movie")
        let store = makeStore()
        await store.refresh()
        StubAccount.isOffline = true
        await watchFilm(store, [20_000])
        await store.setSaved(metaId: "tt1", type: "movie", name: "Film", poster: nil, saved: false)
        StubAccount.isOffline = false
        await store.refreshIfStale()
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 20_000)
        XCTAssertEqual(StubAccount.items["tt1"]?["removed"] as? Bool, true)
    }

    // MARK: Ne rien écraser

    func testLaterViewingElsewhereWins() async {
        put("tt1", "movie", ["timeOffset": 10_000, "duration": 200_000, "video_id": "tt1"])
        let store = makeStore()
        await store.refresh()
        StubAccount.isOffline = true
        await watchFilm(store, [20_000, 40_000])
        StubAccount.isOffline = false
        put("tt1", "movie", mtime: "2099-01-01T00:00:00.000Z", ["timeOffset": 150_000, "duration": 200_000, "video_id": "tt1"])
        await makeStore().refresh()
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 150_000)
        XCTAssertEqual(StubAccount.puts, 0)
    }

    /// Épisode 2 vu dans l'avion, épisode 4 commencé à la maison avant que le
    /// téléphone ait pu parler au compte : on garde les deux.
    func testEpisodeSeenOfflineIsTickedEvenIfTheSeriesMovedOnElsewhere() async throws {
        let store = makeStore()
        await watchEpisode(store, 1)
        StubAccount.isOffline = true
        await watchEpisode(store, 2)
        StubAccount.isOffline = false
        var moved = state("tt2")
        moved["video_id"] = "tt2:1:4"
        moved["timeOffset"] = 90_000
        put("tt2", "series", mtime: "2099-01-01T00:00:00.000Z", moved)
        await makeStore().refresh()
        XCTAssertEqual(watchedOnAccount, ["tt2:1:1", "tt2:1:2"])
        XCTAssertEqual(state("tt2")["video_id"] as? String, "tt2:1:4")
        XCTAssertEqual(state("tt2")["timeOffset"] as? Int, 90_000)
    }

    /// Accepté par le compte, mais la réponse s'est perdue.
    func testLostReplyIsNotCountedTwice() async {
        put("tt1", "movie", ["timeOffset": 0, "duration": 200_000, "video_id": "tt1"])
        let store = makeStore()
        await store.refresh()
        StubAccount.losesReplies = true
        await watchFilm(store, [20_000])
        StubAccount.losesReplies = false
        XCTAssertEqual(state("tt1")["timeWatched"] as? Int, 20_000)
        let sent = StubAccount.puts
        await makeStore().refresh()
        XCTAssertEqual(StubAccount.puts, sent)
        XCTAssertEqual(state("tt1")["timeWatched"] as? Int, 20_000)
    }

    /// Lancé au début faute de connaître la position : elle ne doit pas reculer.
    func testUnknownPositionIsNotLostOffline() async {
        put("tt1", "movie", ["timeOffset": 150_000, "duration": 200_000, "video_id": "tt1"])
        StubAccount.isOffline = true
        await watchFilm(makeStore(), [20_000, 40_000], keepingPlace: true)
        StubAccount.isOffline = false
        await makeStore().refresh()
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 150_000)
    }

    func testLibraryChangeMadeOfflineRespectsWhatHappenedElsewhere() async {
        put("tt1", "movie", inLibrary: false)
        put("tt3", "movie", inLibrary: true)
        let store = makeStore()
        await store.refresh()
        StubAccount.isOffline = true
        await store.setSaved(metaId: "tt1", type: "movie", name: "Film", poster: nil, saved: true)
        await store.setSaved(metaId: "tt3", type: "movie", name: "Film", poster: nil, saved: false)
        StubAccount.isOffline = false
        // Regardés ailleurs depuis : la date a changé, pas la bibliothèque.
        put("tt1", "movie", mtime: "2099-01-01T00:00:00.000Z", inLibrary: false, ["timeOffset": 5_000])
        put("tt3", "movie", mtime: "2099-01-01T00:00:00.000Z", inLibrary: true, ["timeOffset": 5_000])
        await makeStore().refresh()
        XCTAssertEqual(StubAccount.items["tt1"]?["removed"] as? Bool, false)
        XCTAssertEqual(StubAccount.items["tt3"]?["removed"] as? Bool, true)
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 5_000)
    }

    /// Vu dans l'avion, puis ajouté à la bibliothèque depuis un autre appareil :
    /// la date du titre a changé, pas sa position.
    func testFilmAddedElsewhereKeepsThePositionReachedOffline() async {
        let before: [String: Any] = ["timeOffset": 10_000, "duration": 200_000, "video_id": "tt1",
                                     "lastWatched": "2026-05-01T00:00:00.000Z"]
        for hasReadAccount in [true, false] {
            StubAccount.isOffline = false
            defaults.removePersistentDomain(forName: Self.suite)
            put("tt1", "movie", inLibrary: false, before)
            let store = makeStore()
            if hasReadAccount { await store.refresh() }
            StubAccount.isOffline = true
            await watchFilm(store, [30_000, 50_000, 70_000])
            StubAccount.isOffline = false
            put("tt1", "movie", mtime: "2099-01-01T00:00:00.000Z", inLibrary: true, before)
            await makeStore().refresh()
            XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 70_000, "compte lu avant : \(hasReadAccount)")
            XCTAssertEqual(StubAccount.items["tt1"]?["removed"] as? Bool, false)
        }
    }

    /// Terminé ou retiré de « Reprendre » ailleurs : il n'y revient pas.
    func testFilmClearedElsewhereDoesNotComeBack() async {
        StubAccount.isOffline = true
        await watchFilm(makeStore(), [30_000, 50_000])
        StubAccount.isOffline = false
        put("tt1", "movie", mtime: "2099-01-01T00:00:00.000Z",
            ["timeOffset": 0, "duration": 200_000, "video_id": "tt1", "lastWatched": "2026-05-01T00:00:00.000Z"])
        await makeStore().refresh()
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 0)
    }

    /// Déjà vu autrefois (position à zéro), commencé dans l'avion, puis terminé le
    /// soir sur la télé : la position est de nouveau zéro, mais il a été regardé depuis.
    func testFilmFinishedElsewhereAfterwardsDoesNotComeBack() async {
        put("tt1", "movie", ["timeOffset": 0, "duration": 200_000, "video_id": "tt1", "lastWatched": "2026-05-01T00:00:00.000Z"])
        let store = makeStore()
        await store.refresh()
        StubAccount.isOffline = true
        await watchFilm(store, [20_000, 40_000])
        StubAccount.isOffline = false
        put("tt1", "movie", mtime: "2099-01-01T00:00:00.000Z",
            ["timeOffset": 0, "duration": 200_000, "video_id": "tt1", "lastWatched": "2099-01-01T00:00:00.000Z"])
        await makeStore().refresh()
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 0)
        XCTAssertEqual(state("tt1")["lastWatched"] as? String, "2099-01-01T00:00:00.000Z")
    }

    /// À la fermeture, position et « terminé » partent à la suite. App coupée entre
    /// les deux : notre propre envoi ne doit pas faire passer « terminé » pour dépassé.
    func testEndIsNotLostWhenOnlyThePositionWentThrough() async {
        put("tt1", "movie", ["timeOffset": 170_000, "duration": 200_000, "video_id": "tt1"])
        let store = makeStore()
        await store.refresh()
        StubAccount.acceptedPuts = 1
        let position = Task { await watchFilm(store, [190_000]) }
        while UnsentChanges(defaults: defaults).isEmpty { await Task.yield() }       // « terminé » suit, pendant l'envoi
        await store.finishPlayback(metaId: "tt1", videoId: "tt1", next: nil)
        await position.value
        XCTAssertEqual(UnsentChanges(defaults: defaults).all.count, 1, "seul « terminé » attend encore")
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 190_000)
        StubAccount.acceptedPuts = .max
        await makeStore().refresh()
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 0, "le film quitte « Reprendre »")
    }

    /// Lancé depuis « Téléchargements » sans réseau : la liste des épisodes
    /// manque, elle est demandée au moment de l'envoi.
    func testDownloadedEpisodeSeenOfflineIsTicked() async {
        StubAccount.isOffline = true
        let store = makeStore()
        for offset in stride(from: UInt64(20_000), through: 200_000, by: 20_000) {
            await store.recordProgress(metaId: "tt2", type: "series", name: "Série", poster: nil, videoId: "tt2:1:2",
                                       timeOffsetMs: offset, durationMs: 200_000)
        }
        StubAccount.isOffline = false
        let restarted = makeStore()
        let order = WatchedField.order(videos)
        restarted.loadEpisodes = { $0 == "tt2" ? order : [] }
        await restarted.refresh()
        XCTAssertEqual(watchedOnAccount, ["tt2:1:2"])
    }

    /// Le réseau revient pendant la lecture, la liste des épisodes après trois
    /// essais seulement : rien ne part sans elle, puis l'épisode est coché.
    func testDownloadedEpisodeIsTickedWhenTheNetworkReturnsMidway() async {
        let store = makeStore()
        let order = WatchedField.order(videos)
        var attempts = 0
        store.loadEpisodes = { _ in attempts += 1; return attempts < 3 ? [] : order }
        for offset in stride(from: UInt64(20_000), through: 200_000, by: 20_000) {
            StubAccount.isOffline = offset < 120_000
            await store.recordProgress(metaId: "tt2", type: "series", name: "Série", poster: nil, videoId: "tt2:1:2",
                                       timeOffsetMs: offset, durationMs: 200_000)
        }
        XCTAssertEqual(watchedOnAccount, ["tt2:1:2"])
        XCTAssertEqual(attempts, 3, "une fois trouvée, elle n'est plus demandée")
        XCTAssertEqual(state("tt2")["timeOffset"] as? Int, 200_000)
    }

    /// Add-on disparu : la position part quand même.
    func testUnknownEpisodesDoNotBlockThePosition() async {
        let store = makeStore()
        store.loadEpisodes = { _ in [] }
        for offset in stride(from: UInt64(20_000), through: 100_000, by: 20_000) {
            await store.recordProgress(metaId: "tt2", type: "series", name: "Série", poster: nil, videoId: "tt2:1:2",
                                       timeOffsetMs: offset, durationMs: 200_000)
        }
        XCTAssertEqual(state("tt2")["timeOffset"] as? Int, 100_000)
    }

    // MARK: Comptes

    /// Un compte muet ne retient pas la personne qui se déconnecte.
    func testLeavingDoesNotWaitForASilentAccount() async {
        StubAccount.isOffline = true
        let store = makeStore()
        await watchFilm(store, [20_000])
        await watchEpisode(store, 1, upTo: 20_000)
        StubAccount.isOffline = false
        StubAccount.isSilent = true
        let start = Date()
        await store.sendBeforeLeaving(within: .milliseconds(300))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testNothingPassesFromOneAccountToAnother() async {
        StubAccount.isOffline = true
        let store = makeStore()
        await watchFilm(store, [20_000])
        store.clear()
        key = "autre-compte"
        StubAccount.isOffline = false
        await store.refresh()
        await makeStore().refresh()
        XCTAssertEqual(StubAccount.puts, 0)
    }

    func testGuestModeKeepsTheJournalButSendsNothing() async {
        StubAccount.isOffline = true
        let store = makeStore()
        await watchFilm(store, [20_000])
        store.usesAccount = false
        store.clear(keepingUnsent: true)
        StubAccount.isOffline = false
        await store.refresh()
        XCTAssertEqual(StubAccount.puts, 0)
        XCTAssertTrue(store.items.isEmpty)
        await makeStore().refresh()
        XCTAssertEqual(state("tt1")["timeOffset"] as? Int, 20_000)
    }

    /// Une soirée entière sans réseau ne doit pas faire enfler les préférences.
    func testJournalStaysSmall() async {
        StubAccount.isOffline = true
        let store = makeStore()
        for episode in 1...4 { await watchEpisode(store, episode) }
        XCTAssertEqual(UnsentChanges(defaults: defaults).all.count, 4)
    }
}

/// Compte en mémoire qui sait tomber en panne. Chaque suite de tests a le sien :
/// leurs états ne se croisent pas.
private final class StubAccount: URLProtocol {
    nonisolated(unsafe) static var items: [String: [String: Any]] = [:]
    nonisolated(unsafe) static var puts = 0
    nonisolated(unsafe) static var isOffline = false
    nonisolated(unsafe) static var losesReplies = false
    /// Ne répond jamais.
    nonisolated(unsafe) static var isSilent = false
    /// Envois acceptés avant la panne.
    nonisolated(unsafe) static var acceptedPuts = Int.max

    static func reset() {
        items = [:]; puts = 0; isOffline = false; losesReplies = false; isSilent = false; acceptedPuts = .max
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let request = request
        DispatchQueue.main.async { self.answer(request) }
    }

    private func answer(_ request: URLRequest) {
        if Self.isSilent { return }
        guard let url = request.url, !Self.isOffline, let stream = request.httpBodyStream else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        stream.open()
        var data = Data(), chunk = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&chunk, maxLength: chunk.count), count > 0 { data.append(contentsOf: chunk[..<count]) }
        stream.close()
        let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        var result: Any = ["success": true]
        if url.lastPathComponent == "datastoreGet" {
            let ids = body["ids"] as? [String] ?? []
            result = body["all"] as? Bool == true ? Array(Self.items.values) : ids.compactMap { Self.items[$0] }
        } else {
            guard Self.puts < Self.acceptedPuts else {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            Self.puts += 1
            for item in body["changes"] as? [[String: Any]] ?? [] {
                if let id = item["_id"] as? String { Self.items[id] = item }
            }
            if Self.losesReplies {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: ["result": result])) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}
