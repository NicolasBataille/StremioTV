import Foundation

/// Réponse de flux : `GET {base}/stream/{type}/{id}.json`.
struct StreamResponse: Codable, Sendable {
    let streams: [StreamItem]?
}

/// Un flux proposé par un add-on. Selon l'add-on, il fournit :
/// - `url` : lien HTTP(S) direct → lisible par le lecteur (cas debrid)
/// - `infoHash` : torrent → nécessite le streaming-server Stremio
/// - `ytId` : vidéo YouTube → non gérée
struct StreamItem: Codable, Sendable, Identifiable {
    let url: String?
    let ytId: String?
    let infoHash: String?
    let fileIdx: Int?
    let name: String?
    let title: String?
    let description: String?
    let behaviorHints: StreamBehaviorHints?

    /// Add-on (base) qui a fourni ce flux — rempli après récupération, non décodé.
    var sourceBase: String?
    /// Nom lisible de cet add-on, lui aussi rempli après coup.
    var sourceName: String?

    private enum CodingKeys: String, CodingKey {
        case url, ytId, infoHash, fileIdx, name, title, description, behaviorHints
    }

    var id: String {
        [sourceBase, url, infoHash, ytId, name, title].compactMap { $0 }.joined(separator: "·")
    }

    var headline: String { name ?? "Source" }
    var subtitle: String? { title ?? description }

    /// URL directement lisible (HTTP/HTTPS uniquement).
    var playableURL: URL? {
        guard let url, let parsed = URL(string: url),
              parsed.scheme?.hasPrefix("http") == true else { return nil }
        return parsed
    }

    var isDirectlyPlayable: Bool { playableURL != nil }
    var isTorrent: Bool { url == nil && infoHash != nil }
}

struct StreamBehaviorHints: Codable, Sendable {
    let notWebReady: Bool?
    let bingeGroup: String?
    var filename: String? = nil
    var videoSize: Int64? = nil

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        notWebReady = try? c.decode(Bool.self, forKey: "notWebReady")
        bingeGroup = c.text("bingeGroup")
        filename = c.text("filename")
        videoSize = c.integer("videoSize").map(Int64.init)
    }
}
