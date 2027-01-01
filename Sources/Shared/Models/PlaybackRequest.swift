import Foundation

/// Couleurs annoncées par la source.
enum VideoRange: Sendable, Equatable {
    case standard, hdr
    /// Dolby Vision sans mention d'une image HDR10 de repli.
    case dolbyVisionOnly
}

/// Tout ce dont le lecteur a besoin pour lire un flux, reprendre à la bonne
/// position, charger les sous-titres externes et enregistrer la progression.
struct PlaybackRequest: Identifiable {
    let id = UUID()
    let url: URL
    let metaId: String          // id de la fiche (ex: tt0111161)
    let type: String            // movie / series
    let name: String
    let poster: String?
    let videoId: String         // épisode courant (= metaId pour un film)
    let resumeOffsetMs: UInt64   // position de reprise
    let subtitles: [SubtitleItem]
    var episodeIds: [String] = []       // ordre des épisodes (pour « suivant »)
    var providerBase: String? = nil     // add-on ayant fourni le flux (réutilisé)
    var episodeTitle: String? = nil     // « S2 · É6  Poissons », sous le titre
    var background: String? = nil
    var logo: String? = nil
    var expectedMs: UInt64? = nil       // durée annoncée du titre, si connue
    var range: VideoRange = .standard

    /// Quand une source n'est pas prête (abonnement debrid expiré, limite
    /// atteinte, fichier en préparation), l'add-on sert à sa place une vraie
    /// vidéo de quelques dizaines de secondes. La prendre pour l'épisode
    /// effacerait la reprise et le marquerait vu, puis le suivant, etc.
    func isPlaceholder(durationMs: UInt64) -> Bool {
        guard durationMs > 0 else { return false }
        if resumeOffsetMs >= durationMs { return true }
        guard let expectedMs, expectedMs >= 60_000 else { return durationMs < 60_000 }
        return durationMs < 120_000 && expectedMs > durationMs * 4
    }
}
