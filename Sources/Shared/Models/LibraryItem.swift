import Foundation

/// Élément de la bibliothèque Stremio (collection `libraryItem`), avec l'état
/// de visionnage (reprise, épisode courant, vu/non-vu). Toutes les durées sont
/// en **millisecondes**. Synchronisé via l'API datastore.
struct LibraryItem: Codable, Sendable, Identifiable {
    let id: String          // _id (ex: "tt0111161")
    let name: String
    let type: String
    let poster: String?
    let posterShape: String?
    var removed: Bool       // soft-delete / sorti de la bibliothèque
    var temp: Bool          // auto-ajouté par la lecture, non explicitement sauvegardé
    let ctime: String?      // _ctime (RFC3339)
    var mtime: String       // _mtime (RFC3339) — à bumper à chaque écriture
    var state: LibraryItemState
    /// Champs que l'app ne lit pas (`behaviorHints`…), rendus tels quels au compte.
    private var unknown: [String: JSONValue] = [:]
    /// Faux si un champ connu était illisible : le réécrire l'effacerait.
    private(set) var isIntact = true

    enum CodingKeys: String, CodingKey {
        case id = "_id", name, type, poster, posterShape, removed, temp
        case ctime = "_ctime", mtime = "_mtime", state
    }
    private static let knownKeys: Set<String> = [
        "_id", "name", "type", "poster", "posterShape", "removed", "temp", "_ctime", "_mtime", "state",
    ]

    // MARK: Dérivés

    /// Présent dans la bibliothèque « sauvegardée » (favoris).
    var isInLibrary: Bool { !removed && !temp }

    /// Éligible à « Continuer à regarder ».
    var isInContinueWatching: Bool {
        type != "other" && (!removed || temp) && state.timeOffset > 0
    }

    /// Progression 0…1 dans la vidéo courante.
    var progress: Double { state.timeOffset > 0 ? state.progress : 0 }

    /// Où reprendre un film : au début s'il est arrivé au générique, ou si la
    /// position est celle d'un clip d'erreur.
    var resumeMs: UInt64 {
        state.isErrorClip || progress >= SeriesGuide.creditsThreshold ? 0 : state.timeOffset
    }

    var isWatched: Bool { state.flaggedWatched > 0 }
    var mtimeDate: Date { DateParsing.date(from: mtime) ?? .distantPast }

    func asPreview() -> MetaPreview {
        MetaPreview(id: id, type: type, name: name, poster: poster,
                    posterShape: posterShape, background: nil, description: nil)
    }

    /// « S2 · É6 » tiré de `video_id` (`tt123:2:6`). Bornes de bon sens pour
    /// écarter les identifiants non standard (Kitsu, MAL…).
    var episodeCode: String? {
        guard type == "series", let parts = state.videoId?.split(separator: ":"), parts.count >= 3,
              let season = Int(parts[parts.count - 2]), let episode = Int(parts[parts.count - 1]),
              (0...99).contains(season), (1...9999).contains(episode) else { return nil }
        return season == 0 ? "Spécial \(episode)" : "S\(season) · É\(episode)"
    }

    /// « 42 min restantes », ou « Épisode suivant » quand il n'est pas entamé.
    var remainingLabel: String? {
        if type == "series", state.timeOffset == 1 { return "Épisode suivant" }
        guard !state.isErrorClip else { return nil }
        return DurationLabel.remaining(offset: state.timeOffset, duration: state.duration)
    }

    // MARK: Construction

    /// Nouvel item auto-créé par la lecture : `removed=true, temp=true`
    /// (apparaît dans « Continuer à regarder » mais pas dans la bibliothèque
    /// tant qu'il n'est pas explicitement ajouté).
    init(autoCreatedId id: String, type: String, name: String, poster: String?) {
        self.id = id
        self.name = name
        self.type = type
        self.poster = poster
        self.posterShape = nil
        self.removed = true
        self.temp = true
        self.ctime = DateParsing.nowString()
        self.mtime = self.ctime ?? ""
        self.state = LibraryItemState()
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var intact = true
        id = try c.decode(String.self, forKey: .id)
        name = c.read(String.self, .name, &intact) ?? ""
        type = c.read(String.self, .type, &intact) ?? "other"
        poster = c.read(String.self, .poster, &intact)
        posterShape = c.read(String.self, .posterShape, &intact)
        removed = c.read(Bool.self, .removed, &intact) ?? false
        temp = c.read(Bool.self, .temp, &intact) ?? false
        ctime = c.read(String.self, .ctime, &intact)
        mtime = c.read(String.self, .mtime, &intact) ?? ""
        state = c.read(LibraryItemState.self, .state, &intact) ?? LibraryItemState()
        isIntact = intact && state.isIntact
        unknown = JSONValue.fields(of: decoder, except: Self.knownKeys)
    }

    func encode(to encoder: Encoder) throws {
        try unknown.encodeFields(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(poster, forKey: .poster)
        try c.encodeIfPresent(posterShape, forKey: .posterShape)
        try c.encode(removed, forKey: .removed)
        try c.encode(temp, forKey: .temp)
        try c.encodeIfPresent(ctime, forKey: .ctime)
        try c.encode(mtime, forKey: .mtime)
        try c.encode(state, forKey: .state)
    }
}

// MARK: - Règles de progression (`stremio-core`, `models/player.rs`)

extension LibraryItem {
    /// Part de la vidéo à avoir **regardée** pour qu'elle compte comme vue.
    private static let watchedThreshold = 0.7
    /// Deux positions successives plus éloignées viennent d'un saut, pas de la
    /// lecture (le lecteur en envoie une toutes les 20 s).
    private static let longestTick: UInt64 = 25_000

    /// `keepingPlace` : position du compte inconnue au lancement. Une lecture en
    /// cours plus avancée, ou sur un autre épisode, n'est alors pas remplacée
    /// (renvoie `false`).
    mutating func recordProgress(videoId: String?, offset: UInt64, duration: UInt64, videos: [MetaVideo],
                                 keepingPlace: Bool = false, now: Date = Date()) -> Bool {
        let isNewVideo = videoId != nil && state.videoId != videoId
        if keepingPlace, state.timeOffset > 1, isNewVideo || state.timeOffset > offset { return false }

        state.lastWatched = DateParsing.nowString(now)
        if isNewVideo {
            state.videoId = videoId
            state.overallTimeWatched += state.timeWatched
            state.timeWatched = 0
            state.flaggedWatched = 0
            state.duration = duration
        } else if offset > state.timeOffset, offset - state.timeOffset <= Self.longestTick {
            state.timeWatched += offset - state.timeOffset
            state.overallTimeWatched += offset - state.timeOffset
        }
        state.timeOffset = offset
        if duration > 0 { state.duration = duration }

        if state.flaggedWatched == 0, state.duration > 0,
           Double(state.timeWatched) > Double(state.duration) * Self.watchedThreshold { markCurrentWatched(videos) }

        if temp, state.timesWatched == 0 { removed = true }
        if removed { temp = true }
        return true
    }

    /// Film : compté une fois. Série : l'épisode est coché dans `watched` ; si
    /// c'est impossible, on ne touche à rien, pour laisser une autre app le faire.
    private mutating func markCurrentWatched(_ videos: [MetaVideo]) {
        if type == "series" {
            guard let videoId = state.videoId,
                  let field = WatchedField.marking(videoId, in: state.watched, videos: videos) else { return }
            state.watched = field
        }
        state.flaggedWatched = 1
        state.timesWatched += 1
    }

    /// Générique atteint : la reprise passe au suivant, ou le titre est terminé.
    mutating func finish(next: MetaVideo?) {
        guard let next else { state.timeOffset = 0; return }
        state.videoId = next.id
        state.overallTimeWatched += state.timeWatched
        state.timeWatched = 0
        state.flaggedWatched = 0
        state.timeOffset = 1
    }
}

/// État de visionnage. Durées en **millisecondes**. `video_id` est en snake_case
/// sur le réseau (seule exception au camelCase).
struct LibraryItemState: Codable, Sendable {
    var lastWatched: String?
    var timeWatched: UInt64
    var timeOffset: UInt64           // position de reprise (ms)
    var overallTimeWatched: UInt64
    var timesWatched: UInt32
    var flaggedWatched: UInt32       // 0/1
    var duration: UInt64             // durée totale (ms)
    var videoId: String?             // épisode courant (ex: "tt123:1:5")
    var watched: String?
    var noNotif: Bool?
    private var unknown: [String: JSONValue] = [:]
    fileprivate private(set) var isIntact = true

    enum CodingKeys: String, CodingKey {
        case lastWatched, timeWatched, timeOffset, overallTimeWatched
        case timesWatched, flaggedWatched, duration
        case videoId = "video_id", watched, noNotif
    }
    private static let knownKeys: Set<String> = [
        "lastWatched", "timeWatched", "timeOffset", "overallTimeWatched", "timesWatched", "flaggedWatched",
        "duration", "video_id", "watched", "noNotif",
    ]

    /// Position prise dans le clip d'erreur d'un add-on debrid (30 s environ),
    /// enregistrée comme si c'était le titre par d'autres apps Stremio.
    var isErrorClip: Bool { (1..<120_000).contains(duration) }

    /// Part déjà vue, 0…1. Un clip d'erreur ne dit rien du titre.
    var progress: Double {
        guard duration > 0, !isErrorClip else { return 0 }
        return min(1, Double(timeOffset) / Double(duration))
    }

    init(lastWatched: String? = nil, timeWatched: UInt64 = 0, timeOffset: UInt64 = 0,
         overallTimeWatched: UInt64 = 0, timesWatched: UInt32 = 0, flaggedWatched: UInt32 = 0,
         duration: UInt64 = 0, videoId: String? = nil, watched: String? = nil, noNotif: Bool? = nil) {
        self.lastWatched = lastWatched
        self.timeWatched = timeWatched
        self.timeOffset = timeOffset
        self.overallTimeWatched = overallTimeWatched
        self.timesWatched = timesWatched
        self.flaggedWatched = flaggedWatched
        self.duration = duration
        self.videoId = videoId
        self.watched = watched
        self.noNotif = noNotif
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var intact = true
        lastWatched = c.read(String.self, .lastWatched, &intact)
        timeWatched = c.read(UInt64.self, .timeWatched, &intact) ?? 0
        timeOffset = c.read(UInt64.self, .timeOffset, &intact) ?? 0
        overallTimeWatched = c.read(UInt64.self, .overallTimeWatched, &intact) ?? 0
        timesWatched = c.read(UInt32.self, .timesWatched, &intact) ?? 0
        flaggedWatched = c.read(UInt32.self, .flaggedWatched, &intact) ?? 0
        duration = c.read(UInt64.self, .duration, &intact) ?? 0
        videoId = c.read(String.self, .videoId, &intact)
        watched = c.read(String.self, .watched, &intact)
        noNotif = c.read(Bool.self, .noNotif, &intact)
        isIntact = intact
        unknown = JSONValue.fields(of: decoder, except: Self.knownKeys)
    }

    func encode(to encoder: Encoder) throws {
        try unknown.encodeFields(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(lastWatched, forKey: .lastWatched)
        try c.encode(timeWatched, forKey: .timeWatched)
        try c.encode(timeOffset, forKey: .timeOffset)
        try c.encode(overallTimeWatched, forKey: .overallTimeWatched)
        try c.encode(timesWatched, forKey: .timesWatched)
        try c.encode(flaggedWatched, forKey: .flaggedWatched)
        try c.encode(duration, forKey: .duration)
        try c.encodeIfPresent(videoId, forKey: .videoId)
        try c.encodeIfPresent(watched, forKey: .watched)
        try c.encodeIfPresent(noNotif, forKey: .noNotif)
    }
}

private extension KeyedDecodingContainer {
    /// Champ absent ou nul : `nil`. Présent mais illisible : `nil`, et l'élément
    /// n'est plus intact.
    func read<T: Decodable>(_ type: T.Type, _ key: Key, _ isIntact: inout Bool) -> T? {
        guard contains(key), (try? decodeNil(forKey: key)) != true else { return nil }
        if let value = try? decode(type, forKey: key) { return value }
        isIntact = false
        return nil
    }
}

/// Valeur JSON quelconque, gardée intacte entre lecture et réécriture.
enum JSONValue: Codable, Sendable, Equatable {
    case null, bool(Bool), integer(Int64), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Int64.self) { self = .integer(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .integer(let value): try c.encode(value)
        case .number(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }

    static func fields(of decoder: Decoder, except known: Set<String>) -> [String: JSONValue] {
        guard let c = try? decoder.container(keyedBy: AnyKey.self) else { return [:] }
        var fields: [String: JSONValue] = [:]
        for key in c.allKeys where !known.contains(key.stringValue) {
            fields[key.stringValue] = try? c.decode(JSONValue.self, forKey: key)
        }
        return fields
    }
}

private extension Dictionary where Key == String, Value == JSONValue {
    func encodeFields(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        for (key, value) in self {
            if let key = AnyKey(stringValue: key) { try c.encode(value, forKey: key) }
        }
    }
}

/// Analyse / formatage RFC3339 tolérant (avec ou sans fractions de seconde).
enum DateParsing {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func date(from string: String) -> Date? {
        fractional.date(from: string) ?? plain.date(from: string)
    }

    static func nowString(_ date: Date = Date()) -> String {
        fractional.string(from: date)
    }
}
