import Foundation

/// Lit l'en-tête d'un bloc AC-3 ou E-AC-3 pour décrire la piste au lecteur
/// d'Apple (ETSI TS 102 366, annexes E et F ; Atmos : TS 103 420).
struct DolbyAudio: Sendable {
    let isEnhanced: Bool
    let sampleRate: Int
    /// Échantillons par bloc Matroska.
    let samples: Int
    let channels: Int
    /// Contenu de la boîte `dac3` ou `dec3`.
    let configuration: Data
    let hasAtmos: Bool

    private struct Header {
        var type = 0, substream = 0, size = 0, rateCode = 0, blocks = 6
        var mode = 0, hasLFE = false, version = 0, service = 0, rateIndex = 0
        var channelMap = 0
        var atmos = 0
        var sampleRate: Int { [48_000, 44_100, 32_000][min(rateCode, 2)] }
        var channels: Int { [2, 1, 2, 3, 3, 4, 4, 5][mode] + (hasLFE ? 1 : 0) }
    }

    init?(_ block: Data) {
        var headers: [Header] = []
        var rest = block[...]
        while rest.count >= 8, let header = Self.header(rest), header.size > 0 {
            headers.append(header)
            rest = rest.dropFirst(header.size)
        }
        guard let main = headers.first, main.type != 1, main.rateCode < 3 else { return nil }
        sampleRate = main.sampleRate

        guard main.version > 10 else {
            var bits = BitWriter()
            bits.put(main.rateCode, 2); bits.put(main.version, 5); bits.put(main.service, 3)
            bits.put(main.mode, 3); bits.put(main.hasLFE ? 1 : 0, 1); bits.put(main.rateIndex, 5); bits.put(0, 5)
            isEnhanced = false
            samples = 1536 * headers.count
            channels = main.channels
            configuration = bits.data
            hasAtmos = false
            return
        }

        // Un programme, et ce qui le complète (7.1). Plusieurs programmes : cas
        // de la radiodiffusion, laissé à l'autre lecteur.
        let added = headers.dropFirst().filter { $0.type == 1 }
        let times = headers.filter { $0.type != 1 && $0.substream == 0 }
        guard times.count + added.count == headers.count else { return nil }
        samples = times.reduce(0) { $0 + $1.blocks * 256 }
        // Le MP4 veut 1 536 échantillons par morceau.
        guard samples == 1536 else { return nil }
        let bytes = headers.reduce(0) { $0 + $1.size }
        let dependents = added.count / times.count
        let locations = added.reduce(0) { $0 | Self.locations($1.channelMap) }
        var bits = BitWriter()
        bits.put(min(8191, bytes * 8 * sampleRate / samples / 1000), 13)
        bits.put(0, 3)
        bits.put(main.rateCode, 2); bits.put(main.version, 5); bits.put(0, 2); bits.put(main.service, 3)
        bits.put(main.mode, 3); bits.put(main.hasLFE ? 1 : 0, 1); bits.put(0, 3)
        bits.put(dependents, 4)
        if dependents == 0 { bits.put(0, 1) } else { bits.put(locations, 9) }
        let atmos = headers.map(\.atmos).max() ?? 0
        if atmos > 0 { bits.put(0, 7); bits.put(1, 1); bits.put(atmos, 8) }
        isEnhanced = true
        channels = dependents > 0 ? 8 : main.channels
        configuration = bits.data
        hasAtmos = atmos > 0
    }

    /// Emplacements ajoutés par les blocs dépendants, dans l'ordre de `chan_loc`.
    private static func locations(_ map: Int) -> Int {
        // Bits du plan de canaux (0 = poids fort) : Lc/Rc, Lrs/Rrs, Cs, Ts,
        // Lsd/Rsd, Lw/Rw, Lvh/Rvh, Cvh, puis LFE2.
        var found = 0
        for (bit, source) in [5, 6, 7, 8, 9, 10, 11, 12, 14].enumerated() where map & (1 << (15 - source)) != 0 {
            found |= 1 << bit
        }
        return found
    }

    private static func header(_ data: Data) -> Header? {
        var bits = BitReader(data)
        guard bits.read(16) == 0x0B77 else { return nil }
        let bytes = [UInt8](data.prefix(8))
        var header = Header()
        header.version = Int(bytes[5] >> 3)

        guard header.version > 10 else {
            bits.skip(16)
            header.rateCode = bits.read(2)
            let sizeCode = bits.read(6)
            guard header.rateCode < 3, sizeCode < 38 else { return nil }
            header.rateIndex = sizeCode >> 1
            let rate = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640][header.rateIndex]
            switch header.rateCode {
            case 0: header.size = rate * 4
            case 1: header.size = (rate * 96_000 / 44_100 + sizeCode & 1) * 2
            default: header.size = rate * 6
            }
            bits.skip(5)
            header.service = bits.read(3)
            header.mode = bits.read(3)
            if header.mode == 2 { bits.skip(2) } else {
                if header.mode & 1 == 1, header.mode != 1 { bits.skip(2) }
                if header.mode & 4 == 4 { bits.skip(2) }
            }
            header.hasLFE = bits.read(1) == 1
            return header
        }

        header.type = bits.read(2)
        header.substream = bits.read(3)
        header.size = (bits.read(11) + 1) * 2
        header.rateCode = bits.read(2)
        if header.rateCode == 3 { return nil }          // demi-fréquences : jamais vu
        header.blocks = [1, 2, 3, 6][bits.read(2)]
        header.mode = bits.read(3)
        header.hasLFE = bits.read(1) == 1
        let programs = header.mode == 0 ? 2 : 1
        bits.skip(5)
        for _ in 0 ..< programs { bits.skip(5); if bits.flag { bits.skip(8) } }
        if header.type == 1, bits.flag { header.channelMap = bits.read(16) }
        if bits.flag {                                  // mixage
            if header.mode > 2 {
                bits.skip(2)
                if header.mode & 1 == 1 { bits.skip(6) }
                if header.mode & 4 == 4 { bits.skip(6) }
            }
            if header.hasLFE, bits.flag { bits.skip(5) }
            if header.type == 0 {
                for _ in 0 ..< programs where bits.flag { bits.skip(6) }
                if bits.flag { bits.skip(6) }
                switch bits.read(2) {
                case 1: bits.skip(5)
                case 2: bits.skip(12)
                case 3: bits.skip((bits.read(5) + 2) * 8)
                default: break
                }
                if header.mode < 2 { for _ in 0 ..< programs where bits.flag { bits.skip(14) } }
                if bits.flag { for _ in 0 ..< header.blocks where header.blocks == 1 || bits.flag { bits.skip(5) } }
            }
        }
        if bits.flag {                                  // informations
            header.service = bits.read(3)
            bits.skip(2)
            if header.mode == 2 { bits.skip(4) }
            if header.mode >= 6 { bits.skip(2) }
            for _ in 0 ..< programs where bits.flag { bits.skip(8) }
            bits.skip(1)
        }
        if header.type == 0, header.blocks != 6 { bits.skip(1) }
        if header.type == 2, header.blocks == 6 || bits.flag { bits.skip(6) }
        if bits.flag, bits.read(6) >= 1 {
            bits.skip(7)
            if bits.flag {
                let complexity = bits.read(8)
                if (1...16).contains(complexity) { header.atmos = complexity }
            }
        }
        return header
    }
}

struct BitReader {
    private let bytes: [UInt8]
    private var position = 0
    init(_ data: Data) { bytes = [UInt8](data.prefix(256)) }

    /// Zéro au-delà de la fin : un en-tête tronqué ne fait pas planter.
    mutating func read(_ count: Int) -> Int {
        var value = 0
        for _ in 0 ..< count {
            let byte = position >> 3
            value = value << 1 | (byte < bytes.count ? Int(bytes[byte] >> UInt8(7 - position & 7)) & 1 : 0)
            position += 1
        }
        return value
    }
    mutating func skip(_ count: Int) { position += count }
    var flag: Bool { mutating get { read(1) == 1 } }
}

struct BitWriter {
    private(set) var data = Data()
    private var used = 0

    mutating func put(_ value: Int, _ count: Int) {
        for shift in stride(from: count - 1, through: 0, by: -1) {
            if used & 7 == 0 { data.append(0) }
            if value >> shift & 1 == 1 { data[data.endIndex - 1] |= 0x80 >> UInt8(used & 7) }
            used += 1
        }
    }
}
