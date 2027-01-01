import Foundation

/// Conversion d'un code/nom de langue en libellé lisible.
enum LanguageNames {
    private static let map: [String: String] = [
        "fr": "Français", "fre": "Français", "fra": "Français", "french": "Français",
        "en": "English", "eng": "English", "english": "English",
        "es": "Español", "spa": "Español", "spanish": "Español",
        "de": "Deutsch", "ger": "Deutsch", "deu": "Deutsch", "german": "Deutsch",
        "it": "Italiano", "ita": "Italiano", "italian": "Italiano",
        "pt": "Português", "por": "Português", "portuguese": "Português",
        "nl": "Nederlands", "dut": "Nederlands", "nld": "Nederlands",
        "ru": "Русский", "rus": "Русский", "russian": "Русский",
        "ar": "العربية", "ara": "العربية", "arabic": "العربية",
        "ja": "日本語", "jpn": "日本語", "japanese": "日本語",
        "ko": "한국어", "kor": "한국어", "korean": "한국어",
        "zh": "中文", "chi": "中文", "zho": "中文", "chinese": "中文",
    ]

    static func display(_ code: String) -> String {
        let key = code.lowercased().trimmingCharacters(in: .whitespaces)
        return map[key] ?? code.capitalized
    }
}

/// Genres de Cinemeta, traduits. Inconnu = affiché tel quel.
enum GenreNames {
    private static let map: [String: String] = [
        "Action": "Action", "Adventure": "Aventure", "Animation": "Animation", "Biography": "Biographie",
        "Comedy": "Comédie", "Crime": "Policier", "Documentary": "Documentaire", "Drama": "Drame",
        "Family": "Famille", "Fantasy": "Fantastique", "Game-Show": "Jeu télévisé", "History": "Histoire",
        "Horror": "Horreur", "Music": "Musique", "Musical": "Comédie musicale", "Mystery": "Mystère",
        "News": "Actualités", "Reality-TV": "Téléréalité", "Romance": "Romance", "Sci-Fi": "Science-fiction",
        "Sport": "Sport", "Talk-Show": "Talk-show", "Thriller": "Thriller", "War": "Guerre", "Western": "Western",
    ]

    static func display(_ genre: String) -> String { map[genre] ?? genre }
}
