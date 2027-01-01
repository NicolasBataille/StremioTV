import Foundation

/// Image HEVC telle que le lecteur d'Apple l'attend, avec sa couleur.
struct VideoFormat: Sendable {
    /// `dvh1` : Dolby Vision d'abord ; `hvc1` : HEVC, lisible partout.
    let tag: String
    let hevc: Data
    /// Boîte Dolby Vision à joindre (`dvcC` ou `dvvC`) et son contenu.
    let dolbyVision: (name: String, data: Data)?
    let width: Int
    let height: Int
    let color: MatroskaFile.Color
    let frameDurationNs: UInt64?
    /// Couche Dolby Vision à retirer : l'image HDR10 dessous se lit seule.
    let dropsDolbyLayer: Bool

    private var lengthSize: Int { Int(hevc[hevc.startIndex + 21] & 3) + 1 }

    /// Retire les morceaux réservés à Dolby Vision (types 62 et 63).
    func cleaned(_ frame: Data) -> Data {
        guard dropsDolbyLayer else { return frame }
        var kept = Data(capacity: frame.count)
        var position = frame.startIndex
        while position + lengthSize < frame.endIndex {
            let size = frame[position ..< position + lengthSize].reduce(0) { $0 << 8 | Int($1) }
            let end = position + lengthSize + size
            guard size > 0, end <= frame.endIndex else { return frame }
            if frame[position + lengthSize] >> 1 & 0x3F < 62 { kept.append(frame[position ..< end]) }
            position = end
        }
        return kept
    }
}

struct AudioFormat: Sendable {
    enum Codec: Sendable { case aac, ac3, eac3 }
    let codec: Codec
    let configuration: Data
    let sampleRate: Int
    let channels: Int
    /// Échantillons par morceau.
    let samples: Int
}

/// Écrit du MP4 découpé en segments (ISO 14496-12), sans toucher aux images ni
/// au son : seul l'emballage change.
struct FragmentedMP4: Sendable {
    private static let videoScale = 90_000

    let video: VideoFormat
    let audio: AudioFormat?
    /// Date du tout premier son : ceux qui suivent tombent sur la même grille,
    /// alors que Matroska arrondit chaque date à la milliseconde.
    var audioOriginNs: Int64 = 0

    // MARK: En-tête

    var header: Data {
        var brands = ["iso5", "iso6", "mp41"]
        if video.dolbyVision != nil { brands.append("dby1") }
        var file = box("ftyp") { $0.ascii("iso5"); $0.u32(512); for brand in brands { $0.ascii(brand) } }
        file.append(box("moov") { moov in
            moov.append(box("mvhd") {
                $0.u32(0); $0.u32(0); $0.u32(0); $0.u32(1000); $0.u32(0)
                $0.u32(0x0001_0000); $0.u16(0x0100); $0.zeros(10); $0.matrix(); $0.zeros(24); $0.u32(3)
            })
            moov.append(track(1, "vide", Self.videoScale, width: video.width, height: video.height,
                              media: box("vmhd") { $0.u32(1); $0.zeros(8) }, entry: videoEntry))
            if let audio {
                moov.append(track(2, "soun", audio.sampleRate, width: 0, height: 0,
                                  media: box("smhd") { $0.zeros(8) }, entry: audioEntry(audio)))
            }
            moov.append(box("mvex") { mvex in
                for id in audio == nil ? [1] : [1, 2] {
                    mvex.append(box("trex") { $0.u32(0); $0.u32(id); $0.u32(1); $0.zeros(12) })
                }
            })
        })
        return file
    }

    private func track(_ id: Int, _ kind: String, _ scale: Int, width: Int, height: Int, media: Data, entry: Data) -> Data {
        box("trak") { trak in
            trak.append(box("tkhd") {
                $0.u32(7); $0.zeros(8); $0.u32(id); $0.zeros(20)
                $0.u16(kind == "soun" ? 0x0100 : 0); $0.u16(0); $0.matrix()
                $0.u32(width << 16); $0.u32(height << 16)
            })
            trak.append(box("mdia") { mdia in
                mdia.append(box("mdhd") { $0.zeros(12); $0.u32(scale); $0.u32(0); $0.u16(0x55C4); $0.u16(0) })
                mdia.append(box("hdlr") { $0.zeros(8); $0.ascii(kind); $0.zeros(13) })
                mdia.append(box("minf") { minf in
                    minf.append(media)
                    minf.append(box("dinf") { $0.append(box("dref") { $0.u32(0); $0.u32(1); $0.append(box("url ") { $0.u32(1) }) }) })
                    minf.append(box("stbl") { stbl in
                        stbl.append(box("stsd") { $0.u32(0); $0.u32(1); $0.append(entry) })
                        stbl.append(box("stts") { $0.zeros(8) })
                        stbl.append(box("stsc") { $0.zeros(8) })
                        stbl.append(box("stsz") { $0.zeros(12) })
                        stbl.append(box("stco") { $0.zeros(8) })
                    })
                })
            })
        }
    }

    private var videoEntry: Data {
        box(video.tag) { entry in
            entry.zeros(6); entry.u16(1); entry.zeros(16)
            entry.u16(video.width); entry.u16(video.height)
            entry.u32(0x0048_0000); entry.u32(0x0048_0000); entry.u32(0); entry.u16(1)
            entry.zeros(32); entry.u16(24); entry.u16(0xFFFF)
            entry.append(box("hvcC") { $0.append(video.hevc) })
            if let dolby = video.dolbyVision { entry.append(box(dolby.name) { $0.append(dolby.data) }) }
            let color = video.color
            if let primaries = color.primaries, let transfer = color.transfer, let matrix = color.matrix {
                entry.append(box("colr") {
                    $0.ascii("nclx"); $0.u16(Int(clamping: primaries)); $0.u16(Int(clamping: transfer)); $0.u16(Int(clamping: matrix))
                    $0.u8(color.isFullRange ? 0x80 : 0)
                })
            }
            if let values = color.mastering {
                entry.append(box("mdcv") {
                    for index in [2, 3, 4, 5, 0, 1, 6, 7] { $0.u16(Int(min(max(values[index] * 50_000, 0), 65_535))) }
                    for index in [8, 9] { $0.u32(Int(min(max(values[index] * 10_000, 0), 4e9))) }
                })
            }
            if let peak = color.maxCLL, let average = color.maxFALL {
                entry.append(box("clli") { $0.u16(Int(clamping: peak)); $0.u16(Int(clamping: average)) })
            }
        }
    }

    private func audioEntry(_ audio: AudioFormat) -> Data {
        let name: String
        switch audio.codec {
        case .aac: name = "mp4a"
        case .ac3: name = "ac-3"
        case .eac3: name = "ec-3"
        }
        return box(name) { entry in
            entry.zeros(6); entry.u16(1); entry.zeros(8)
            entry.u16(audio.codec == .aac ? audio.channels : 2); entry.u16(16); entry.zeros(4); entry.u32(audio.sampleRate << 16)
            switch audio.codec {
            case .ac3: entry.append(box("dac3") { $0.append(audio.configuration) })
            case .eac3: entry.append(box("dec3") { $0.append(audio.configuration) })
            case .aac:
                entry.append(box("esds") { esds in
                    let size = audio.configuration.count
                    esds.u32(0)
                    esds.u8(3); esds.u8(3 + 2 + 13 + 2 + size + 3); esds.u16(0); esds.u8(0)
                    esds.u8(4); esds.u8(13 + 2 + size); esds.u8(0x40); esds.u8(0x15); esds.zeros(11)
                    esds.u8(5); esds.u8(size); esds.append(audio.configuration)
                    esds.u8(6); esds.u8(1); esds.u8(2)
                })
            }
        }
    }

    // MARK: Segments

    struct Samples: Sendable {
        var video: [(timeNs: Int64, isKey: Bool, data: Data)] = []
        /// Un bloc peut contenir plusieurs morceaux à la suite.
        var audio: [(timeNs: Int64, frames: [Data])] = []
    }

    func segment(_ number: Int, _ samples: Samples) -> Data {
        // Ordre du fichier = ordre de décodage. Les dates de décodage sont les
        // dates d'affichage remises dans l'ordre : aucun trou, aucun doublon.
        let shown = samples.video.map { $0.timeNs * 9 / 100_000 }
        let decoded = shown.sorted()
        let usual = video.frameDurationNs.map { Int64($0) * 9 / 100_000 }
            ?? (decoded.count > 1 ? (decoded[decoded.count - 1] - decoded[0]) / Int64(decoded.count - 1) : 3750)
        let pictures = samples.video.map { video.cleaned($0.data) }

        var sounds: [Data] = [], instants: [Int64] = []
        if let audio {
            let step = Int64(audio.samples)
            for block in samples.audio {
                let exact = Double(block.timeNs - audioOriginNs) * Double(audio.sampleRate) / 1e9 / Double(step)
                var instant = Int64(exact.rounded()) * step
                // Jamais deux sons à la même place.
                if let last = instants.last { instant = max(instant, last + step) }
                for frame in block.frames {
                    sounds.append(frame)
                    instants.append(instant)
                    instant += step
                }
            }
        }
        let origin = audio.map { Int64((Double(audioOriginNs) * Double($0.sampleRate) / 1e9).rounded()) } ?? 0

        func moof(_ dataStart: Int) -> Data {
            box("moof") { moof in
                moof.append(box("mfhd") { $0.u32(0); $0.u32(number + 1) })
                if !pictures.isEmpty {
                    moof.append(box("traf") { traf in
                        traf.append(box("tfhd") { $0.u32(0x02_0000); $0.u32(1) })
                        traf.append(box("tfdt") { $0.u32(0x0100_0000); $0.u64(max(0, decoded[0])) })
                        traf.append(box("trun") { trun in
                            trun.u32(0x0100_0F01); trun.u32(pictures.count); trun.u32(dataStart)
                            for index in pictures.indices {
                                let next = index + 1 < decoded.count ? decoded[index + 1] - decoded[index] : usual
                                trun.u32(Int(max(1, next)))
                                trun.u32(pictures[index].count)
                                trun.u32(samples.video[index].isKey ? 0x0200_0000 : 0x0101_0000)
                                trun.i32(shown[index] - decoded[index])
                            }
                        })
                    })
                }
                if let audio, !sounds.isEmpty {
                    moof.append(box("traf") { traf in
                        traf.append(box("tfhd") { $0.u32(0x02_0020); $0.u32(2); $0.u32(0x0200_0000) })
                        traf.append(box("tfdt") { $0.u32(0x0100_0000); $0.u64(max(0, origin + instants[0])) })
                        traf.append(box("trun") { trun in
                            trun.u32(0x0000_0301); trun.u32(sounds.count)
                            trun.u32(dataStart + pictures.reduce(0) { $0 + $1.count })
                            for index in sounds.indices {
                                trun.u32(index + 1 < instants.count ? Int(instants[index + 1] - instants[index]) : audio.samples)
                                trun.u32(sounds[index].count)
                            }
                        })
                    })
                }
            }
        }
        var file = moof(moof(0).count + 8)
        let size = (pictures + sounds).reduce(8) { $0 + $1.count }
        file.reserveCapacity(file.count + size)
        file.u32(size); file.ascii("mdat")
        for data in pictures { file.append(data) }
        for data in sounds { file.append(data) }
        return file
    }
}

private func box(_ name: String, _ fill: (inout Data) -> Void) -> Data {
    var body = Data()
    fill(&body)
    var file = Data(capacity: body.count + 8)
    file.u32(body.count + 8)
    file.ascii(name)
    file.append(body)
    return file
}

private extension Data {
    mutating func u8(_ value: Int) { append(UInt8(truncatingIfNeeded: value)) }
    mutating func u16(_ value: Int) { u8(value >> 8); u8(value) }
    mutating func u32(_ value: Int) { u16(value >> 16); u16(value) }
    mutating func i32(_ value: Int64) { u32(Int(value)) }
    mutating func u64(_ value: Int64) { u32(Int(value >> 32)); u32(Int(value & 0xFFFF_FFFF)) }
    mutating func zeros(_ count: Int) { append(contentsOf: [UInt8](repeating: 0, count: count)) }
    mutating func ascii(_ text: String) { append(contentsOf: text.utf8) }
    mutating func matrix() { for value in [0x1_0000, 0, 0, 0, 0x1_0000, 0, 0, 0, 0x4000_0000] { u32(value) } }
}
