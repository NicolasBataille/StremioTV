import Compression
import Foundation

/// Fichier Matroska (MKV, WebM) : ce qu'il contient et où sont ses images clés.
/// Seules les parties utiles à la lecture sont lues.
struct MatroskaFile: Sendable {
    struct Track: Sendable {
        enum Kind: Sendable { case video, audio, subtitle, other }

        var number: UInt64 = 0
        var kind: Kind = .other
        var codec = ""
        var codecPrivate: Data?
        var language: String?
        var name: String?
        var isDefault = true
        var isForced = false
        /// Commentaire du réalisateur, description pour malvoyants.
        var isSecondary = false
        var frameDurationNs: UInt64?
        var width = 0
        var height = 0
        var sampleRate = 8000.0
        var channels = 1
        var color = Color()
        /// Configuration Dolby Vision, telle quelle (`dvcC` ou `dvvC`).
        var dolbyVision: Data?
        /// Octets retirés du début de chaque bloc, à remettre.
        var strippedHeader: Data?
        var isDeflated = false
        var isReadable = true
    }

    /// Valeurs de la norme (ITU-T H.273), celles du MP4.
    struct Color: Sendable {
        var matrix: UInt64?
        var transfer: UInt64?
        var primaries: UInt64?
        var isFullRange = false
        var maxCLL: UInt64?
        var maxFALL: UInt64?
        /// Rouge, vert, bleu, blanc (x, y), puis luminances max et min.
        var mastering: [Double]?
    }

    struct KeyFrame: Sendable { let timeNs: Int64; let cluster: Int64 }

    /// Morceau de piste : une image, quelques dizaines de ms de son, un sous-titre.
    struct Block: Sendable {
        let track: UInt64
        let timeNs: Int64
        let durationNs: Int64?
        let isKey: Bool
        let frames: [Data]
    }

    enum Failure: Error { case notMatroska, damaged, noIndex }

    private(set) var tracks: [Track] = []
    private(set) var durationNs: Int64 = 0
    private(set) var keyFrames: [KeyFrame] = []
    /// Faux : seul le début du fichier peut être lu, pour savoir ce qu'il contient.
    private(set) var hasIndex = true
    fileprivate(set) var scale: Int64 = 1_000_000
    fileprivate(set) var end: Int64 = .max

    init(reader: RangeReader) async throws {
        var cursor = MatroskaCursor(reader: reader, offset: 0)
        guard let header = try await cursor.element(), header.id == ID.ebml, let skip = header.size else { throw Failure.notMatroska }
        cursor.offset &+= skip
        guard let segment = try await cursor.element(), segment.id == ID.segment else { throw Failure.notMatroska }
        let origin = cursor.offset
        end = segment.size.map { origin &+ $0 } ?? .max

        var index: [UInt32: Int64] = [:]
        var found = Set<UInt32>()
        var firstCluster: Int64?
        var duration = 0.0
        var cues: [(track: UInt64, time: UInt64, cluster: Int64)] = []

        func read(_ element: MatroskaCursor.Element, _ cursor: inout MatroskaCursor) async throws {
            guard let size = element.size, size < 64 << 20 else { throw Failure.damaged }
            let body = EBML(try await cursor.data(Int(size)))
            found.insert(element.id)
            switch element.id {
            case ID.seekHead:
                for seek in body.children where seek.id == ID.seek {
                    if let id = seek.body.child(ID.seekID)?.uint, let position = seek.body.child(ID.seekPosition)?.uint {
                        index[UInt32(truncatingIfNeeded: id)] = origin &+ Int64(clamping: position)
                    }
                }
            case ID.info:
                scale = min(max(Int64(clamping: body.child(ID.timecodeScale)?.uint ?? 1_000_000), 1), 1_000_000_000)
                duration = body.child(ID.duration)?.float ?? 0
            case ID.tracks:
                tracks = body.children.filter { $0.id == ID.trackEntry }.map { Track($0.body) }
            case ID.cues:
                for point in body.children where point.id == ID.cuePoint {
                    guard let time = point.body.child(ID.cueTime)?.uint else { continue }
                    for position in point.body.children where position.id == ID.cueTrackPositions {
                        guard let track = position.body.child(ID.cueTrack)?.uint,
                              let cluster = position.body.child(ID.cueClusterPosition)?.uint else { continue }
                        cues.append((track, time, origin &+ Int64(clamping: cluster)))
                    }
                }
            default: break
            }
        }

        while firstCluster == nil, cursor.offset < end {
            let start = cursor.offset
            guard let element = try await cursor.element() else { break }
            switch element.id {
            case ID.cluster: firstCluster = start
            case ID.seekHead, ID.info, ID.tracks, ID.cues: try await read(element, &cursor)
            default:
                guard let size = element.size else { throw Failure.damaged }
                cursor.offset &+= size
            }
        }
        for id in [ID.info, ID.tracks, ID.cues] where !found.contains(id) {
            guard let position = index[id] else { continue }
            var aside = MatroskaCursor(reader: reader, offset: position)
            guard let element = try await aside.element(), element.id == id else { continue }
            try await read(element, &aside)
        }

        durationNs = Int64(min(max(duration * Double(scale), 0), 1e18))
        guard let firstCluster, let video = tracks.first(where: { $0.kind == .video }) else { throw Failure.damaged }
        var previous = Int64.min
        for cue in cues.filter({ $0.track == video.number }).sorted(by: { $0.time < $1.time }) {
            guard let time = nanoseconds(Int64(clamping: cue.time)), time > previous else { continue }
            previous = time
            keyFrames.append(KeyFrame(timeNs: time, cluster: keyFrames.isEmpty ? firstCluster : cue.cluster))
        }
        if keyFrames.isEmpty || durationNs <= 0 {
            hasIndex = false
            keyFrames = [KeyFrame(timeNs: 0, cluster: firstCluster)]
        }
    }

    /// Date en nanosecondes ; `nil` au-delà de trente ans, valeur d'un fichier abîmé.
    private func nanoseconds(_ time: Int64) -> Int64? {
        let limit = Int64(1e18) / scale
        return (-limit...limit).contains(time) ? time * scale : nil
    }

    func track(_ number: UInt64) -> Track? { tracks.first { $0.number == number } }

    /// Lit les blocs de l'image clé `index` jusqu'à l'image clé `stop` (exclue),
    /// dans l'ordre du fichier.
    func blocks(from index: Int, to stop: Int, reader: RangeReader, _ body: (Block, Track) throws -> Void) async throws {
        guard let video = tracks.first(where: { $0.kind == .video })?.number, keyFrames.indices.contains(index) else { return }
        let known = Dictionary(tracks.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        // Les dates de l'index sont parfois arrondies autrement que celles des blocs.
        let slack = scale
        var hasStarted = index == 0
        var cursor = MatroskaCursor(reader: reader, offset: keyFrames[index].cluster)
        var clusterTime: Int64 = 0

        func take(_ block: Block?) throws -> Bool {
            guard let block, let track = known[block.track] else { return true }
            if block.track == video, block.isKey {
                if stop < keyFrames.count, block.timeNs >= keyFrames[stop].timeNs - slack { return false }
                if block.timeNs >= keyFrames[index].timeNs - slack { hasStarted = true }
            }
            if hasStarted { try body(block, track) }
            return true
        }

        while cursor.offset < end {
            guard let element = try await cursor.element() else { return }
            switch element.id {
            case ID.cluster: continue            // ses enfants suivent
            case ID.timecode:
                clusterTime = Int64(clamping: EBML(try await cursor.data(Int(element.size ?? 0))).uint)
            case ID.simpleBlock:
                let data = try await cursor.data(Int(element.size ?? 0))
                guard try take(parse(data, clusterTime, known, isKey: nil, duration: nil)) else { return }
            case ID.blockGroup:
                let group = EBML(try await cursor.data(Int(element.size ?? 0)))
                guard let data = group.child(ID.block)?.bytes else { continue }
                let duration = group.child(ID.blockDuration).flatMap { nanoseconds(Int64(clamping: $0.uint)) }
                let isKey = group.child(ID.referenceBlock) == nil
                guard try take(parse(data, clusterTime, known, isKey: isKey, duration: duration)) else { return }
            default:
                guard let size = element.size else { throw Failure.damaged }
                cursor.offset &+= size
            }
        }
    }

    private func parse(_ data: Data, _ clusterTime: Int64, _ known: [UInt64: Track], isKey: Bool?, duration: Int64?) throws -> Block? {
        var bytes = EBML(data)
        guard let number = bytes.vint(), let track = known[number], track.kind != .other else { return nil }
        guard let high = bytes.byte(), let low = bytes.byte(), let flags = bytes.byte() else { throw Failure.damaged }
        let time = clusterTime &+ Int64(Int16(bitPattern: UInt16(high) << 8 | UInt16(low)))
        guard var frames = bytes.laced(flags >> 1 & 3) else { throw Failure.damaged }
        if let header = track.strippedHeader { frames = frames.map { header + $0 } }
        if track.isDeflated { frames = frames.compactMap(Self.inflate) }
        guard let timeNs = nanoseconds(time) else { throw Failure.damaged }
        return Block(track: number, timeNs: timeNs, durationNs: duration, isKey: isKey ?? (flags & 0x80 != 0), frames: frames)
    }

    private static func inflate(_ data: Data) -> Data? {
        guard data.count > 2 else { return nil }
        let source = [UInt8](data.dropFirst(2))
        var capacity = max(64 << 10, source.count * 8)
        while capacity <= 64 << 20 {
            var output = [UInt8](repeating: 0, count: capacity)
            let written = compression_decode_buffer(&output, capacity, source, source.count, nil, COMPRESSION_ZLIB)
            guard written > 0 else { return nil }
            if written < capacity { return Data(output.prefix(written)) }
            capacity *= 4
        }
        return nil
    }

    enum ID {
        static let ebml: UInt32 = 0x1A45DFA3, segment: UInt32 = 0x18538067
        static let seekHead: UInt32 = 0x114D9B74, seek: UInt32 = 0x4DBB, seekID: UInt32 = 0x53AB, seekPosition: UInt32 = 0x53AC
        static let info: UInt32 = 0x1549A966, timecodeScale: UInt32 = 0x2AD7B1, duration: UInt32 = 0x4489
        static let tracks: UInt32 = 0x1654AE6B, trackEntry: UInt32 = 0xAE
        static let cues: UInt32 = 0x1C53BB6B, cuePoint: UInt32 = 0xBB, cueTime: UInt32 = 0xB3
        static let cueTrackPositions: UInt32 = 0xB7, cueTrack: UInt32 = 0xF7, cueClusterPosition: UInt32 = 0xF1
        static let cluster: UInt32 = 0x1F43B675, timecode: UInt32 = 0xE7, simpleBlock: UInt32 = 0xA3
        static let blockGroup: UInt32 = 0xA0, block: UInt32 = 0xA1, blockDuration: UInt32 = 0x9B, referenceBlock: UInt32 = 0xFB
    }
}

extension MatroskaFile.Track {
    init(_ entry: EBML) {
        number = entry.child(0xD7)?.uint ?? 0
        switch entry.child(0x83)?.uint {
        case 1: kind = .video
        case 2: kind = .audio
        case 17: kind = .subtitle
        default: kind = .other
        }
        codec = entry.child(0x86)?.string ?? ""
        codecPrivate = entry.child(0x63A2)?.bytes
        // « und » vaut pour une langue inconnue ; absente, la norme dit anglais,
        // mais l'affirmer tromperait plus souvent qu'autre chose.
        language = (entry.child(0x22B59D)?.string ?? entry.child(0x22B59C)?.string).flatMap { $0 == "und" || $0.isEmpty ? nil : $0 }
        name = entry.child(0x536E)?.string
        isDefault = entry.child(0x88)?.uint != 0
        isForced = entry.child(0x55AA)?.uint == 1
        // Beaucoup de fichiers ne le disent que dans le nom.
        let title = (name ?? "").lowercased().filter { !$0.isWhitespace }
        isSecondary = entry.child(0x55AF)?.uint == 1 || entry.child(0x55AC)?.uint == 1
            || ["comment", "audiodescription", "descriptive"].contains { title.contains($0) }
        frameDurationNs = entry.child(0x23E383).map(\.uint).flatMap { (1_000_000...10_000_000_000).contains($0) ? $0 : nil }

        if let video = entry.child(0xE0) {
            width = Int(min(video.child(0xB0)?.uint ?? 0, 65_535))
            height = Int(min(video.child(0xBA)?.uint ?? 0, 65_535))
            if let box = video.child(0x55B0) {
                color.matrix = box.child(0x55B1)?.uint
                color.isFullRange = box.child(0x55B9)?.uint == 2
                color.transfer = box.child(0x55BA)?.uint
                color.primaries = box.child(0x55BB)?.uint
                color.maxCLL = box.child(0x55BC)?.uint
                color.maxFALL = box.child(0x55BD)?.uint
                if let mastering = box.child(0x55D0) {
                    let values = (UInt32(0x55D1)...0x55DA).compactMap { mastering.child($0)?.float }
                    if values.count == 10 { color.mastering = values }
                }
            }
        }
        if let audio = entry.child(0xE1) {
            sampleRate = min(max(audio.child(0xB5)?.float ?? 8000, 1), 768_000)
            channels = Int(min(audio.child(0x9F)?.uint ?? 1, 64))
        }
        // Dolby Vision : « dvcC » ou « dvvC » dans une extension de bloc.
        for mapping in entry.children where mapping.id == 0x41E4 {
            let type = mapping.body.child(0x41E7)?.uint
            if type == 0x6476_6343 || type == 0x6476_7643 { dolbyVision = mapping.body.child(0x41ED)?.bytes }
        }
        for encoding in entry.child(0x6D80)?.children ?? [] where encoding.id == 0x6240 {
            guard let compression = encoding.body.child(0x5034), encoding.body.child(0x5033)?.uint ?? 0 == 0 else {
                isReadable = false
                continue
            }
            switch compression.child(0x4254)?.uint ?? 0 {
            case 0: isDeflated = true
            case 3: strippedHeader = compression.child(0x4255)?.bytes
            default: isReadable = false
            }
        }
    }
}

/// Avance dans le fichier élément par élément.
struct MatroskaCursor {
    struct Element { let id: UInt32; let size: Int64? }

    let reader: RangeReader
    var offset: Int64
    private var window = Data()
    private var windowStart: Int64 = 0

    init(reader: RangeReader, offset: Int64) {
        self.reader = reader
        self.offset = offset
    }

    /// En-tête de l'élément suivant ; `nil` à la fin du fichier. Taille `nil` :
    /// non précisée (fichier écrit en direct).
    mutating func element() async throws -> Element? {
        var bytes = EBML(try await peek(12))
        let available = bytes.count
        guard available > 1, let id = bytes.id() else { return nil }
        guard let (size, length) = bytes.size() else { return nil }
        offset += Int64(id.length + length)
        return Element(id: id.value, size: size)
    }

    mutating func data(_ count: Int) async throws -> Data {
        guard count >= 0, count < 256 << 20 else { throw MatroskaFile.Failure.damaged }
        let data = try await peek(count)
        guard data.count == count else { throw MatroskaFile.Failure.damaged }
        offset += Int64(count)
        return data
    }

    /// Petite fenêtre en mémoire : la plupart des éléments tiennent en quelques octets.
    private mutating func peek(_ count: Int) async throws -> Data {
        guard (0...1 << 50).contains(offset) else { throw MatroskaFile.Failure.damaged }
        var start = offset - windowStart
        if start < 0 || start + Int64(count) > Int64(window.count) {
            window = try await reader.read(at: offset, count: max(count, 256 << 10))
            windowStart = offset
            start = 0
        }
        let from = window.startIndex + Int(start)
        return window[from ..< min(window.endIndex, from + count)]
    }
}

/// Suite d'éléments EBML déjà en mémoire, ou valeur de l'un d'eux.
struct EBML {
    let bytes: Data
    private var position: Int

    init(_ bytes: Data) {
        self.bytes = bytes
        position = bytes.startIndex
    }

    var count: Int { bytes.endIndex - position }

    mutating func byte() -> UInt8? {
        guard position < bytes.endIndex else { return nil }
        defer { position += 1 }
        return bytes[position]
    }

    mutating func take(_ count: Int) -> Data? {
        guard count >= 0, count <= self.count else { return nil }
        defer { position += count }
        return bytes[position ..< position + count]
    }

    mutating func id() -> (value: UInt32, length: Int)? {
        guard let first = byte(), first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        guard length <= 4 else { return nil }
        var value = UInt32(first)
        for _ in 1 ..< length {
            guard let next = byte() else { return nil }
            value = value << 8 | UInt32(next)
        }
        return (value, length)
    }

    /// Taille `nil` : tous les bits à un, « inconnue ».
    mutating func size() -> (value: Int64?, length: Int)? {
        guard let first = byte(), first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        var value = UInt64(first) & (0xFF >> UInt64(length))
        var isUnknown = value == 0xFF >> UInt64(length)
        for _ in 1 ..< length {
            guard let next = byte() else { return nil }
            value = value << 8 | UInt64(next)
            isUnknown = isUnknown && next == 0xFF
        }
        return (isUnknown ? nil : Int64(clamping: value), length)
    }

    mutating func vint() -> UInt64? { size().flatMap { $0.value }.map { UInt64($0) } }

    struct Child { let id: UInt32; let body: EBML }

    var children: [Child] {
        var copy = self, found: [Child] = []
        while copy.count > 0 {
            guard let id = copy.id(), let size = copy.size() else { break }
            let length = Int(clamping: size.value ?? Int64(copy.count))
            guard let body = copy.take(min(length, copy.count)) else { break }
            found.append(Child(id: id.value, body: EBML(body)))
        }
        return found
    }

    func child(_ id: UInt32) -> EBML? { children.first { $0.id == id }?.body }

    // MARK: Valeurs

    var uint: UInt64 { bytes.suffix(8).reduce(0) { $0 << 8 | UInt64($1) } }
    var float: Double {
        let value: Double
        switch bytes.count {
        case 4: value = Double(Float(bitPattern: UInt32(truncatingIfNeeded: uint)))
        case 8: value = Double(bitPattern: uint)
        default: value = 0
        }
        return value.isFinite ? value : 0
    }
    var string: String { String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self) }

    /// Découpe un bloc qui regroupe plusieurs morceaux (`lacing`).
    mutating func laced(_ mode: UInt8) -> [Data]? {
        guard mode != 0 else { return take(count).map { [$0] } }
        guard let more = byte() else { return nil }
        let total = Int(more) + 1
        var sizes: [Int] = []
        switch mode {
        case 1:                                     // Xiph : suite de 255
            for _ in 1 ..< total {
                var size = 0
                while true {
                    guard let next = byte() else { return nil }
                    size += Int(next)
                    if next != 255 { break }
                }
                sizes.append(size)
            }
        case 2:                                     // parts égales
            guard count % total == 0 else { return nil }
            sizes = Array(repeating: count / total, count: total - 1)
        default:                                    // EBML : taille, puis écarts
            guard total > 1 else { break }
            guard let first = vint() else { return nil }
            sizes.append(Int(clamping: first))
            while sizes.count < total - 1 {
                guard let delta = size(), let value = delta.value else { return nil }
                let bias = (Int64(1) << (7 * delta.length - 1)) - 1
                sizes.append(sizes[sizes.count - 1] &+ Int(value - bias))
            }
        }
        var frames: [Data] = []
        for size in sizes {
            guard let frame = take(size) else { return nil }
            frames.append(frame)
        }
        guard let last = take(count) else { return nil }
        frames.append(last)
        return frames
    }
}
