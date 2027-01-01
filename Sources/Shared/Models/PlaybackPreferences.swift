import Foundation

/// Préférences de lecture persistées : langue audio et sous-titres choisies.
/// Conservées entre les épisodes d'une série et entre les sessions (UserDefaults).
struct PlaybackPreferences {
    private let defaults: UserDefaults
    private let audioKey = "playback.audioLanguage"
    private let subtitleKey = "playback.subtitleLanguage"
    private let scaleKey = "playback.subtitleScale"

    private let qualityKey = "playback.quality"
    private let autoNextKey = "playback.autoNext"
    private let familyKey = "playback.sourceFamily"
    private let nativeHDRKey = "playback.nativeHDR"

    static let defaultSubtitleScale = 65

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Taille des sous-titres en % (défaut 65). Persistée et appliquée à la
    /// création du lecteur.
    var subtitleScale: Int {
        get {
            let value = defaults.integer(forKey: scaleKey)
            return value == 0 ? Self.defaultSubtitleScale : value
        }
        nonmutating set {
            defaults.set(max(20, min(200, newValue)), forKey: scaleKey)
        }
    }

    var audioLanguage: String? {
        get { defaults.string(forKey: audioKey) }
        nonmutating set { defaults.set(newValue, forKey: audioKey) }
    }

    /// Langue de sous-titres préférée. La valeur `"OFF"` = désactivés volontairement.
    var subtitleLanguage: String? {
        get { defaults.string(forKey: subtitleKey) }
        nonmutating set { defaults.set(newValue, forKey: subtitleKey) }
    }

    /// Qualité visée par le choix automatique de la source.
    var quality: QualityPreference {
        get { defaults.string(forKey: qualityKey).flatMap(QualityPreference.init) ?? .auto }
        nonmutating set { defaults.set(newValue.rawValue, forKey: qualityKey) }
    }

    /// Enchaîner automatiquement les épisodes (activé par défaut).
    var autoPlayNext: Bool {
        get { defaults.object(forKey: autoNextKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: autoNextKey) }
    }

    /// Lire les vidéos HDR et Dolby Vision avec le lecteur d'Apple (activé par défaut).
    var usesNativeHDR: Bool {
        get { defaults.object(forKey: nativeHDRKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: nativeHDRKey) }
    }

    /// Famille de source (`bingeGroup`) retenue pour un titre, afin de garder la
    /// même version d'un épisode à l'autre. Limité aux 60 derniers titres.
    func sourceFamily(for metaId: String) -> String? {
        families.first { $0.first == metaId }?.last
    }

    func setSourceFamily(_ family: String?, for metaId: String) {
        var kept = families.filter { $0.first != metaId }
        if let family { kept.insert([metaId, family], at: 0) }
        defaults.set(Array(kept.prefix(60)), forKey: familyKey)
    }

    private var families: [[String]] {
        (defaults.array(forKey: familyKey) as? [[String]] ?? []).filter { $0.count == 2 }
    }
}
