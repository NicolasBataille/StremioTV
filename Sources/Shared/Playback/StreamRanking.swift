import Foundation

/// Qualité visée par le choix automatique de la source.
enum QualityPreference: String, CaseIterable, Identifiable, Sendable {
    case auto, best, fullHD, hd

    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Automatique"
        case .best: return "La meilleure"
        case .fullHD: return "1080p"
        case .hd: return "720p"
        }
    }
    var explanation: String {
        switch self {
        case .auto: return "Jusqu’à 4K, en évitant les fichiers énormes qui saccadent en Wi-Fi."
        case .best: return "Toujours la plus haute qualité, même pour des fichiers de 60 Go."
        case .fullHD: return "Jamais au-dessus de 1080p."
        case .hd: return "Jamais au-dessus de 720p, pour une connexion lente."
        }
    }
    fileprivate var ceiling: StreamInfo.Resolution {
        switch self {
        case .auto, .best: return .uhd
        case .fullHD: return .fullHD
        case .hd: return .hd
        }
    }
}

/// Ce qu'une source annonce d'elle-même, extrait du texte libre des add-ons
/// (formats relevés sur des réponses réelles de Torrentio).
struct StreamInfo: Sendable, Equatable {
    enum Resolution: Int, Comparable, CaseIterable, Sendable {
        case unknown = 0, sd, hd, fullHD, uhd
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        var label: String {
            switch self {
            case .uhd: return "4K"
            case .fullHD: return "1080p"
            case .hd: return "720p"
            case .sd: return "SD"
            case .unknown: return "Autre"
            }
        }
    }

    var resolution: Resolution = .unknown
    var tags: [String] = []          // « Dolby Vision », « HDR », « REMUX », « Atmos »…
    var languages: [String] = []     // noms affichables (« Français »…)
    var isMulti = false
    var sizeBytes: Int64?
    var release: String = ""
    /// `true` = prêt côté debrid, `false` = à télécharger d'abord, `nil` = non précisé.
    var isCached: Bool?
    var isCamera = false             // filmé en salle
    var range: VideoRange = .standard
    var isDolbyVisionOnly: Bool { range == .dolbyVisionOnly }

    var sizeLabel: String? {
        sizeBytes.map { bytes in
            let gigabytes = Double(bytes) / 1_073_741_824
            return gigabytes >= 1
                ? String(format: gigabytes >= 10 ? "%.0f Go" : "%.1f Go", locale: Locale(identifier: "fr_FR"), gigabytes)
                : "\(Int(Double(bytes) / 1_048_576)) Mo"
        }
    }

    init(_ stream: StreamItem) {
        // Sans l'extension : « film.ts » n'est pas un film filmé en salle (« TS »).
        let filename = stream.behaviorHints?.filename.map { ($0 as NSString).deletingPathExtension }
        let body = [stream.name, stream.title, stream.description, filename]
            .compactMap { $0 }.joined(separator: "\n")
        let words = Self.words(body)
        func has(_ candidates: String...) -> Bool { candidates.contains { words.contains($0) } }

        if has("2160p", "4k", "uhd") { resolution = .uhd }
        else if has("1080p", "1080i", "1440p", "fhd") { resolution = .fullHD }
        else if has("720p") { resolution = .hd }
        else if has("480p", "576p", "360p", "dvdrip", "dvd", "xvid") { resolution = .sd }

        range = Self.range(in: body)
        if Self.hasDolbyVision(body) { tags.append("Dolby Vision") }
        if range == .hdr { tags.append("HDR") }
        if has("remux", "bdremux") { tags.append("REMUX") }
        else if has("bluray", "bdrip", "brrip") || body.localizedCaseInsensitiveContains("blu-ray") { tags.append("Blu-ray") }
        else if has("web", "webrip", "webdl") { tags.append("Web") }
        if has("atmos") { tags.append("Atmos") }
        isCamera = has("cam", "hdcam", "camrip", "telesync", "hdts", "ts", "telecine", "hdtc", "scr", "screener")
        if isCamera { tags.append("Filmé en salle") }

        isMulti = has("multi")
        var found: [String] = []
        for (flag, language) in Self.flags where body.contains(flag) { found.append(language) }
        if !found.contains("Français"), has("vff", "vf", "vf2", "vfq", "vfi", "truefrench", "french") {
            found.insert("Français", at: 0)
        }
        languages = found

        sizeBytes = stream.behaviorHints?.videoSize ?? Self.size(in: body)

        if let label = stream.name?.lowercased() {
            if label.contains("download") || label.contains("⬇") || label.contains("⏳") { isCached = false }
            else if label.contains("+]") || label.contains("⚡") { isCached = true }
        }

        release = stream.behaviorHints?.filename
            ?? (stream.title ?? stream.description)?.split(whereSeparator: \.isNewline).first.map(String.init)
            ?? stream.headline.replacingOccurrences(of: "\n", with: " ")
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "+") }.map(String.init))
    }

    private static func hasDolbyVision(_ text: String) -> Bool {
        !words(text).isDisjoint(with: ["dv", "dovi", "dolbyvision"]) || text.localizedCaseInsensitiveContains("dolby vision")
    }

    static func range(in text: String) -> VideoRange {
        if !words(text).isDisjoint(with: ["hdr", "hdr10", "hdr10+", "hdr10p", "hlg"]) { return .hdr }
        return hasDolbyVision(text) ? .dolbyVisionOnly : .standard
    }

    private static let flags: [(String, String)] = [
        ("🇫🇷", "Français"), ("🇬🇧", "English"), ("🇺🇸", "English"), ("🇪🇸", "Español"), ("🇲🇽", "Español"),
        ("🇩🇪", "Deutsch"), ("🇮🇹", "Italiano"), ("🇵🇹", "Português"), ("🇧🇷", "Português"),
        ("🇯🇵", "日本語"), ("🇰🇷", "한국어"), ("🇷🇺", "Русский"), ("🇳🇱", "Nederlands"),
    ]

    private static let sizePattern = try? NSRegularExpression(
        pattern: #"(\d+(?:[.,]\d+)?)\s*(TB|GB|GiB|MB|MiB|Go|Mo)\b"#, options: .caseInsensitive)

    private static func size(in text: String) -> Int64? {
        // Après « 💾 » quand il existe : un titre peut contenir « 10 GB » par hasard.
        let scope = text.range(of: "💾").map { String(text[$0.upperBound...]) } ?? text
        guard let match = sizePattern?.firstMatch(in: scope, range: NSRange(scope.startIndex..., in: scope)),
              let number = Range(match.range(at: 1), in: scope), let unit = Range(match.range(at: 2), in: scope),
              let value = Double(scope[number].replacingOccurrences(of: ",", with: ".")) else { return nil }
        let factor: Double
        switch scope[unit].lowercased().first {
        case "t": factor = 1_099_511_627_776
        case "g": factor = 1_073_741_824
        default: factor = 1_048_576
        }
        return Int64(value * factor)
    }
}

/// Source accompagnée de ce qu'elle annonce.
struct RankedStream: Identifiable, Sendable {
    let stream: StreamItem
    let info: StreamInfo
    var id: String { stream.id }
}

/// Classe les sources lisibles : la première est celle lancée par « Lecture ».
struct StreamRanking {
    var quality: QualityPreference = .auto
    /// Langue audio choisie par l'utilisateur dans le lecteur (« Français »…).
    var audioLanguage: String?
    /// Famille de la dernière source lue pour ce titre : garde la même version
    /// d'un épisode à l'autre.
    var bingeGroup: String?
    /// Faux : les vidéos en Dolby Vision seul passent après les autres, leurs
    /// couleurs seraient fausses.
    var playsDolbyVision = false

    private static let heavyFile: Int64 = 30 * 1_073_741_824

    func rank(_ streams: [StreamItem]) -> [RankedStream] {
        streams.enumerated()
            .filter { $0.element.isDirectlyPlayable }
            .map { (index: $0.offset, ranked: RankedStream(stream: $0.element, info: StreamInfo($0.element))) }
            .map { (key: key($0.ranked, index: $0.index), ranked: $0.ranked) }
            .sorted { $0.key.lexicographicallyPrecedes($1.key) }
            .map(\.ranked)
    }

    /// Du critère le plus important au moins important ; plus petit = meilleur.
    private func key(_ item: RankedStream, index: Int) -> [Int] {
        let info = item.info
        let ready = info.isCached == true ? 0 : (info.isCached == nil ? 1 : 2)
        let sameFamily = bingeGroup != nil && item.stream.behaviorHints?.bingeGroup == bingeGroup
        let overCeiling = info.resolution > quality.ceiling
        let heavy = quality != .best && (info.sizeBytes ?? 0) > Self.heavyFile
        return [
            info.isCamera ? 1 : 0,
            ready,
            sameFamily ? 0 : 1,
            speaksPreferredLanguage(info) ? 0 : 1,
            info.isDolbyVisionOnly && !playsDolbyVision ? 1 : 0,
            overCeiling ? 1 : 0,
            heavy ? 1 : 0,
            // Au-dessus du plafond, la moins haute d'abord.
            overCeiling ? info.resolution.rawValue : -info.resolution.rawValue,
            index,
        ]
    }

    private func speaksPreferredLanguage(_ info: StreamInfo) -> Bool {
        // L'anglais est rarement précisé : ne rien pénaliser dans ce cas.
        guard let audioLanguage, audioLanguage != "English" else { return true }
        return info.languages.contains(audioLanguage) || (info.isMulti && audioLanguage == "Français")
    }
}
