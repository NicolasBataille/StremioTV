import CoreGraphics
import Foundation

/// Blocs de sous-titres déposés par le flux, qui travaille hors de l'écran.
/// `@unchecked` : tout passe par le verrou.
final class SubtitleInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(track: UInt64, entry: SubtitleTimeline.Entry)] = []

    func add(_ block: MatroskaFile.Block, track: UInt64) {
        guard let data = block.frames.first else { return }
        let start = block.timeNs / 1_000_000
        // Copié : le bloc retiendrait en mémoire tout le morceau de fichier lu autour.
        let entry = SubtitleTimeline.Entry(startMs: start, endMs: block.durationNs.map { start + $0 / 1_000_000 }, data: Data(data))
        lock.withLock { entries.append((track, entry)) }
    }

    func take() -> [(track: UInt64, entry: SubtitleTimeline.Entry)] {
        lock.withLock { defer { entries = [] }; return entries }
    }
}

/// Sous-titres contenus dans un MKV. Ils arrivent avec l'image, un peu en avance ;
/// toutes les pistes sont gardées, pour passer de l'une à l'autre sans attendre.
struct SubtitleTimeline {
    private static let text: Set<String> = ["S_TEXT/UTF8", "S_TEXT/ASS", "S_TEXT/SSA", "S_TEXT/WEBVTT", "S_ASS", "S_SSA"]
    private static let pictures = "S_HDMV/PGS"
    /// Les images pèsent : au-delà de deux minutes en arrière, on les oublie.
    private static let pictureMemoryMs: Int64 = 120_000

    let inbox = SubtitleInbox()
    var tracks: [MatroskaFile.Track] = []
    /// Pistes que l'on sait afficher.
    var readable: [MatroskaFile.Track] { tracks.filter { Self.text.contains($0.codec) || $0.codec == Self.pictures } }

    struct Entry: Sendable { let startMs: Int64; let endMs: Int64?; let data: Data }
    private var entries: [UInt64: [Entry]] = [:]
    private var cache: (track: UInt64, key: [Int64], cues: [SubtitleCue])?

    /// Ce qui s'affiche à cet instant (date dans le fichier).
    mutating func cues(track number: UInt64, at nowMs: Int64) -> [SubtitleCue] {
        collect(nowMs)
        guard let track = tracks.first(where: { $0.number == number }), let all = entries[number] else { return [] }
        let isPicture = track.codec == Self.pictures
        // Rangés par date : rien à chercher après l'instant présent.
        let past = all.partitioningIndex { $0.startMs > nowMs }
        let current: [Int]
        if isPicture {
            current = past > 0 ? [past - 1] : []
        } else {
            current = (max(0, past - 40) ..< past).filter { nowMs < all[$0].endMs ?? .max }
        }
        let key = current.map { all[$0].startMs } + current.map { Int64(all[$0].data.count) }
        if let cache, cache.track == number, cache.key == key { return cache.cues }
        let cues: [SubtitleCue] = isPicture
            ? current.flatMap { PictureSubtitle.cues(all[...$0].map { ($0.startMs, $0.data) }) }
            : current.compactMap { index in
                SubtitleText.content(all[index].data, codec: track.codec).map {
                    SubtitleCue(startMs: all[index].startMs, endMs: all[index].endMs ?? .max, content: $0)
                }
            }
        cache = (number, key, cues)
        return cues
    }

    /// Range ce qui est arrivé. À appeler sans cesse, même sans sous-titres à
    /// l'écran : sinon ceux de tout le film s'entassent.
    mutating func collect(_ nowMs: Int64) {
        for (track, entry) in inbox.take() {
            guard let codec = readable.first(where: { $0.number == track })?.codec else { continue }
            var list = entries[track] ?? []
            let place = list.partitioningIndex { $0.startMs > entry.startMs }
            // Un saut en arrière fait relire les mêmes blocs.
            let twins = list[..<place].reversed().prefix { $0.startMs == entry.startMs }
            if !twins.contains(where: { $0.data == entry.data }) { list.insert(entry, at: place) }
            if codec == Self.pictures {
                list.removeFirst(list.partitioningIndex { $0.startMs > nowMs - Self.pictureMemoryMs })
            }
            entries[track] = list
        }
    }
}

private extension Array {
    /// Premier rang qui vérifie la condition, dans un tableau déjà rangé.
    func partitioningIndex(_ isAfter: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if isAfter(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// Sous-titres en images des Blu-ray (PGS). Chaque bloc redit ce qui est à
/// l'écran : des objets, une palette, des places ; aucun objet = on efface.
enum PictureSubtitle {
    private struct Object { var width = 0; var height = 0; var data = Data() }

    /// Dessine le dernier bloc. Il peut réutiliser des objets des précédents,
    /// jusqu'au dernier « départ » (`epoch`).
    static func cues(_ blocks: [(timeMs: Int64, data: Data)]) -> [SubtitleCue] {
        guard let last = blocks.last, isComposition(last.data, startsEpoch: nil) else { return [] }
        let first = blocks.lastIndex { isComposition($0.data, startsEpoch: true) } ?? blocks.count - 1
        var objects: [Int: Object] = [:], palettes: [Int: [UInt32]] = [:]
        var canvas = CGSize.zero, paletteId = 0
        var places: [(object: Int, x: Int, y: Int, crop: CGRect?)] = []

        for block in blocks[first...] {
            forEachPart(block.data) { type, body in
                var bytes = EBML(body)
                func number(_ count: Int) -> Int { bytes.take(count)?.reduce(0) { $0 << 8 | Int($1) } ?? 0 }
                switch type {
                case 0x16:                                          // composition
                    canvas = CGSize(width: number(2), height: number(2))
                    _ = number(5)                                   // cadence, numéro, état, mise à jour
                    paletteId = number(1)
                    places = []
                    for _ in 0 ..< number(1) {
                        let object = number(2)
                        _ = number(1)
                        let isCropped = number(1) & 0x80 != 0
                        let x = number(2), y = number(2)
                        let crop = isCropped ? CGRect(x: number(2), y: number(2), width: number(2), height: number(2)) : nil
                        places.append((object, x, y, crop))
                    }
                case 0x14:                                          // palette
                    let id = number(1)
                    _ = number(1)
                    var palette = palettes[id] ?? [UInt32](repeating: 0, count: 256)
                    while bytes.count >= 5 {
                        let index = number(1)
                        palette[index] = color(y: number(1), cr: number(1), cb: number(1), alpha: number(1), isHD: canvas.height > 576)
                    }
                    palettes[id] = palette
                case 0x15:                                          // objet, parfois en morceaux
                    let id = number(2)
                    _ = number(1)
                    if number(1) & 0x80 != 0 {
                        _ = number(3)
                        objects[id] = Object(width: number(2), height: number(2), data: bytes.take(bytes.count) ?? Data())
                    } else {
                        objects[id]?.data.append(bytes.take(bytes.count) ?? Data())
                    }
                default: break
                }
            }
        }
        guard canvas.width > 0, canvas.height > 0, let palette = palettes[paletteId] else { return [] }
        return places.compactMap { place in
            guard let object = objects[place.object], var image = image(object, palette) else { return nil }
            if let crop = place.crop { image = image.cropping(to: crop) ?? image }
            let frame = CGRect(x: CGFloat(place.x) / canvas.width, y: CGFloat(place.y) / canvas.height,
                               width: CGFloat(image.width) / canvas.width, height: CGFloat(image.height) / canvas.height)
            return SubtitleCue(startMs: last.timeMs, endMs: .max, content: .image(image, frame))
        }
    }

    private static func forEachPart(_ data: Data, _ body: (UInt8, Data) -> Void) {
        var bytes = EBML(data)
        while let type = bytes.byte(), let high = bytes.byte(), let low = bytes.byte(),
              let part = bytes.take(Int(high) << 8 | Int(low)) { body(type, part) }
    }

    private static func isComposition(_ data: Data, startsEpoch: Bool?) -> Bool {
        var found = false
        forEachPart(data) { type, body in
            if type == 0x16, body.count >= 11 { found = startsEpoch == nil || body[body.startIndex + 7] & 0xC0 != 0 }
        }
        return found
    }

    /// YCbCr vers RVB, prémultiplié.
    private static func color(y: Int, cr: Int, cb: Int, alpha: Int, isHD: Bool) -> UInt32 {
        let luma = 1.164 * Double(y - 16), red = Double(cr - 128), blue = Double(cb - 128)
        let rgb = isHD
            ? [luma + 1.793 * red, luma - 0.213 * blue - 0.533 * red, luma + 2.112 * blue]
            : [luma + 1.596 * red, luma - 0.392 * blue - 0.813 * red, luma + 2.017 * blue]
        let parts = rgb.map { UInt32(min(max($0, 0), 255) * Double(alpha) / 255) }
        return parts[0] | parts[1] << 8 | parts[2] << 16 | UInt32(alpha) << 24
    }

    /// Chaque ligne est une suite de répétitions d'une couleur.
    private static func image(_ object: Object, _ palette: [UInt32]) -> CGImage? {
        let width = object.width, height = object.height
        guard (1...4096).contains(width), (1...4096).contains(height) else { return nil }
        var pixels = [UInt32](repeating: 0, count: width * height)
        var bytes = EBML(object.data)
        var x = 0, y = 0
        while y < height, let first = bytes.byte() {
            var length = 1, index = Int(first)
            if first == 0 {
                guard let flags = bytes.byte() else { break }
                if flags == 0 { x = 0; y += 1; continue }
                length = Int(flags & 0x3F)
                if flags & 0x40 != 0 { length = length << 8 | Int(bytes.byte() ?? 0) }
                index = flags & 0x80 != 0 ? Int(bytes.byte() ?? 0) : 0
            }
            let end = min(x + length, width)
            if x < end, palette[index] != 0 { for column in x ..< end { pixels[y * width + column] = palette[index] } }
            x = end
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
