import Foundation
import Observation

/// Fiche d'un titre : méta-données complètes (épisodes, synopsis, casting) et,
/// pour l'écran des sources, liste des flux classés.
@Observable
@MainActor
final class DetailViewModel {
    private(set) var meta: MetaDetail?
    private(set) var isLoadingMeta = false

    private(set) var streams: [RankedStream] = []
    /// Sources non lisibles ici (torrents sans debrid), pour l'expliquer.
    private(set) var unplayableCount = 0
    private(set) var isLoadingStreams = false

    private let client = AddonClient()

    /// Id de la fiche déjà chargée depuis un add-on (le repli sur l'aperçu n'est
    /// pas mémorisé, pour retenter au prochain affichage).
    @ObservationIgnored private var loadedId: String?

    func loadMeta(preview: MetaPreview, addons: [InstalledAddon]) async {
        if loadedId == preview.id { return }
        isLoadingMeta = true
        defer { isLoadingMeta = false }
        let type = preview.type ?? "movie"

        for addon in StreamResolver.providers(of: "meta", type: type, id: preview.id, in: addons) {
            if let detail = try? await client.meta(base: addon.base, type: type, id: preview.id) {
                meta = detail
                loadedId = preview.id
                return
            }
            if Task.isCancelled { return }
        }
        meta = MetaDetail(from: preview)
    }

    func loadStreams(type: String, id: String, addons: [InstalledAddon], ranking: StreamRanking) async {
        guard streams.isEmpty, !isLoadingStreams else { return }
        isLoadingStreams = true
        // Lancer une vidéo masque cet écran : la recherche continue derrière.
        await Task { await collectStreams(type: type, id: id, addons: addons, ranking: ranking) }.value
    }

    private func collectStreams(type: String, id: String, addons: [InstalledAddon], ranking: StreamRanking) async {
        defer { isLoadingStreams = false }
        for await found in StreamResolver(addons: addons).streams(type: type, id: id) {
            let ranked = await Task.detached { ranking.rank(found) }.value
            streams = ranked
            unplayableCount = found.count - ranked.count
        }
    }
}
