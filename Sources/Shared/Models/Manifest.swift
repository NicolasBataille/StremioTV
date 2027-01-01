import Foundation

/// Manifest d'un add-on Stremio (`GET {base}/manifest.json`).
/// Spec : https://github.com/Stremio/stremio-addon-sdk
struct Manifest: Codable, Sendable {
    let id: String
    let name: String
    let version: String?
    let description: String?
    let resources: [ManifestResource]?
    let types: [String]?
    let catalogs: [CatalogDescriptor]?

    /// L'add-on expose-t-il la ressource demandée ("catalog", "meta", "stream") ?
    func provides(_ resource: String) -> Bool {
        resources?.contains { $0.name == resource } ?? false
    }

    /// Idem, en tenant compte des types et préfixes d'identifiants déclarés
    /// (sur la ressource, sinon sur le manifest).
    func provides(_ resource: String, type: String, id: String) -> Bool {
        resources?.contains { entry in
            guard entry.name == resource else { return false }
            switch entry {
            case .simple:
                return types?.contains(type) ?? true
            case .detailed(_, let ownTypes, let prefixes):
                guard (ownTypes ?? types)?.contains(type) ?? true else { return false }
                guard let prefixes, !prefixes.isEmpty else { return true }
                return prefixes.contains { id.hasPrefix($0) }
            }
        } ?? false
    }
}

/// `resources` peut être une liste de chaînes ("catalog") ou d'objets
/// `{ name, types, idPrefixes }`. On gère les deux formes.
enum ManifestResource: Codable, Sendable {
    case simple(String)
    case detailed(name: String, types: [String]?, idPrefixes: [String]?)

    var name: String {
        switch self {
        case .simple(let value): return value
        case .detailed(let value, _, _): return value
        }
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer().decode(String.self) {
            self = .simple(single)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self = .detailed(
            name: try container.decode(String.self, forKey: .name),
            types: try? container.decode([String].self, forKey: .types),
            idPrefixes: try? container.decode([String].self, forKey: .idPrefixes)
        )
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .simple(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .detailed(let name, let types, let idPrefixes):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .name)
            try container.encodeIfPresent(types, forKey: .types)
            try container.encodeIfPresent(idPrefixes, forKey: .idPrefixes)
        }
    }

    private enum CodingKeys: String, CodingKey { case name, types, idPrefixes }
}

/// Descripteur de catalogue annoncé dans le manifest.
struct CatalogDescriptor: Codable, Sendable {
    let type: String
    let id: String
    let name: String?
    let extra: [CatalogExtra]?

    var uniqueKey: String { "\(type)/\(id)" }
    var displayName: String { name ?? id.capitalized }

    /// Certains catalogues ne servent qu'à la recherche (extra `search` requis) :
    /// on ne les charge pas sur l'écran d'accueil.
    var isSearchOnly: Bool {
        extra?.contains { $0.name == "search" && ($0.isRequired ?? false) } ?? false
    }
}

extension CatalogDescriptor {
    /// Chargeable tel quel : un extra obligatoire sans choix proposés
    /// (`lastVideosIds`, `calendarVideosIds`…) demande des paramètres à fournir.
    var isBrowsable: Bool {
        !isSearchOnly && !(extra ?? []).contains { ($0.isRequired ?? false) && ($0.options ?? []).isEmpty }
    }

    var genres: [String] { extra?.first { $0.name == "genre" }?.options ?? [] }

    /// Titre en clair : « Films populaires » plutôt que « Popular ».
    var friendlyTitle: String {
        let kind = Self.typeLabel(type)
        let raw = displayName.trimmingCharacters(in: .whitespaces)
        switch raw.lowercased() {
        case "popular", "top": return "\(kind) populaires"
        case "new": return type == "series" ? "Nouvelles séries" : "Nouveautés \(kind.lowercased())"
        case "featured": return "\(kind) les mieux \(type == "series" ? "notées" : "notés")"
        default: break
        }
        let lowered = raw.lowercased()
        let alreadyTyped = ["movie", "film", "series", "série", "show"].contains { lowered.contains($0) }
        return alreadyTyped ? raw : "\(raw) · \(kind)"
    }

    static func typeLabel(_ type: String) -> String {
        switch type {
        case "movie": return "Films"
        case "series": return "Séries"
        case "channel": return "Chaînes"
        case "tv": return "TV en direct"
        case "anime": return "Animés"
        default: return type.capitalized
        }
    }
}

struct CatalogExtra: Codable, Sendable {
    let name: String
    let isRequired: Bool?
    let options: [String]?
}
