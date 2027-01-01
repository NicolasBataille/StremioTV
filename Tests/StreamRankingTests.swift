import XCTest
@testable import StremioTV

/// Lecture et classement des sources, sur des textes réels de Torrentio.
final class StreamRankingTests: XCTestCase {

    private func stream(_ name: String, _ title: String, filename: String? = nil, binge: String? = nil,
                        url: String? = "https://cdn.example/v.mkv") throws -> StreamItem {
        var hints: [String: Any] = [:]
        if let filename { hints["filename"] = filename }
        if let binge { hints["bingeGroup"] = binge }
        var object: [String: Any] = ["name": name, "title": title, "behaviorHints": hints]
        if let url { object["url"] = url } else { object["infoHash"] = "deadbeef" }
        return try JSONDecoder().decode(StreamItem.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testReadsQualityLanguageAndSize() throws {
        let info = StreamInfo(try stream(
            "Torrentio\n4k DV | HDR",
            "Le Ali della Libertà - The Shawshank Redemption (1994) 2160p H265 BluRay Rip 10 bit DV HDR10 ita eng AC3 5.1\n👤 4 💾 6.04 GB ⚙️ 1337x\n🇬🇧 / 🇮🇹"
        ))
        XCTAssertEqual(info.resolution, .uhd)
        XCTAssertEqual(info.tags, ["Dolby Vision", "HDR", "Blu-ray"])
        XCTAssertEqual(Set(info.languages), ["English", "Italiano"])
        XCTAssertEqual(info.sizeLabel, "6,0 Go")
        XCTAssertFalse(info.isDolbyVisionOnly)
        XCTAssertNil(info.isCached)
    }

    func testDolbyVisionWithoutHDRIsFlagged() throws {
        let info = StreamInfo(try stream(
            "Torrentio\n4k DV",
            "The.Shawshank.Redemption.1994.UHD.BluRay.2160p.DTS-HD.MA.5.1.DV.HEVC.HYBRID.REMUX-FraMeSToR\n👤 97 💾 54.33 GB ⚙️ TorrentGalaxy"
        ))
        XCTAssertTrue(info.isDolbyVisionOnly)
        XCTAssertEqual(info.sizeLabel, "54 Go")
    }

    /// Sur un appareil qui décode le Dolby Vision, ces sources reprennent leur rang.
    func testDolbyVisionOnlyKeepsItsRankWhenItCanBePlayed() throws {
        let streams = [try stream("[RD+] T\n1080p", "B 1080p"), try stream("[RD+] T\n4k DV", "A 2160p DV")]
        XCTAssertEqual(StreamRanking().rank(streams).first?.info.resolution, .fullHD)
        XCTAssertEqual(StreamRanking(playsDolbyVision: true).rank(streams).first?.info.resolution, .uhd)
    }

    func testColorRangeIsReadFromTheName() {
        XCTAssertEqual(StreamInfo.range(in: "Film.2024.2160p.DV.HDR10+.WEB"), .hdr)
        XCTAssertEqual(StreamInfo.range(in: "Film 2160p HLG"), .hdr)
        XCTAssertEqual(StreamInfo.range(in: "Film.2024.2160p.DoVi.P5"), .dolbyVisionOnly)
        XCTAssertEqual(StreamInfo.range(in: "Film.1080p.DVDRip"), .standard)
    }

    func testFrenchReleaseIsRecognised() throws {
        XCTAssertEqual(StreamInfo(try stream("X\n1080p", "Film.2024.VFF.1080p.WEB.x264")).languages, ["Français"])
        XCTAssertTrue(StreamInfo(try stream("X\n1080p", "Film.2024.MULTi.1080p.WEB.x264")).isMulti)
    }

    func testTransportStreamFileIsNotACameraRip() throws {
        XCTAssertFalse(StreamInfo(try stream("X\n1080p", "Film 1080p", filename: "Film.1080p.ts")).isCamera)
        XCTAssertTrue(StreamInfo(try stream("X\n1080p", "Film.2026.HDCAM.1080p")).isCamera)
    }

    func testTorrentsAreLeftOut() throws {
        let ranked = StreamRanking().rank([try stream("Torrentio\n4k", "A 2160p", url: nil)])
        XCTAssertTrue(ranked.isEmpty)
    }

    func testReadySourcesComeBeforeThoseToDownload() throws {
        let ranked = StreamRanking().rank([
            try stream("[RD download] Torrentio\n4k", "A 2160p"), try stream("[RD+] Torrentio\n720p", "B 720p"),
        ])
        XCTAssertEqual(ranked.map(\.info.resolution), [.hd, .uhd])
    }

    func testAutomaticAvoidsHugeFilesButBestKeepsThem() throws {
        let streams = [
            try stream("[RD+] T\n4k", "A 2160p\n💾 58 GB"), try stream("[RD+] T\n1080p", "B 1080p\n💾 9 GB"),
        ]
        XCTAssertEqual(StreamRanking(quality: .auto).rank(streams).first?.info.resolution, .fullHD)
        XCTAssertEqual(StreamRanking(quality: .best).rank(streams).first?.info.resolution, .uhd)
    }

    func testQualityCeiling() throws {
        let streams = [
            try stream("[RD+] T\n4k", "A 2160p"), try stream("[RD+] T\n1080p", "B 1080p"), try stream("[RD+] T\n720p", "C 720p"),
        ]
        XCTAssertEqual(StreamRanking(quality: .fullHD).rank(streams).map(\.info.resolution), [.fullHD, .hd, .uhd])
        XCTAssertEqual(StreamRanking(quality: .hd).rank(streams).map(\.info.resolution), [.hd, .fullHD, .uhd])
    }

    func testKeepsTheSameReleaseFromOneEpisodeToTheNext() throws {
        let ranked = StreamRanking(bingeGroup: "famille").rank([
            try stream("[RD+] T\n4k", "A 2160p", binge: "autre"), try stream("[RD+] T\n1080p", "B 1080p", binge: "famille"),
        ])
        XCTAssertEqual(ranked.first?.stream.behaviorHints?.bingeGroup, "famille")
    }

    func testPreferredAudioLanguageComesFirst() throws {
        let streams = [try stream("[RD+] T\n4k", "A 2160p"), try stream("[RD+] T\n1080p", "B MULTi 1080p")]
        XCTAssertEqual(StreamRanking(audioLanguage: "Français").rank(streams).first?.info.resolution, .fullHD)
        XCTAssertEqual(StreamRanking(audioLanguage: "English").rank(streams).first?.info.resolution, .uhd)
    }
}
