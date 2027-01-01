import Foundation

/// Fichier MKV présenté au lecteur d'Apple comme un flux HLS : chaque segment est
/// réemballé au moment où il est demandé, sans rien convertir.
actor MatroskaStream {
    struct AudioTrack: Sendable {
        let number: UInt64
        let language: String?
        let name: String?
        let isDefault: Bool
        let format: AudioFormat
        fileprivate let originNs: Int64
    }

    /// Piste son telle que le fichier la propose, lisible ici ou non.
    struct AudioChoice: Sendable, Equatable {
        let number: UInt64
        /// Nom affichable.
        let language: String?
        let name: String?
        let isDefault: Bool
        /// Faux : DTS, TrueHD… que seul l'autre lecteur décode.
        let isReadable: Bool
        let isSecondary: Bool

        /// Piste à lancer : langue préférée, sinon celle du fichier. Illisible ici
        /// seulement si cette langue n'existe sous aucune autre forme.
        static func first(of all: [AudioChoice], preferring preferred: String?) -> AudioChoice? {
            let main = all.contains { !$0.isSecondary } ? all.filter { !$0.isSecondary } : all
            let usual = main.first(where: \.isDefault) ?? main.first
            let wanted = preferred.flatMap { name in main.contains { $0.language == name } ? name : nil } ?? usual?.language
            let spoken = main.filter { $0.language == wanted }
            let matching = spoken.contains(where: \.isReadable) ? spoken.filter(\.isReadable) : spoken
            return matching.first(where: \.isDefault) ?? matching.first
        }
    }

    enum Failure: Error, Equatable {
        /// À laisser à l'autre lecteur.
        case unsupportedVideo, unsupportedAudio, noKeyFrames
        /// Dolby Vision sans image HDR10 dessous : l'autre lecteur en fausserait
        /// les couleurs.
        case dolbyVisionOnly
    }

    private struct Segment { let first: Int; let last: Int; let startNs: Int64; let endNs: Int64 }

    /// Assez long pour ne pas multiplier les demandes, assez court pour que la
    /// lecture démarre vite.
    private static let minimumNs: Int64 = 4_000_000_000
    private static let maximumNs: Int64 = 30_000_000_000

    nonisolated let audioTracks: [AudioTrack]
    nonisolated let audioChoices: [AudioChoice]
    nonisolated let subtitleTracks: [MatroskaFile.Track]
    nonisolated let durationMs: UInt64
    /// Date, dans le fichier, du début du flux.
    nonisolated let originMs: Int64
    nonisolated let video: VideoFormat
    nonisolated let isDolbyVision: Bool

    private let reader: RangeReader
    private let file: MatroskaFile
    private let segments: [Segment]
    private var selected: UInt64?
    private let onSubtitle: @Sendable (UInt64, MatroskaFile.Block) -> Void

    /// `canShowDolbyVision` : faux, on lit l'image HDR10 quand il y en a une.
    init(reader: RangeReader, canShowDolbyVision: Bool,
         onSubtitle: @escaping @Sendable (UInt64, MatroskaFile.Block) -> Void = { _, _ in }) async throws {
        self.reader = reader
        self.onSubtitle = onSubtitle
        let file = try await MatroskaFile(reader: reader)
        self.file = file

        // Le premier bloc de chaque piste dit comment la décrire.
        guard let picture = file.tracks.first(where: { $0.kind == .video }) else { throw Failure.unsupportedVideo }
        let wanted = file.tracks.filter { $0.kind == .audio && $0.isReadable && AudioFormat.isSupported($0) }
        var firsts: [UInt64: (Int64, Data)] = [:]
        struct Enough: Error {}
        do {
            try await file.blocks(from: 0, to: min(2, file.keyFrames.count), reader: reader) { block, track in
                if track.number == picture.number || track.kind == .audio, firsts[track.number] == nil, let frame = block.frames.first {
                    firsts[track.number] = (block.timeNs, frame)
                    if firsts[picture.number] != nil, !file.hasIndex || wanted.allSatisfy({ firsts[$0.number] != nil }) { throw Enough() }
                }
            }
        } catch is Enough {}
        guard let format = VideoFormat(picture, first: firsts[picture.number]?.1, canShowDolbyVision: canShowDolbyVision) else {
            throw Failure.unsupportedVideo
        }
        video = format
        isDolbyVision = format.dolbyVision != nil
        let fallback: Failure? = format.needsDolbyVision ? .dolbyVisionOnly : nil
        guard file.hasIndex else { throw fallback ?? MatroskaFile.Failure.noIndex as Error }
        guard !wanted.isEmpty || !file.tracks.contains(where: { $0.kind == .audio }) else { throw fallback ?? .unsupportedAudio }
        let readable: [AudioTrack] = wanted.compactMap { track in
            guard let (time, frame) = firsts[track.number], let format = AudioFormat(track, first: frame) else { return nil }
            return AudioTrack(number: track.number, language: track.language, name: track.name,
                              isDefault: track.isDefault, format: format, originNs: time)
        }
        guard wanted.isEmpty || !readable.isEmpty else { throw fallback ?? .unsupportedAudio }
        audioTracks = readable
        audioChoices = file.tracks.filter { $0.kind == .audio }.map { track in
            AudioChoice(number: track.number, language: track.language.map(LanguageNames.display), name: track.name,
                        isDefault: track.isDefault, isReadable: readable.contains { $0.number == track.number },
                        isSecondary: track.isSecondary)
        }
        subtitleTracks = file.tracks.filter { $0.kind == .subtitle && $0.isReadable }

        var segments: [Segment] = []
        var first = 0
        for next in 1 ..< max(file.keyFrames.count, 1) where file.keyFrames[next].timeNs - file.keyFrames[first].timeNs >= Self.minimumNs {
            segments.append(Segment(first: first, last: next, startNs: file.keyFrames[first].timeNs, endNs: file.keyFrames[next].timeNs))
            first = next
        }
        let start = file.keyFrames[first].timeNs
        segments.append(Segment(first: first, last: file.keyFrames.count, startNs: start, endNs: max(file.durationNs, start + 100_000_000)))
        guard segments.allSatisfy({ $0.endNs - $0.startNs <= Self.maximumNs }) else { throw fallback ?? .noKeyFrames }
        self.segments = segments
        originMs = file.keyFrames[0].timeNs / 1_000_000
        durationMs = UInt64(max(0, file.durationNs - file.keyFrames[0].timeNs) / 1_000_000)
        selected = (audioTracks.first(where: \.isDefault) ?? audioTracks.first)?.number
    }

    func select(audio number: UInt64) { selected = number }

    var playlist: String {
        let longest = segments.map { Double($0.endNs - $0.startNs) / 1e9 }.max() ?? 0
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(Int(longest.rounded(.up)))",
                     "#EXT-X-MEDIA-SEQUENCE:0", "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-INDEPENDENT-SEGMENTS",
                     "#EXT-X-MAP:URI=\"init.mp4\""]
        for (index, segment) in segments.enumerated() {
            let seconds = Double(segment.endNs - segment.startNs) / 1e9
            lines.append("#EXTINF:\(String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), seconds)),")
            lines.append("\(index).m4s")
        }
        lines.append("#EXT-X-ENDLIST\n")
        return lines.joined(separator: "\n")
    }

    private var writer: FragmentedMP4 {
        let track = audioTracks.first { $0.number == selected }
        return FragmentedMP4(video: video, audio: track?.format, audioOriginNs: track?.originNs ?? 0)
    }

    var header: Data { writer.header }

    func segment(_ index: Int) async throws -> Data? {
        guard segments.indices.contains(index) else { return nil }
        let writer = writer, selected = selected, onSubtitle = onSubtitle
        var samples = FragmentedMP4.Samples()
        try await file.blocks(from: segments[index].first, to: segments[index].last, reader: reader) { block, track in
            switch track.kind {
            case .video: for frame in block.frames { samples.video.append((block.timeNs, block.isKey, frame)) }
            case .audio: if track.number == selected { samples.audio.append((block.timeNs, block.frames)) }
            case .subtitle: onSubtitle(track.number, block)
            case .other: break
            }
        }
        return writer.segment(index, samples)
    }
}

extension VideoFormat {
    /// Dolby Vision sans image de repli (profil 5).
    var needsDolbyVision: Bool { dolbyVision?.name == "dvcC" && tag == "dvh1" }

    /// `nil` : pas du HEVC. `first` : première image, qui trahit le Dolby Vision
    /// quand le fichier oublie de l'annoncer.
    init?(_ track: MatroskaFile.Track, first: Data?, canShowDolbyVision: Bool) {
        guard track.codec == "V_MPEGH/ISO/HEVC", track.isReadable, track.width > 0, track.height > 0,
              let hevc = track.codecPrivate, hevc.count > 23 else { return nil }
        var color = track.color
        if color.transfer ?? 2 == 2 {
            let own = HEVCColor.read(from: hevc)
            (color.transfer, color.primaries, color.matrix) = (own.transfer, own.primaries, own.matrix)
        }
        let dolby = track.dolbyVision
            ?? first.flatMap { Self.guessedDolbyVision($0, lengthSize: Int(hevc[hevc.startIndex + 21] & 3) + 1, color: color, track: track) }
        let config = dolby.flatMap { $0.count >= 5 ? [UInt8]($0) : nil }
        let profile = config.map { Int($0[2] >> 1) }
        let compatibility = config.map { Int($0[4] >> 4) }
        let box: (name: String, tag: String)?
        switch (profile, compatibility) {
        case (5, _): box = ("dvcC", "dvh1")
        case (8, 1) where canShowDolbyVision: box = ("dvvC", "dvh1")
        case (8, 4) where canShowDolbyVision: box = ("dvvC", "hvc1")
        default: box = nil
        }
        self.init(tag: box?.tag ?? "hvc1", hevc: hevc,
                  dolbyVision: box.flatMap { box in dolby.map { (box.name, $0) } },
                  width: track.width, height: track.height, color: color, frameDurationNs: track.frameDurationNs,
                  dropsDolbyLayer: profile == 7)
    }

    /// Configuration reconstituée d'après les morceaux présents dans une image :
    /// 62 = réglages Dolby Vision, 63 = seconde couche (Blu-ray, profil 7).
    private static func guessedDolbyVision(_ frame: Data, lengthSize: Int, color: MatroskaFile.Color, track: MatroskaFile.Track) -> Data? {
        var types = Set<UInt8>()
        var position = frame.startIndex
        while position + lengthSize < frame.endIndex {
            let size = frame[position ..< position + lengthSize].reduce(0) { $0 << 8 | Int($1) }
            types.insert(frame[position + lengthSize] >> 1 & 0x3F)
            guard size > 0, size < frame.endIndex - position else { break }
            position += lengthSize + size
        }
        guard types.contains(62) || types.contains(63) else { return nil }
        let profile: Int, compatibility: Int
        switch (types.contains(63), color.transfer) {
        case (true, _): (profile, compatibility) = (7, 6)
        case (_, 16): (profile, compatibility) = (8, 1)
        case (_, 18): (profile, compatibility) = (8, 4)
        default: (profile, compatibility) = (5, 0)
        }
        // Niveau : selon le nombre de pixels par seconde.
        let pixels = Double(track.width * track.height) * (track.frameDurationNs.map { 1e9 / Double(max($0, 1)) } ?? 24)
        let limits = [22.2e6, 27.7e6, 49.8e6, 62.3e6, 124.5e6, 199.1e6, 248.9e6, 398.2e6, 497.7e6]
        let level = (limits.firstIndex { pixels <= $0 * 1.01 } ?? limits.count) + 1
        var bits = BitWriter()
        bits.put(1, 8); bits.put(0, 8); bits.put(profile, 7); bits.put(level, 6)
        bits.put(1, 1); bits.put(profile == 7 ? 1 : 0, 1); bits.put(1, 1); bits.put(compatibility, 4)
        return bits.data + Data(count: 24 - bits.data.count)
    }
}

extension AudioFormat {
    static func isSupported(_ track: MatroskaFile.Track) -> Bool {
        track.codec.hasPrefix("A_AAC") || track.codec == "A_AC3" || track.codec == "A_EAC3"
    }

    init?(_ track: MatroskaFile.Track, first: Data) {
        if track.codec.hasPrefix("A_AAC") {
            guard let configuration = track.codecPrivate, configuration.count >= 2, configuration.count < 64 else { return nil }
            self.init(codec: .aac, configuration: configuration, sampleRate: Int(track.sampleRate), channels: track.channels, samples: 1024)
        } else {
            guard let dolby = DolbyAudio(first) else { return nil }
            self.init(codec: dolby.isEnhanced ? .eac3 : .ac3, configuration: dolby.configuration,
                      sampleRate: dolby.sampleRate, channels: dolby.channels, samples: dolby.samples)
        }
    }
}
