import Foundation
import Compression

/// Lecture d'une série : ordre des épisodes, saisons, épisodes vus, à venir, et
/// épisode à lancer. Suit les règles de Stremio (`stremio-core`) pour que le
/// compte reste cohérent d'un appareil à l'autre.
struct SeriesGuide {
    /// Au-delà, l'épisode est considéré comme fini (`CREDITS_THRESHOLD_COEF`).
    static let creditsThreshold = 0.9

    let videos: [MetaVideo]
    let seasons: [Int]
    private let state: LibraryItemState?
    private let watched: Set<String>
    private let now: Date

    init(videos: [MetaVideo], state: LibraryItemState?, now: Date = Date()) {
        self.videos = Self.ordered(videos)
        self.state = state
        self.now = now
        var seen = Set<Int>()
        seasons = self.videos.compactMap(\.season).filter { seen.insert($0).inserted }
        watched = WatchedField.watchedIds(field: state?.watched, orderedIds: WatchedField.order(videos))
    }

    /// Saisons dans l'ordre, épisodes spéciaux (saison 0) en dernier.
    static func ordered(_ videos: [MetaVideo]) -> [MetaVideo] {
        func rank(_ video: MetaVideo) -> (Int, Int) {
            let season = video.season ?? Int.max
            return (season == 0 ? Int.max - 1 : season, video.episode ?? Int.max)
        }
        return videos.enumerated().sorted {
            let a = rank($0.element), b = rank($1.element)
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
    }

    func episodes(in season: Int) -> [MetaVideo] {
        seasons.isEmpty ? videos : videos.filter { $0.season == season }
    }

    static func seasonLabel(_ season: Int) -> String { season == 0 ? "Hors-série" : "Saison \(season)" }

    // MARK: État d'un épisode

    enum EpisodeState: Equatable {
        case upcoming(Date)
        case watched
        case inProgress(Double)
        case available
    }

    func state(of video: MetaVideo) -> EpisodeState {
        if let date = video.releaseDate, date > now, !watched.contains(video.id) { return .upcoming(date) }
        if let progress = progress(of: video), progress < Self.creditsThreshold { return .inProgress(progress) }
        if watched.contains(video.id) || isCurrentFinished(video) { return .watched }
        return .available
    }

    func progress(of video: MetaVideo) -> Double? {
        guard let state, state.videoId == video.id, state.timeOffset > 1, state.duration > 0,
              !state.isErrorClip else { return nil }
        return state.progress
    }

    private func isCurrentFinished(_ video: MetaVideo) -> Bool {
        (progress(of: video) ?? 0) >= Self.creditsThreshold
    }

    // MARK: Que lancer ?

    /// Épisode proposé par le bouton principal, avec sa position de reprise.
    struct Target: Equatable {
        let video: MetaVideo
        let resumeMs: UInt64
    }

    var target: Target? {
        if let current = videos.first(where: { $0.id == state?.videoId }), (state?.timeOffset ?? 0) > 0 {
            if !isCurrentFinished(current) {
                let offset = state?.isErrorClip == true ? 0 : state?.timeOffset ?? 0
                return Target(video: current, resumeMs: offset > 1 ? offset : 0)
            }
            if let next = nextReleased(after: current.id) { return Target(video: next, resumeMs: 0) }
            return Target(video: current, resumeMs: 0)
        }
        // Rien en cours : premier épisode sorti après le dernier vu, sinon le tout premier.
        let released = videos.filter { $0.season != 0 && !$0.isUpcoming(now: now) }
        if let lastWatched = released.lastIndex(where: { watched.contains($0.id) }), lastWatched + 1 < released.count {
            return Target(video: released[lastWatched + 1], resumeMs: 0)
        }
        return (released.first ?? videos.first { !$0.isUpcoming(now: now) }).map { Target(video: $0, resumeMs: 0) }
    }

    /// Épisode suivant **déjà sorti**, sans basculer vers les hors-série.
    func nextReleased(after id: String) -> MetaVideo? {
        guard let next = following(id), !next.isUpcoming(now: now) else { return nil }
        return next
    }

    /// Épisode suivant, sorti ou non (pour annoncer sa date).
    func following(_ id: String) -> MetaVideo? {
        guard let index = videos.firstIndex(where: { $0.id == id }), index + 1 < videos.count else { return nil }
        let next = videos[index + 1]
        if next.season == 0, videos[index].season != 0 { return nil }
        return next
    }

    /// Prochain épisode à être diffusé (hors-série exclus).
    var nextUpcoming: MetaVideo? {
        videos.filter { $0.season != 0 && $0.isUpcoming(now: now) }
            .min { ($0.releaseDate ?? .distantFuture) < ($1.releaseDate ?? .distantFuture) }
    }

    /// Saison à ouvrir en premier.
    var initialSeason: Int { target?.video.season ?? seasons.first ?? 1 }
}

/// Champ `watched` du compte : `{dernier épisode vu}:{rang}:{base64(zlib(bits))}`,
/// un bit par épisode (`stremio-watched-bitfield`).
enum WatchedField {
    /// Ordre des bits : par saison, **hors-série en premier** (à la différence de
    /// l'ordre d'affichage), puis épisode, puis date.
    static func order(_ videos: [MetaVideo]) -> [String] {
        typealias Rank = (Int, Int, Double, Int)
        // Rangs calculés une fois : lire une date à chaque comparaison se sentirait
        // sur une série de mille épisodes. Le rang d'origine départage les ex æquo.
        var ranked: [(id: String, rank: Rank)] = []
        for (offset, video) in videos.enumerated() {
            let date = video.releaseDate?.timeIntervalSince1970 ?? -.infinity
            ranked.append((video.id, (video.season ?? .min, video.episode ?? .min, date, offset)))
        }
        ranked.sort { $0.rank < $1.rank }
        return ranked.map(\.id)
    }

    static func watchedIds(field: String?, orderedIds: [String]) -> Set<String> {
        guard let field, let bits = bits(of: field, orderedIds: orderedIds) else { return [] }
        return Set(zip(orderedIds, bits).filter(\.1).map(\.0))
    }

    /// Le champ avec cet épisode coché. `nil` si c'est impossible sans risquer
    /// d'effacer les autres (épisode inconnu, champ illisible).
    static func marking(_ id: String, in field: String?, videos: [MetaVideo]) -> String? {
        marking(id, in: field, orderedIds: order(videos))
    }

    static func marking(_ id: String, in field: String?, orderedIds ids: [String]) -> String? {
        guard let index = ids.firstIndex(of: id) else { return nil }
        var bits = [Bool](repeating: false, count: ids.count)
        // « undefined » : champ écrit avant que la liste des épisodes soit connue.
        if let field, !field.isEmpty, !field.hasPrefix("undefined:") {
            guard let known = self.bits(of: field, orderedIds: ids) else { return nil }
            bits = known
        }
        bits[index] = true
        let last = bits.lastIndex(of: true) ?? index
        var bytes = [UInt8](repeating: 0, count: (bits.count + 7) / 8)
        for (position, isSet) in bits.enumerated() where isSet { bytes[position / 8] |= 1 << UInt8(position % 8) }
        guard let data = deflate(bytes) else { return nil }
        return "\(ids[last]):\(last + 1):\(data.base64EncodedString())"
    }

    private static func bits(of field: String, orderedIds: [String]) -> [Bool]? {
        var parts = field.components(separatedBy: ":")
        guard parts.count >= 3,
              let compressed = Data(base64Encoded: parts.removeLast()),
              let anchorLength = Int(parts.removeLast()),
              let anchorIndex = orderedIds.firstIndex(of: parts.joined(separator: ":")),
              let bytes = inflate(compressed) else { return nil }
        // Des épisodes ont pu être ajoutés avant l'ancre depuis l'enregistrement.
        let offset = anchorLength - anchorIndex - 1
        return orderedIds.indices.map { index in
            let bit = index + offset
            guard bit >= 0, bit / 8 < bytes.count else { return false }
            return (bytes[bit / 8] >> UInt8(bit % 8)) & 1 == 1
        }
    }

    /// `COMPRESSION_ZLIB` lit et écrit du deflate brut : l'en-tête zlib
    /// (2 octets) et la somme de contrôle sont à notre charge.
    private static func inflate(_ data: Data) -> [UInt8]? {
        guard data.count > 2 else { return nil }
        let source = [UInt8](data.dropFirst(2))
        var output = [UInt8](repeating: 0, count: 16_384)
        let written = compression_decode_buffer(&output, output.count, source, source.count, nil, COMPRESSION_ZLIB)
        return written > 0 ? Array(output.prefix(written)) : nil
    }

    private static func deflate(_ bytes: [UInt8]) -> Data? {
        var output = [UInt8](repeating: 0, count: bytes.count + 1024)
        let written = compression_encode_buffer(&output, output.count, bytes, bytes.count, nil, COMPRESSION_ZLIB)
        guard written > 0 else { return nil }
        var a: UInt32 = 1, b: UInt32 = 0       // Adler-32
        for byte in bytes { a = (a + UInt32(byte)) % 65_521; b = (b + a) % 65_521 }
        let checksum = (b << 16) | a
        return Data([0x78, 0x9C]) + output.prefix(written)
            + [UInt8(checksum >> 24), UInt8(checksum >> 16 & 0xFF), UInt8(checksum >> 8 & 0xFF), UInt8(checksum & 0xFF)]
    }
}
