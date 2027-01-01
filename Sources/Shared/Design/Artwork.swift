import Foundation

/// Choix des images d'un titre. Les catalogues donnent une petite affiche, et
/// la bibliothèque du compte n'a ni fond ni logo : on les retrouve sur le
/// serveur d'images de Stremio (`metahub`) à partir de l'identifiant IMDb.
enum Artwork {
    static func poster(_ raw: String?) -> URL? {
        url(raw?.replacingOccurrences(of: "metahub.space/poster/small/", with: "metahub.space/poster/medium/"))
    }

    static func backdrop(id: String, _ raw: String?) -> URL? { url(raw) ?? metahub("background/medium", id) }
    static func logo(id: String, _ raw: String?) -> URL? { url(raw) ?? metahub("logo/medium", id) }

    /// Vignette d'un épisode, à défaut le fond de la série.
    static func thumbnail(_ video: MetaVideo) -> URL? { url(video.thumbnail) }

    private static func url(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    private static func metahub(_ kind: String, _ id: String) -> URL? {
        guard id.hasPrefix("tt"), id.dropFirst(2).allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://images.metahub.space/\(kind)/\(id)/img")
    }
}

extension MetaPreview {
    var posterURL: URL? { Artwork.poster(poster) }
    var backdropURL: URL? { Artwork.backdrop(id: id, background) }
    var logoURL: URL? { Artwork.logo(id: id, logo) }
}

extension MetaDetail {
    var posterURL: URL? { Artwork.poster(poster) }
    var backdropURL: URL? { Artwork.backdrop(id: id, background) }
    var logoURL: URL? { Artwork.logo(id: id, logo) }
}
