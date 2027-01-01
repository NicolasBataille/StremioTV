import CoreMedia
import XCTest
@testable import StremioTV

/// Passage d'un MKV au lecteur d'Apple. Les fichiers sont fabriqués ici, octet par
/// octet : des images de quelques octets, mais l'emballage complet d'un vrai film.
final class NativePlaybackTests: XCTestCase {

    private func reader(_ data: Data) throws -> RangeReader {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mkv")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return RangeReader(url: url)
    }

    private func stream(_ movie: TestMovie, dolbyVision: Bool = true) async throws -> MatroskaStream {
        try await MatroskaStream(reader: reader(movie.data), canShowDolbyVision: dolbyVision)
    }

    private func segments(_ stream: MatroskaStream) async throws -> [MP4Segment] {
        var all: [MP4Segment] = []
        while let data = try await stream.segment(all.count) { all.append(try XCTUnwrap(MP4Segment(data))) }
        return all
    }

    // MARK: - Image et son

    /// Chaque image arrive une fois, dans l'ordre de décodage, à sa date exacte,
    /// y compris les images qui s'affichent avant celles dont elles dépendent.
    func testEveryPictureKeepsItsContentAndDate() async throws {
        let movie = TestMovie()
        let stream = try await stream(movie)
        let parts = try await segments(stream)
        XCTAssertEqual(parts.count, 3, "10 s, une image clé toutes les 2 s, des segments d'au moins 4 s")
        XCTAssertEqual(parts.flatMap(\.video.payloads), movie.pictures.map(\.data))
        XCTAssertEqual(parts.flatMap(\.video.shown), movie.pictures.map { Int64($0.timeMs) * 90 })
        for part in parts { XCTAssertEqual(part.video.decoded, part.video.decoded.sorted()) }
        XCTAssertEqual(parts.map { $0.video.keys.first }, [true, true, true], "chaque segment se lit seul")
        XCTAssertEqual(stream.durationMs, 10_000)
    }

    func testPlaylistCoversTheWholeMovie() async throws {
        let playlist = try await stream(TestMovie()).playlist
        let lengths = playlist.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }
            .compactMap { Double($0.dropFirst(8).dropLast()) }
        XCTAssertEqual(lengths, [4, 4, 2])
        XCTAssertTrue(playlist.contains("#EXT-X-TARGETDURATION:4\n"))
        XCTAssertTrue(playlist.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    func testSoundFollowsWithoutGapAcrossSegments() async throws {
        for lacing in TestMovie.Lacing.allCases {
            let movie = TestMovie(lacing: lacing)
            let parts = try await segments(stream(movie))
            let dates = parts.flatMap(\.audio.decoded)
            XCTAssertEqual(dates, (0 ..< dates.count).map { Int64($0) * 1536 }, "\(lacing)")
            XCTAssertEqual(parts.flatMap(\.audio.payloads), movie.sounds, "\(lacing)")
        }
    }

    func testChoosingAnotherAudioTrack() async throws {
        let stream = try await stream(TestMovie())
        XCTAssertEqual(stream.audioTracks.map(\.language), ["fre", "eng"])
        await stream.select(audio: 3)
        let data = try await stream.segment(0)
        let first = try XCTUnwrap(data.flatMap { MP4Segment($0) })
        XCTAssertEqual(first.audio.payloads.first?.last, 3, "le son vient de la piste choisie")
    }

    /// Vieux fichiers : le début commun des blocs est retiré, à remettre.
    func testStrippedHeaderIsRestored() async throws {
        let movie = TestMovie(stripsHeader: true)
        let parts = try await segments(stream(movie))
        XCTAssertEqual(parts.flatMap(\.video.payloads), movie.pictures.map(\.data))
    }

    /// Sans son que l'Apple TV sait lire, l'autre lecteur s'en charge.
    func testUnknownAudioIsLeftToTheOtherPlayer() async throws {
        do {
            _ = try await stream(TestMovie(audioCodec: "A_DTS"))
            XCTFail("aurait dû refuser")
        } catch { XCTAssertEqual(error as? MatroskaStream.Failure, .unsupportedAudio) }
    }

    func testFileWithoutIndexIsLeftToTheOtherPlayer() async throws {
        do {
            _ = try await stream(TestMovie(hasCues: false))
            XCTFail("aurait dû refuser")
        } catch { XCTAssertEqual(error as? MatroskaFile.Failure, .noIndex) }
    }

    /// Même refusé, le fichier dit s'il a une image de repli : avec, VLC peut le
    /// lire ; sans, il en fausserait les couleurs.
    func testRefusalTellsWhetherColorsWouldBeDistorted() async throws {
        let cases: [(TestMovie, refusedAsDolbyVision: Bool)] = [
            (TestMovie(dolbyVision: (5, 0), hasCues: false), true),
            (TestMovie(hasDolbySettings: true, transfer: 2, hasCues: false), true),
            (TestMovie(dolbyVision: (5, 0), audioCodec: "A_TRUEHD"), true),
            (TestMovie(dolbyVision: (7, 6), hasDolbyLayer: true, hasCues: false), false),
            (TestMovie(dolbyVision: (7, 6), hasDolbyLayer: true, audioCodec: "A_TRUEHD"), false),
            (TestMovie(dolbyVision: (8, 1), audioCodec: "A_DTS"), false),
        ]
        for (index, (movie, isDolbyVision)) in cases.enumerated() {
            do {
                _ = try await stream(movie)
                XCTFail("cas \(index) : aurait dû refuser")
            } catch { XCTAssertEqual(error as? MatroskaStream.Failure == .dolbyVisionOnly, isDolbyVision, "cas \(index) : \(error)") }
        }
    }

    /// Français en DTS-HD, anglais en AC-3 : le français ne disparaît pas.
    func testLanguageOnlyTheOtherPlayerReadsIsNotReplaced() async throws {
        let choices = try await stream(TestMovie(audioCodec: "A_DTS", englishCodec: "A_AC3")).audioChoices
        XCTAssertEqual(choices.map(\.isReadable), [false, true])
        let french = LanguageNames.display("fre"), english = LanguageNames.display("eng")
        XCTAssertEqual(MatroskaStream.AudioChoice.first(of: choices, preferring: french)?.number, 2)
        XCTAssertEqual(MatroskaStream.AudioChoice.first(of: choices, preferring: nil)?.number, 2, "sans préférence, la piste principale du fichier")
        XCTAssertEqual(MatroskaStream.AudioChoice.first(of: choices, preferring: english)?.number, 3)

        let readable = try await stream(TestMovie()).audioChoices
        XCTAssertEqual(MatroskaStream.AudioChoice.first(of: readable, preferring: nil)?.number, 2)
        XCTAssertEqual(MatroskaStream.AudioChoice.first(of: readable, preferring: "Klingon")?.number, 2, "langue absente : celle du fichier")
    }

    /// Le commentaire du réalisateur est souvent en AC-3 quand le film est en DTS.
    func testCommentaryNeverReplacesTheFilm() {
        func choice(_ number: UInt64, _ language: String?, readable: Bool, secondary: Bool = false, usual: Bool = false) -> MatroskaStream.AudioChoice {
            .init(number: number, language: language, name: nil, isDefault: usual, isReadable: readable, isSecondary: secondary)
        }
        let film = choice(2, "English", readable: false, usual: true), commentary = choice(3, "English", readable: true, secondary: true)
        XCTAssertEqual(MatroskaStream.AudioChoice.first(of: [film, commentary], preferring: "English"), film)
        XCTAssertEqual(MatroskaStream.AudioChoice.first(of: [film, commentary], preferring: nil), film)
        let compatible = choice(4, "English", readable: true)
        XCTAssertEqual(MatroskaStream.AudioChoice.first(of: [film, commentary, compatible], preferring: "English")?.number, 4)
        let unknown = choice(2, nil, readable: false, usual: true)
        XCTAssertEqual(MatroskaStream.AudioChoice.first(of: [unknown, choice(3, "Français", readable: true)], preferring: nil), unknown,
                       "langue du film inconnue : on ne la devine pas")
    }

    func testCommentaryIsRecognised() async throws {
        for (name, isSecondary) in [("Commentaire audio", true), ("Director's Commentary", true), ("Audio Description", true), ("VFF DTS-HD", false)] {
            let choices = try await stream(TestMovie(englishName: name)).audioChoices
            XCTAssertEqual(choices.map(\.isSecondary), [false, isSecondary], name)
        }
    }

    // MARK: - Dolby Vision

    func testProfile5AsksForDolbyVisionOnly() async throws {
        let stream = try await stream(TestMovie(dolbyVision: (5, 0)), dolbyVision: false)
        XCTAssertEqual(stream.video.tag, "dvh1")
        XCTAssertEqual(stream.video.dolbyVision?.name, "dvcC")
        XCTAssertTrue(stream.video.needsDolbyVision, "aucune image de repli, avec ou sans écran Dolby Vision")
        let header = await stream.header
        XCTAssertNotNil(header.range(of: Data("dvcC".utf8)))
    }

    /// Profil 8.1 : Dolby Vision si l'écran sait, HDR10 sinon.
    func testProfile8FallsBackToHDR10() async throws {
        let shown = try await stream(TestMovie(dolbyVision: (8, 1)), dolbyVision: true).video
        XCTAssertEqual(shown.tag, "dvh1")
        XCTAssertEqual(shown.dolbyVision?.name, "dvvC")
        XCTAssertFalse(shown.needsDolbyVision)
        let plain = try await stream(TestMovie(dolbyVision: (8, 1)), dolbyVision: false).video
        XCTAssertEqual(plain.tag, "hvc1")
        XCTAssertNil(plain.dolbyVision)
    }

    /// Blu-ray (profil 7) : la seconde couche est retirée, l'image HDR10 reste intacte.
    func testProfile7KeepsOnlyTheHDR10Picture() async throws {
        let movie = TestMovie(dolbyVision: (7, 6), hasDolbyLayer: true)
        let stream = try await stream(movie)
        XCTAssertEqual(stream.video.tag, "hvc1")
        XCTAssertNil(stream.video.dolbyVision)
        let parts = try await segments(stream)
        XCTAssertEqual(parts.flatMap(\.video.payloads), TestMovie().pictures.map(\.data))
    }

    /// Certains fichiers oublient d'annoncer le Dolby Vision : l'image le trahit.
    func testUnannouncedDolbyVisionIsNoticed() async throws {
        let video = try await stream(TestMovie(hasDolbySettings: true, transfer: 2)).video
        XCTAssertEqual(video.dolbyVision?.name, "dvcC")
        XCTAssertTrue(video.needsDolbyVision)
        let hdr = try await stream(TestMovie(hasDolbySettings: true, transfer: 16)).video
        XCTAssertEqual(hdr.dolbyVision?.name, "dvvC")
        XCTAssertFalse(hdr.needsDolbyVision)
    }

    // MARK: - Fichiers abîmés

    func testAbsurdColorsDoNotCrash() async throws {
        let header = try await stream(TestMovie(transfer: .max)).header
        XCTAssertNotNil(header.range(of: Data("nclx".utf8)))
    }

    /// Un fichier corrompu échoue proprement : jamais de plantage.
    func testDamagedFilesNeverCrash() async throws {
        let original = TestMovie(dolbyVision: (7, 6), hasDolbyLayer: true, lacing: .ebml).data
        var random = Seeded(state: 20_270_101)
        var survivors = 0
        for round in 0 ..< 400 {
            var data = original
            for _ in 0 ..< Int.random(in: 1...6, using: &random) {
                // Surtout les en-têtes : c'est là que sont les tailles et les dates.
                let place = Bool.random(using: &random) ? Int.random(in: 0 ..< 900, using: &random) : Int.random(in: 0 ..< data.count, using: &random)
                data[place] = Bool.random(using: &random) ? 0xFF : UInt8.random(in: 0...255, using: &random)
            }
            if round % 5 == 0 { data = data.prefix(Int.random(in: 0 ..< data.count, using: &random)) }
            guard let stream = try? await MatroskaStream(reader: reader(data), canShowDolbyVision: true) else { continue }
            survivors += 1
            _ = await (stream.playlist, stream.header)
            for index in 0 ..< 3 { _ = try? await stream.segment(index) }
        }
        XCTAssertGreaterThan(survivors, 40, "sinon le test ne va pas au-delà de l'en-tête")
    }

    // MARK: - Son Dolby

    /// Comparé à ce qu'écrit FFmpeg pour les mêmes blocs, et au fichier de
    /// démonstration Atmos de Dolby.
    func testDolbyHeaders() throws {
        let ac3 = try XCTUnwrap(DolbyAudio(Data(hex: "0b77d6d81e40ebf8403eff99ff0841fc") + Data(count: 1776)))
        XCTAssertEqual(ac3.configuration, Data(hex: "103de0"))
        XCTAssertEqual([ac3.sampleRate, ac3.channels, ac3.samples], [48_000, 6, 1536])
        XCTAssertFalse(ac3.isEnhanced)

        let plain = try XCTUnwrap(DolbyAudio(Data(hex: "0b77037f3f87c00020f820000200400004001fcc7e0107e1") + Data(count: 1768)))
        XCTAssertEqual(plain.configuration, Data(hex: "0e00200f00"))
        XCTAssertTrue(plain.isEnhanced)
        XCTAssertFalse(plain.hasAtmos)

        let atmos = try XCTUnwrap(DolbyAudio(Data(hex: "0b77037f3f86603e49008e20808600d40200000040000000801013f584747507") + Data(count: 1760)))
        XCTAssertEqual(atmos.configuration, Data(hex: "0e00200f00010c"))
        XCTAssertTrue(atmos.hasAtmos)

        XCTAssertNil(DolbyAudio(Data("pas du Dolby du tout".utf8)))
        XCTAssertNil(DolbyAudio(Data()))
    }

    // MARK: - Sous-titres

    private func plain(_ cue: SubtitleCue?) -> String? {
        guard case .text(let text, _)? = cue?.content else { return nil }
        return text.string
    }

    func testSubtitleFiles() throws {
        let srt = "\u{FEFF}1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Bonjour</i> &amp; bienvenue\r\nà tous\r\n\r\n2\r\n01:02:03,004 --> 01:02:04,000\r\n{\\an8}En haut\r\n"
        let cues = SubtitleText.cues(in: Data(srt.utf8))
        XCTAssertEqual(cues.map(\.startMs), [1500, 3_723_004])
        XCTAssertEqual(cues.map(\.endMs), [3000, 3_724_000])
        XCTAssertEqual(plain(cues[0]), "Bonjour & bienvenue\nà tous")
        guard case .text(let text, let isTop) = cues[0].content, case .text(_, true) = cues[1].content else { return XCTFail("mise en forme") }
        XCTAssertFalse(isTop)
        XCTAssertNotEqual(text.attribute(SubtitleText.traits, at: 0, effectiveRange: nil) as? UInt32, 0, "l'italique est gardé")
        XCTAssertEqual(text.attribute(SubtitleText.traits, at: 9, effectiveRange: nil) as? UInt32, 0)

        let vtt = "WEBVTT\n\n00:01.000 --> 00:02.000 align:start\nSalut\n"
        XCTAssertEqual(SubtitleText.cues(in: Data(vtt.utf8)).map(\.endMs), [2000])

        // Vieux fichier français, pas en UTF-8.
        let old = try XCTUnwrap("1\n00:00:01,000 --> 00:00:02,000\nDéjà été\n".data(using: .windowsCP1252))
        XCTAssertEqual(plain(SubtitleText.cues(in: old).first), "Déjà été")
        let wide = try XCTUnwrap("1\n00:00:01,000 --> 00:00:02,000\nDéjà été\n".data(using: .utf16))
        XCTAssertEqual(plain(SubtitleText.cues(in: wide).first), "Déjà été")
        XCTAssertTrue(SubtitleText.cues(in: Data([0, 1, 2, 3])).isEmpty)
    }

    func testStyledSubtitlesInsideTheFile() {
        let line = Data(#"12,0,Default,,0,0,0,,{\pos(10,20)}Oui, mais\N{\i1}non{\i0}"#.utf8)
        guard case .text(let text, _)? = SubtitleText.content(line, codec: "S_TEXT/ASS") else { return XCTFail("illisible") }
        XCTAssertEqual(text.string, "Oui, mais\nnon")
        XCTAssertNil(SubtitleText.content(Data(#"1,0,D,,0,0,0,,{\p1}m 0 0 l 10 0"#.utf8), codec: "S_TEXT/ASS"), "un dessin n'est pas du texte")
    }

    /// Les sous-titres du fichier s'affichent à leur date, même après un retour en arrière.
    func testEmbeddedSubtitlesAppearOnTime() async throws {
        var timeline = SubtitleTimeline()
        let inbox = timeline.inbox
        let stream = try await MatroskaStream(reader: reader(TestMovie().data), canShowDolbyVision: false) { inbox.add($1, track: $0) }
        timeline.tracks = stream.subtitleTracks
        _ = try await stream.segment(0)
        XCTAssertEqual(plain(timeline.cues(track: 4, at: 1200).first), "Ligne 1")
        XCTAssertTrue(timeline.cues(track: 4, at: 1900).isEmpty)
        _ = try await stream.segment(1)
        XCTAssertEqual(plain(timeline.cues(track: 4, at: 5200).first), "Ligne 5")
        _ = try await stream.segment(0)
        XCTAssertEqual(timeline.cues(track: 4, at: 1200).count, 1, "relu, pas doublé")
    }

    /// Sous-titres en images des Blu-ray : place, couleur, puis effacement.
    func testPictureSubtitles() throws {
        func part(_ type: UInt8, _ body: [UInt8]) -> [UInt8] { [type, UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body }
        func word(_ value: Int) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
        let composition = word(1920) + word(1080) + [0x10] + word(1) + [0x80, 0, 0, 1] + word(7) + [0, 0] + word(960) + word(900)
        let palette: [UInt8] = [0, 0, 1, 235, 128, 128, 255]
        let lines: [UInt8] = [0, 0x84, 1, 0, 0] + [1, 1, 0, 2, 0, 0]      // 4 blancs ; 2 blancs, 2 vides
        let object = word(7) + [0, 0xC0, 0, 0, UInt8(lines.count + 4)] + word(4) + word(2) + lines
        let shown = Data(part(0x16, composition) + part(0x14, palette) + part(0x15, object) + part(0x80, []))
        let cleared = Data(part(0x16, word(1920) + word(1080) + [0x10] + word(2) + [0, 0, 0, 0]) + part(0x80, []))

        let cue = try XCTUnwrap(PictureSubtitle.cues([(1000, shown)]).first)
        guard case .image(let image, let place) = cue.content else { return XCTFail("pas une image") }
        XCTAssertEqual([image.width, image.height], [4, 2])
        XCTAssertEqual(place.minX, 0.5, accuracy: 0.001)
        XCTAssertEqual(place.minY, 900 / 1080, accuracy: 0.001)
        let pixels = [UInt8](try XCTUnwrap(image.dataProvider?.data as Data?))
        XCTAssertEqual(Array(pixels[0 ..< 4]), [254, 254, 254, 255])
        XCTAssertEqual(Array(pixels[28 ..< 32]), [0, 0, 0, 0], "fin de la seconde ligne : transparent")
        XCTAssertTrue(PictureSubtitle.cues([(1000, shown), (2000, cleared)]).isEmpty)
    }
}

// MARK: - Lecture à distance

final class RangeReaderTests: XCTestCase {
    override func setUp() { StubFileServer.reset() }

    private func makeReader() throws -> RangeReader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubFileServer.self]
        return RangeReader(url: try XCTUnwrap(URL(string: "https://cdn.example/film.mkv")), session: URLSession(configuration: configuration))
    }

    func testReadsAcrossBlocksAndStopsAtTheEnd() async throws {
        let reader = try makeReader()
        let content = StubFileServer.content
        let middle = try await reader.read(at: 2_097_100, count: 200)
        XCTAssertEqual(middle, content[2_097_100 ..< 2_097_300])
        let end = try await reader.read(at: Int64(content.count - 10), count: 500)
        XCTAssertEqual(end, content.suffix(10))
        let beyond = try await reader.read(at: Int64(content.count + 5), count: 10)
        XCTAssertTrue(beyond.isEmpty)
    }

    /// Un serveur en peine n'est pas harcelé : seul le morceau attendu est redemandé.
    func testRetriesOnlyWhatIsAwaited() async throws {
        let reader = try makeReader()
        _ = try await reader.read(at: 0, count: 10)
        StubFileServer.failures = 2
        let data = try await reader.read(at: 2 << 20, count: 10)
        XCTAssertEqual(data, StubFileServer.content[2 << 20 ..< 2 << 20 + 10])
        XCTAssertLessThanOrEqual(StubFileServer.requests.count, 9)
    }

    /// Saut ailleurs dans le film : ce que plus personne n'attend ne ralentit pas la suite.
    func testAbandonedReadStopsDownloading() async throws {
        let reader = try makeReader()
        _ = try await reader.read(at: 0, count: 10)
        let before = StubFileServer.answers
        StubFileServer.delay = 0.3
        let reading = Task { try await reader.read(at: 2 << 20, count: 6 << 20) }
        try await Task.sleep(for: .milliseconds(50))
        reading.cancel()
        let result = await reading.result
        XCTAssertThrowsError(try result.get())
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(StubFileServer.answers, before, "tout ce qui était en route est interrompu")
        StubFileServer.delay = 0
        let after = try await reader.read(at: 2 << 20, count: 6 << 20)
        XCTAssertEqual(after, StubFileServer.content[2 << 20 ..< 8 << 20], "et on peut y revenir")
    }

    func testSegmentAbandonedByThePlayerStopsDownloading() async throws {
        StubFileServer.file = TestMovie(gap: 5 << 20).data
        let stream = try await MatroskaStream(reader: makeReader(), canShowDolbyVision: false)
        let server = try StreamServer(stream: stream) { _ in }
        let address = try await server.start()
        let segment = address.deletingLastPathComponent().appendingPathComponent("1.m4s")
        let before = StubFileServer.answers
        StubFileServer.delay = 0.3
        let watching = Task { try await URLSession.shared.data(from: segment) }
        try await Task.sleep(for: .milliseconds(100))
        watching.cancel()
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertEqual(StubFileServer.answers, before, "rien n'arrive plus pour un segment abandonné")
        StubFileServer.delay = 0
        let (data, _) = try await URLSession.shared.data(from: segment)
        XCTAssertNotNil(MP4Segment(data), "le même morceau, redemandé, arrive entier")
        XCTAssertGreaterThan(StubFileServer.answers, before + 1, "sinon le test ne prouve rien")
        server.stop()
    }

    func testServerThatCannotSliceIsReported() async throws {
        StubFileServer.ignoresRange = true
        do {
            _ = try await makeReader().read(at: 0, count: 10)
            XCTFail("aurait dû refuser")
        } catch {
            guard case RangeReader.Failure.notSeekable = error else { return XCTFail("\(error)") }
            XCTAssertFalse(NativeEngine.isSourceDown(error), "l'autre lecteur sait lire à la suite")
        }
        XCTAssertTrue(NativeEngine.isSourceDown(URLError(.timedOut)))
        XCTAssertTrue(NativeEngine.isSourceDown(RangeReader.Failure.status(404)))
        XCTAssertFalse(NativeEngine.isSourceDown(MatroskaStream.Failure.unsupportedAudio))
    }
}

// MARK: - Choix du moteur

@MainActor
final class PlayerEngineChoiceTests: XCTestCase {
    private var positions: [UInt64] = []

    private func makeCore(resumeAt: UInt64 = 90_000, url: String = "https://cdn.example/film.mkv") throws -> (PlayerCoreController, native: FakeEngine, universal: FakeEngine, failures: () -> Int) {
        var failed = 0
        let request = PlaybackRequest(url: try XCTUnwrap(URL(string: url)), metaId: "tt1", type: "movie", name: "Film",
                                      poster: nil, videoId: "tt1", resumeOffsetMs: resumeAt, subtitles: [], range: .hdr)
        let core = PlayerCoreController(request: request, events: PlayerEvents(onProgress: { _, position, _ in self.positions.append(position) }, onFailed: { failed += 1 }))
        let native = FakeEngine(), universal = FakeEngine()
        core.makeNative = { $0.range == .standard ? nil : native }
        core.makeUniversal = { universal }
        core.loadViewIfNeeded()
        return (core, native, universal, { failed })
    }

    func testFileTheFirstEngineCannotReadGoesToTheOther() throws {
        let (_, native, universal, failures) = try makeCore()
        XCTAssertEqual(native.loaded.count, 1)
        native.onEvent(.failed(canTryOther: true))
        XCTAssertEqual(universal.loaded.map(\.resumeOffsetMs), [90_000], "même vidéo, même endroit")
        XCTAssertTrue(native.isStopped)
        XCTAssertEqual(failures(), 0)
        universal.onEvent(.failed(canTryOther: false))
        XCTAssertEqual(failures(), 1)
    }

    /// Dolby Vision seul : VLC en fausserait les couleurs, on change de source.
    func testColorsAreNeverDistorted() throws {
        let (_, native, universal, failures) = try makeCore()
        native.onEvent(.failed(canTryOther: false))
        XCTAssertTrue(universal.loaded.isEmpty)
        XCTAssertEqual(failures(), 1)
    }

    /// Une coupure en plein film fait changer de source, pas de moteur.
    func testFailureAfterTheFirstPictureKeepsTheEngine() throws {
        let (_, native, universal, failures) = try makeCore(resumeAt: 0)
        native.onEvent(.playing)
        (native.currentMs, native.durationMs) = (5_000, 7_200_000)
        native.onEvent(.time)
        native.onEvent(.failed(canTryOther: true))
        XCTAssertTrue(universal.loaded.isEmpty)
        XCTAssertEqual(failures(), 1)
        XCTAssertEqual(positions.last, 5_000, "la source suivante reprend à l'image près")
    }

    /// Un fichier téléchargé n'a pas d'autre source : l'autre moteur prend la suite.
    func testDamagedDownloadGoesToTheOtherEngine() throws {
        let (_, native, universal, failures) = try makeCore(resumeAt: 0, url: "file:///film.mkv")
        native.onEvent(.playing)
        (native.currentMs, native.durationMs) = (600_000, 7_200_000)
        native.onEvent(.time)
        native.onEvent(.failed(canTryOther: true))
        XCTAssertEqual(universal.loaded.map(\.resumeOffsetMs), [600_000])
        XCTAssertEqual(failures(), 0)
    }

    /// Piste que seul l'autre moteur décode : même endroit, et cette piste-là.
    func testAudioOnlyTheOtherEngineReads() throws {
        let (_, native, universal, failures) = try makeCore(resumeAt: 0)
        native.onEvent(.playing)
        (native.currentMs, native.durationMs) = (600_000, 7_200_000)
        native.onEvent(.time)
        native.audioTracks = [(2, "Français"), (3, "English"), (4, "English")].map { EngineTrack(id: $0.0, language: $0.1, name: nil) }
        native.onEvent(.needsOther(audioId: 4))
        XCTAssertEqual(universal.loaded.map(\.resumeOffsetMs), [600_000])
        // VLC numérote autrement, dans le même ordre.
        universal.audioTracks = [(-1, nil), (1, "Français"), (2, "English"), (3, "English")].map { EngineTrack(id: $0.0, language: $0.1, name: nil) }
        universal.onEvent(.playing)
        XCTAssertEqual(universal.selectedAudio, [3])
        XCTAssertEqual(failures(), 0)
    }

    /// Deux pistes de la langue mémorisée : celle que le moteur a choisie reste.
    func testRememberedLanguageDoesNotOverrideTheEngine() throws {
        let preferences = PlaybackPreferences(), before = preferences.audioLanguage
        defer { preferences.audioLanguage = before }
        preferences.audioLanguage = "English"
        let (_, native, universal, _) = try makeCore(resumeAt: 0)
        native.audioTracks = [(2, "English"), (3, "English"), (4, "Français")].map { EngineTrack(id: $0.0, language: $0.1, name: nil) }
        native.currentAudioId = 3
        native.onEvent(.playing)
        XCTAssertEqual(native.selectedAudio, [])
        XCTAssertTrue(universal.loaded.isEmpty)

        let (_, other, _, _) = try makeCore(resumeAt: 0)
        other.audioTracks = native.audioTracks
        other.currentAudioId = 4
        other.onEvent(.playing)
        XCTAssertEqual(other.selectedAudio, [2], "dans une autre langue, on y revient")
    }
}

@MainActor
private final class FakeEngine: PlayerEngine {
    let view = UIView()
    var onEvent: (PlayerEngineEvent) -> Void = { _ in }
    var isPlaying = true
    var currentMs: UInt64 = 0
    var durationMs: UInt64 = 0
    let startsAtResumePoint = true
    private(set) var loaded: [PlaybackRequest] = []
    private(set) var isStopped = false

    func load(_ request: PlaybackRequest) { loaded.append(request) }
    func play() {}
    func pause() {}
    func seek(toMs target: UInt64) {}
    func stop() { isStopped = true }
    var audioTracks: [EngineTrack] = []
    var currentAudioId: Int32 = -1
    private(set) var selectedAudio: [Int32] = []
    func selectAudio(_ id: Int32) { selectedAudio.append(id) }
    let subtitleTracks: [EngineTrack] = []
    let currentSubtitle = SubtitleOption.Kind.off
    func selectSubtitle(_ kind: SubtitleOption.Kind) {}
    var subtitleDelayMs = 0
}
