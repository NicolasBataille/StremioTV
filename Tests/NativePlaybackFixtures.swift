import Foundation

/// Petit film Matroska de 10 s : images à 25 par seconde avec des images B, deux
/// pistes AC-3, une de sous-titres.
struct TestMovie {
    enum Lacing: UInt8, CaseIterable { case none = 0, xiph, fixed, ebml }

    let data: Data
    /// Ce qui doit ressortir, dans l'ordre du fichier.
    let pictures: [(timeMs: Int, data: Data)]
    let sounds: [Data]

    /// `gap` : octets vides après chaque groupe d'images, pour que le film s'étale
    /// comme un vrai.
    init(dolbyVision: (profile: UInt8, compatibility: UInt8)? = nil, hasDolbyLayer: Bool = false, hasDolbySettings: Bool = false,
         transfer: UInt64 = 16, lacing: Lacing = .none, stripsHeader: Bool = false, audioCodec: String = "A_AC3", englishCodec: String? = nil, englishName: String? = nil, hasCues: Bool = true, gap: Int = 0) {
        func nal(_ type: UInt8, _ body: [UInt8]) -> Data { Data([0, 0, 0, UInt8(body.count + 2), type << 1, 1] + body) }
        func sound(_ track: UInt8, _ index: Int) -> Data {
            var frame = Data(hex: "0b77d6d80040ebf8") + Data(count: 120)       // 32 kbit/s : 128 octets
            frame[20] = UInt8(index & 0xFF); frame[21] = UInt8(index >> 8); frame[127] = track
            return frame
        }

        // 250 images ; dans chaque groupe de quatre, la dernière affichée est
        // décodée en premier.
        var pictures: [(timeMs: Int, data: Data)] = []
        for group in 0 ..< 5 {
            var order = [0]
            for start in stride(from: 1, to: 50, by: 4) { order += [start + 3, start, start + 1, start + 2].filter { $0 < 50 } }
            for index in order {
                let number = group * 50 + index
                pictures.append((number * 40, nal(index == 0 ? 19 : 1, [UInt8(number & 0xFF), UInt8(number >> 8)])))
            }
        }
        let perBlock = lacing == .none ? 1 : 3
        let count = 312 / perBlock * perBlock
        self.pictures = pictures
        sounds = (0 ..< count).map { sound(2, $0) }

        func block(_ track: UInt8, _ time: Int, _ flags: UInt8, _ body: Data) -> Data {
            Data([0x80 | track, UInt8(time >> 8), UInt8(time & 0xFF), flags]) + body
        }
        func laced(_ frames: [Data]) -> Data {
            let sizes: [UInt8]
            switch lacing {
            case .none: return frames[0]
            case .xiph: sizes = [2, 128, 128]
            case .fixed: sizes = [2]
            case .ebml: sizes = [2, 0x40, 128, 0xBF]            // 128, puis écart nul
            }
            return Data(sizes) + frames.reduce(Data(), +)
        }

        var clusters: [Data] = []
        for group in 0 ..< 5 {
            let start = group * 2000
            var children: [(time: Int, data: Data)] = []
            for (offset, picture) in pictures[group * 50 ..< group * 50 + 50].enumerated() {
                var body = picture.data
                if hasDolbySettings || hasDolbyLayer { body += nal(62, [1, 2, 3]) }
                if hasDolbyLayer { body += nal(63, [4, 5, 6, 7]) }
                if stripsHeader { body = body.dropFirst(3) }
                children.append((start + offset * 40, Self.element(0xA3, block(1, picture.timeMs - start, offset == 0 ? 0x80 : 0, body))))
            }
            for index in stride(from: 0, to: count, by: perBlock) where (start ..< start + 2000).contains(index * 32) {
                for track in [UInt8(2), 3] {
                    let body = laced((index ..< index + perBlock).map { sound(track, $0) })
                    children.append((index * 32 + 1, Self.element(0xA3, block(track, index * 32 - start, 0x80 | lacing.rawValue << 1, body))))
                }
            }
            for line in [group * 2, group * 2 + 1] {
                let text = block(4, line * 1000 - start, 0, Data("Ligne \(line)".utf8))
                children.append((line * 1000 + 2, Self.element(0xA0, Self.element(0xA1, text) + Self.element(0x9B, uint: 800))))
            }
            let ordered = children.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element.data)
            // L'image clé en tête, comme dans un vrai fichier.
            clusters.append(Self.element(0x1F43B675, Self.element(0xE7, uint: UInt64(start)) + ordered.reduce(Data(), +))
                + (gap > 0 ? Self.element(0xEC, Data(count: gap)) : Data()))
        }

        var video = Self.element(0xD7, uint: 1) + Self.element(0x83, uint: 1) + Self.element(0x86, Data("V_MPEGH/ISO/HEVC".utf8))
        video += Self.element(0x63A2, Data(repeating: 0, count: 21) + Data([3, 0, 0, 0]))
        video += Self.element(0x23E383, uint: 40_000_000)
        let color = Self.element(0x55B1, uint: 9) + Self.element(0x55BA, uint: transfer) + Self.element(0x55BB, uint: 9)
        video += Self.element(0xE0, Self.element(0xB0, uint: 1920) + Self.element(0xBA, uint: 1080) + Self.element(0x55B0, color))
        if let (profile, compatibility) = dolbyVision {
            let config = Data([1, 0, profile << 1, 0x2D, compatibility << 4]) + Data(count: 19)
            video += Self.element(0x41E4, Self.element(0x41E7, uint: profile < 8 ? 0x6476_6343 : 0x6476_7643) + Self.element(0x41ED, config))
        }
        if stripsHeader {
            let compression = Self.element(0x4254, uint: 3) + Self.element(0x4255, Data(count: 3))
            video += Self.element(0x6D80, Self.element(0x6240, Self.element(0x5034, compression)))
        }
        func other(_ number: UInt64, _ kind: UInt64, _ codec: String, _ language: String) -> Data {
            Self.element(0xAE, Self.element(0xD7, uint: number) + Self.element(0x83, uint: kind) + Self.element(0x86, Data(codec.utf8))
                + Self.element(0x22B59C, Data(language.utf8)) + Self.element(0x88, uint: number == 2 ? 1 : 0)
                + (number == 3 ? englishName.map { Self.element(0x536E, Data($0.utf8)) } ?? Data() : Data()))
        }
        let tracks = Self.element(0x1654AE6B, Self.element(0xAE, video) + other(2, 2, audioCodec, "fre") + other(3, 2, englishCodec ?? audioCodec, "eng")
            + other(4, 17, "S_TEXT/UTF8", "fre"))
        let info = Self.element(0x1549A966, Self.element(0x2AD7B1, uint: 1_000_000) + Self.element(0x4489, uint: (10_000.0).bitPattern))

        // L'index est à la fin ; le sommaire du début dit où.
        func contents(_ position: UInt64) -> Data {
            Self.element(0x114D9B74, Self.element(0x4DBB, Self.element(0x53AB, Data([0x1C, 0x53, 0xBB, 0x6B])) + Self.element(0x53AC, uint: position)))
        }
        var position = contents(0).count + info.count + tracks.count
        var cues = Data()
        for (index, cluster) in clusters.enumerated() {
            let place = Self.element(0xF7, uint: 1) + Self.element(0xF1, uint: UInt64(position))
            cues += Self.element(0xBB, Self.element(0xB3, uint: UInt64(index * 2000)) + Self.element(0xB7, place))
            position += cluster.count
        }
        var body = hasCues ? contents(UInt64(position)) : Data()
        body += info + tracks + clusters.reduce(Data(), +)
        if hasCues { body += Self.element(0x1C53BB6B, cues) }
        data = Self.element(0x1A45DFA3, Data()) + Self.element(0x18538067, body)
    }

    private static func element(_ id: UInt32, _ body: Data) -> Data {
        let name = withUnsafeBytes(of: id.bigEndian) { Data($0.drop { $0 == 0 }) }
        return name + withUnsafeBytes(of: (UInt64(body.count) | 1 << 56).bigEndian) { Data($0) } + body
    }

    private static func element(_ id: UInt32, uint value: UInt64) -> Data {
        element(id, withUnsafeBytes(of: value.bigEndian) { Data($0) })
    }
}

/// Segment MP4 relu : ce que le lecteur d'Apple y trouvera.
struct MP4Segment {
    struct Track {
        var decoded: [Int64] = []
        var shown: [Int64] = []
        var keys: [Bool] = []
        var payloads: [Data] = []
    }
    var video = Track()
    var audio = Track()

    init?(_ data: Data) {
        let data = Data(data)
        func number(_ place: Int, _ count: Int = 4) -> Int { data[place ..< place + count].reduce(0) { $0 << 8 | Int($1) } }
        func boxes(_ range: Range<Int>) -> [(name: String, body: Range<Int>)] {
            var found: [(String, Range<Int>)] = [], place = range.lowerBound
            while place + 8 <= range.upperBound {
                let size = number(place)
                guard size >= 8, place + size <= range.upperBound else { return [] }
                found.append((String(decoding: data[place + 4 ..< place + 8], as: UTF8.self), place + 8 ..< place + size))
                place += size
            }
            return found
        }
        let top = boxes(0 ..< data.count)
        guard top.map(\.name) == ["moof", "mdat"] else { return nil }
        for traf in boxes(top[0].body) where traf.name == "traf" {
            let parts = Dictionary(uniqueKeysWithValues: boxes(traf.body).map { ($0.name, $0.body.lowerBound) })
            guard let tfhd = parts["tfhd"], let tfdt = parts["tfdt"], let trun = parts["trun"] else { return nil }
            let isVideo = number(tfhd + 4) == 1
            var track = Track(), date = Int64(number(tfdt + 4, 8)), place = number(trun + 8), entry = trun + 12
            for _ in 0 ..< number(trun + 4) {
                track.decoded.append(date)
                let size = number(entry + 4)
                guard place + size <= data.count else { return nil }
                track.payloads.append(Data(data[place ..< place + size]))
                if isVideo {
                    track.keys.append(number(entry + 8) == 0x0200_0000)
                    track.shown.append(date + Int64(Int32(truncatingIfNeeded: number(entry + 12))))
                }
                date += Int64(number(entry))
                place += size
                entry += isVideo ? 16 : 8
            }
            if isVideo { video = track } else { audio = track }
        }
    }
}

/// Hasard reproductible : un échec se rejoue à l'identique.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ value >> 30) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ value >> 27) &* 0x94D0_49BB_1331_11EB
        return value ^ value >> 31
    }
}

extension Data {
    init(hex: String) {
        self.init()
        var rest = hex[...]
        while rest.count >= 2 {
            append(UInt8(rest.prefix(2), radix: 16) ?? 0)
            rest = rest.dropFirst(2)
        }
    }
}

/// Serveur de fichier qui sait (ou non) en envoyer des morceaux, et tomber en panne.
final class StubFileServer: URLProtocol {
    static let content: Data = {
        var random = Seeded(state: 1)
        var data = Data(capacity: 9_000_000)
        while data.count < 9_000_000 { withUnsafeBytes(of: random.next()) { data.append(contentsOf: $0) } }
        return data
    }()
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    nonisolated(unsafe) private static var remainingFailures = 0
    nonisolated(unsafe) static var ignoresRange = false
    /// Servi à la place de `content`.
    nonisolated(unsafe) static var file: Data?
    nonisolated(unsafe) static var delay: TimeInterval = 0

    /// Réponses menées à terme, sans que le client s'en aille avant.
    nonisolated(unsafe) private static var completed = 0
    static var answers: Int { lock.withLock { completed } }
    static var requests: [String] { lock.withLock { log } }
    static var failures: Int { get { lock.withLock { remainingFailures } } set { lock.withLock { remainingFailures = newValue } } }
    static func reset() { lock.withLock { log = []; remainingFailures = 0; ignoresRange = false; file = nil; delay = 0; completed = 0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var isStopped = false
    override func stopLoading() { Self.lock.withLock { isStopped = true } }

    override func startLoading() {
        guard let url = request.url else { return }
        let range = request.value(forHTTPHeaderField: "Range") ?? ""
        let fails = Self.lock.withLock { () -> Bool in
            Self.log.append(range)
            guard Self.remainingFailures > 0 else { return false }
            Self.remainingFailures -= 1
            return true
        }
        let bounds = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
        let content = Self.file ?? Self.content, total = content.count
        var headers: [String: String] = [:], body = Data(), status = 200
        if fails { status = 503 } else if Self.ignoresRange || bounds.count != 2 { body = content.prefix(1000) } else {
            status = 206
            body = content[bounds[0] ... min(bounds[1], total - 1)]
            headers["Content-Range"] = "bytes \(bounds[0])-\(bounds[1])/\(total)"
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        nonisolated(unsafe) let loader = self       // le verrou garde `isStopped`, le reste ne change plus
        let answer = body
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.delay) {
            guard Self.lock.withLock({ () -> Bool in
                if !loader.isStopped { Self.completed += 1 }
                return !loader.isStopped
            }) else { return }
            loader.client?.urlProtocol(loader, didReceive: response, cacheStoragePolicy: .notAllowed)
            loader.client?.urlProtocol(loader, didLoad: answer)
            loader.client?.urlProtocolDidFinishLoading(loader)
        }
    }
}
