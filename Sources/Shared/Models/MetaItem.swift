import Foundation

/// Réponse d'un catalogue : `GET {base}/catalog/{type}/{id}.json`.
struct CatalogResponse: Codable, Sendable {
    let metas: [MetaPreview]?
}

/// Réponse du catalogue « calendrier » : fiches complètes avec leurs épisodes.
struct DetailedCatalogResponse: Codable, Sendable {
    let metasDetailed: [MetaDetail]?
    let metas: [MetaDetail]?
    var items: [MetaDetail] { metasDetailed ?? metas ?? [] }
}

/// Réponse de méta-données : `GET {base}/meta/{type}/{id}.json`.
struct MetaResponse: Codable, Sendable {
    let meta: MetaDetail?
}

/// Aperçu d'un item dans un catalogue.
struct MetaPreview: Codable, Sendable, Identifiable {
    let id: String
    let type: String?
    let name: String?
    let poster: String?
    let posterShape: String?
    let background: String?
    let description: String?
    var logo: String? = nil
    var releaseInfo: String? = nil
    var imdbRating: String? = nil
    var genres: [String]? = nil
    var runtime: String? = nil
    var released: String? = nil
}

extension MetaPreview {
    /// Décodage tolérant : une note envoyée en nombre, ou un champ mal formé, ne
    /// doit pas faire disparaître tout un catalogue.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        self.init(
            id: try c.decode(String.self, forKey: "id"),
            type: c.text("type"), name: c.text("name"), poster: c.text("poster"),
            posterShape: c.text("posterShape"), background: c.text("background"),
            description: c.synopsis("description"), logo: c.text("logo"),
            releaseInfo: c.text("releaseInfo") ?? c.text("year"),
            imdbRating: c.text("imdbRating"),
            genres: c.list("genres") ?? c.list("genre"),
            runtime: c.text("runtime"), released: c.text("released")
        )
    }

    init(from detail: MetaDetail) {
        self.init(
            id: detail.id, type: detail.type, name: detail.name, poster: detail.poster,
            posterShape: nil, background: detail.background, description: detail.description,
            logo: detail.logo, releaseInfo: detail.releaseInfo, imdbRating: detail.imdbRating,
            genres: detail.genres, runtime: detail.runtime, released: detail.released
        )
    }

    var isSeries: Bool { type == "series" }
}

extension MetaPreview: Hashable {
    static func == (lhs: MetaPreview, rhs: MetaPreview) -> Bool { lhs.id == rhs.id && lhs.type == rhs.type }
    func hash(into hasher: inout Hasher) { hasher.combine(id); hasher.combine(type) }
}

/// Méta-données détaillées d'un film ou d'une série.
struct MetaDetail: Codable, Sendable, Identifiable {
    let id: String
    let type: String?
    let name: String?
    let poster: String?
    let background: String?
    let logo: String?
    let description: String?
    let releaseInfo: String?
    let imdbRating: String?
    let genres: [String]?
    let videos: [MetaVideo]?
    var runtime: String? = nil
    var released: String? = nil
    var cast: [String]? = nil
    var director: [String]? = nil
    var status: String? = nil

    /// Construit un détail minimal à partir d'un aperçu, en attendant
    /// (ou à défaut de) la réponse `/meta`.
    init(from preview: MetaPreview) {
        self.init(
            id: preview.id, type: preview.type, name: preview.name,
            poster: preview.poster, background: preview.background, logo: preview.logo,
            description: preview.description, releaseInfo: preview.releaseInfo,
            imdbRating: preview.imdbRating, genres: preview.genres, videos: nil
        )
        runtime = preview.runtime
        released = preview.released
    }

    init(id: String, type: String?, name: String?, poster: String?,
         background: String?, logo: String?, description: String?,
         releaseInfo: String?, imdbRating: String?, genres: [String]?,
         videos: [MetaVideo]?) {
        self.id = id; self.type = type; self.name = name; self.poster = poster
        self.background = background; self.logo = logo; self.description = description
        self.releaseInfo = releaseInfo; self.imdbRating = imdbRating
        self.genres = genres; self.videos = videos
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        self.init(
            id: try c.decode(String.self, forKey: "id"),
            type: c.text("type"), name: c.text("name"), poster: c.text("poster"),
            background: c.text("background"), logo: c.text("logo"),
            description: c.synopsis("description"),
            releaseInfo: c.text("releaseInfo") ?? c.text("year"),
            imdbRating: c.text("imdbRating"),
            genres: c.list("genres") ?? c.list("genre"),
            videos: (try? c.decodeIfPresent([Lossy<MetaVideo>].self, forKey: "videos"))??.compactMap(\.value)
        )
        runtime = c.text("runtime")
        released = c.text("released")
        cast = c.list("cast")
        director = c.list("director")
        status = c.text("status")
    }
}

/// Un épisode (pour les séries) ou la vidéo principale (pour les films).
struct MetaVideo: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String?
    let season: Int?
    let episode: Int?
    let released: String?
    let thumbnail: String?
    var overview: String? = nil

    var displayTitle: String {
        if let season, let episode {
            let suffix = title.map { " · \($0)" } ?? ""
            return "S\(season)E\(episode)\(suffix)"
        }
        return title ?? id
    }
}

extension MetaVideo {
    /// Épisode en cours d'après le compte seul (`tt123:2:5`).
    init?(inProgress state: LibraryItemState) {
        guard let id = state.videoId, state.timeOffset > 1 else { return nil }
        let parts = id.split(separator: ":")
        let numbers = parts.count >= 3 ? parts.suffix(2).compactMap { Int($0) } : []
        self.init(id: id, title: nil, season: numbers.count == 2 ? numbers[0] : nil,
                  episode: numbers.count == 2 ? numbers[1] : nil, released: nil, thumbnail: nil)
    }

    /// La spécification prévoit `title` et `episode`, mais Cinemeta envoie
    /// `name` et `number` : on accepte les deux.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        self.init(
            id: try c.decode(String.self, forKey: "id"),
            title: c.text("title") ?? c.text("name"),
            season: c.integer("season"),
            episode: c.integer("episode") ?? c.integer("number"),
            released: c.text("released") ?? c.text("firstAired"),
            thumbnail: c.text("thumbnail"),
            overview: c.synopsis("overview") ?? c.synopsis("description")
        )
    }

    /// « S2 · É6 », ou `nil` hors série.
    var code: String? {
        guard let season, let episode else { return nil }
        return season == 0 ? "Spécial \(episode)" : "S\(season) · É\(episode)"
    }

    /// Titre sans numéro, avec un repli lisible quand il n'est pas annoncé.
    var cleanTitle: String {
        guard let title, !title.isEmpty, title.uppercased() != "TBA" else {
            return episode.map { "Épisode \($0)" } ?? "Titre à venir"
        }
        return title
    }

    var releaseDate: Date? { released.flatMap(DateParsing.date(from:)) }

    /// Pas encore diffusé. Même règle que Stremio : date de sortie dans le futur.
    func isUpcoming(now: Date = Date()) -> Bool {
        guard let releaseDate else { return false }
        return releaseDate > now
    }
}

extension MetaDetail {
    var releaseDate: Date? { released.flatMap(DateParsing.date(from:)) }

    /// Film daté dans le futur (les séries se jugent épisode par épisode).
    func isUpcomingMovie(now: Date = Date()) -> Bool {
        guard type != "series", let releaseDate else { return false }
        return releaseDate > now
    }
}

// MARK: - Décodage tolérant

/// Clé JSON libre, pour lire des champs optionnels sans énumération dédiée.
struct AnyKey: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringLiteral value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Élément dont l'échec de décodage est ignoré au lieu de casser la liste.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

extension KeyedDecodingContainer where Key == AnyKey {
    /// Texte non vide, accepté aussi sous forme de nombre.
    func text(_ key: AnyKey) -> String? {
        if let value = try? decode(String.self, forKey: key) { return value.isEmpty ? nil : value }
        if let value = try? decode(Int.self, forKey: key) { return String(value) }
        if let value = try? decode(Double.self, forKey: key) { return String(value) }
        return nil
    }

    /// Résumé, sauf le « Plot unknown. » qu'IMDb met quand il n'y en a pas.
    func synopsis(_ key: AnyKey) -> String? {
        text(key).flatMap { $0.lowercased().hasPrefix("plot unknown") ? nil : $0 }
    }

    func integer(_ key: AnyKey) -> Int? {
        if let value = try? decode(Int.self, forKey: key) { return value }
        return (try? decode(String.self, forKey: key)).flatMap(Int.init)
    }

    /// Liste de textes, ou texte unique (éventuellement séparé par des virgules).
    func list(_ key: AnyKey) -> [String]? {
        if let values = try? decode([String].self, forKey: key) { return values.isEmpty ? nil : values }
        guard let single = text(key) else { return nil }
        return single.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
