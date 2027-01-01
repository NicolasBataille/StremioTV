import Foundation
import Observation

/// Charge, pour chaque add-on, la 1re page de ses catalogues et expose des
/// rangées prêtes à afficher. Toutes les rangées existent dès le départ, à leur
/// place définitive, et se remplissent ensuite : rien ne saute sous le focus.
@Observable
@MainActor
final class HomeViewModel {
    struct CatalogSection: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let addonName: String
        let base: String
        let type: String
        let catalogId: String
        var genres: [String] = []
        /// `nil` tant que la rangée charge.
        var loaded: [MetaPreview]?
        var metas: [MetaPreview] { loaded ?? [] }
        var isLoading: Bool { loaded == nil }
    }

    /// Prochain épisode d'une série suivie.
    struct UpcomingEpisode: Identifiable, Sendable {
        let meta: MetaPreview
        let video: MetaVideo
        let date: Date
        var id: String { video.id }
    }

    private(set) var sections: [CatalogSection] = []
    private(set) var upcoming: [UpcomingEpisode] = []
    /// Tous les épisodes des séries arrêtées au générique ; vide si introuvables.
    private var episodes: [String: [MetaVideo]] = [:]
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    private let client = AddonClient()

    /// Clé (ids des add-ons) du dernier chargement **complet** réussi : on ne
    /// recharge que si la liste a changé, ou sur demande explicite.
    @ObservationIgnored private var loadedKey: [String]?
    @ObservationIgnored private var upcomingKey: [String]?

    @ObservationIgnored private var loading: (key: [String], task: Task<Void, Never>)?

    /// Le chargement appartient au modèle : si l'écran disparaît en route (les
    /// onglets se préparent à l'avance), il va quand même à son terme.
    func load(addons: [InstalledAddon], force: Bool = false) async {
        let key = addons.map(\.id)
        if !force {
            if let loading, loading.key == key { return await loading.task.value }
            if loadedKey == key, !sections.isEmpty { return }
        }
        loading?.task.cancel()
        let task = Task { await fetch(addons: addons, key: key) }
        loading = (key, task)
        await task.value
    }

    private func fetch(addons: [InstalledAddon], key: [String]) async {
        isLoading = true
        errorMessage = nil
        // Un chargement plus récent a pu prendre la suite : lui seul conclut.
        defer { if !Task.isCancelled { isLoading = false; loading = nil } }

        // 1. Manifests en parallèle (ordre conservé).
        let manifests: [Manifest?] = await withTaskGroup(of: (Int, Manifest?).self) { group in
            for (index, addon) in addons.enumerated() {
                group.addTask { (index, await self.resolveManifest(addon)) }
            }
            var result = [Manifest?](repeating: nil, count: addons.count)
            for await (index, manifest) in group { result[index] = manifest }
            return result
        }
        if Task.isCancelled { return }

        // 2. Squelette des rangées, dans l'ordre. Au rechargement, on garde le
        //    contenu déjà affiché jusqu'à l'arrivée du nouveau.
        let previous = Dictionary(sections.map { ($0.id, $0.loaded) }, uniquingKeysWith: { a, _ in a })
        var skeleton: [CatalogSection] = []
        for (index, addon) in addons.enumerated() {
            guard let manifest = manifests[index] else { continue }
            for catalog in manifest.catalogs ?? [] where catalog.isBrowsable {
                let id = "\(addon.base)|\(catalog.uniqueKey)"
                guard !skeleton.contains(where: { $0.id == id }) else { continue }
                skeleton.append(CatalogSection(
                    id: id, title: catalog.friendlyTitle, addonName: manifest.name,
                    base: addon.base, type: catalog.type, catalogId: catalog.id,
                    genres: catalog.genres, loaded: previous[id] ?? nil
                ))
            }
        }
        sections = skeleton

        // 3. Remplissage au fil des réponses.
        await withTaskGroup(of: (String, [MetaPreview]).self) { group in
            for section in skeleton {
                group.addTask {
                    (section.id, (try? await self.client.catalog(base: section.base, type: section.type, id: section.catalogId)) ?? [])
                }
            }
            for await (id, metas) in group {
                if Task.isCancelled { return }
                guard let index = sections.firstIndex(where: { $0.id == id }) else { continue }
                if metas.isEmpty, sections[index].loaded?.isEmpty != false {
                    sections.remove(at: index)      // rangée vide : on la retire
                } else if !metas.isEmpty {
                    var seen = Set<String>()
                    sections[index].loaded = metas.filter { seen.insert($0.id).inserted }
                }
            }
        }

        if Task.isCancelled { return }
        if !sections.isEmpty { loadedKey = key }
        errorMessage = sections.isEmpty ? "Vérifie ta connexion, puis réessaie." : nil
    }

    /// Prochains épisodes des séries suivies, du plus proche au plus lointain.
    func loadUpcoming(series: [LibraryItem], now: Date = Date()) async {
        let ids = Array(series.filter { $0.type == "series" && $0.id.hasPrefix("tt") }.prefix(60).map(\.id))
        guard !ids.isEmpty else { upcoming = []; upcomingKey = nil; return }
        guard Set(ids) != Set(upcomingKey ?? []) else { return }
        guard let details = try? await client.calendar(base: AddonRepository.cinemeta.base, seriesIds: ids) else { return }
        upcomingKey = ids
        upcoming = details.compactMap { detail in
            guard let next = SeriesGuide(videos: detail.videos ?? [], state: nil, now: now).nextUpcoming,
                  let date = next.releaseDate else { return nil }
            return UpcomingEpisode(meta: MetaPreview(from: detail), video: next, date: date)
        }
        .sorted { $0.date < $1.date }
    }

    /// Séries arrêtées au générique dont on ne connaît pas encore la suite.
    func awaitingNextEpisode(_ items: [LibraryItem]) -> [String] {
        items.filter { $0.type == "series" && $0.id.hasPrefix("tt") && $0.progress >= SeriesGuide.creditsThreshold }
            .map(\.id).filter { episodes[$0] == nil }
    }

    func loadNextEpisodes(_ ids: [String]) async {
        await withTaskGroup(of: (String, [MetaVideo]).self) { group in
            for id in ids {
                group.addTask { [client] in
                    (id, (try? await client.meta(base: AddonRepository.cinemeta.base, type: "series", id: id))?.videos ?? [])
                }
            }
            for await (id, videos) in group where !Task.isCancelled { episodes[id] = videos }
        }
    }

    /// « Reprendre » tel qu'on l'attend : un épisode arrêté au générique laisse la
    /// place au suivant, et ce qui est terminé disparaît. Stremio le fait à la
    /// fermeture du lecteur, mais pas toutes les apps. Rien n'est écrit ici.
    func resumable(_ items: [LibraryItem]) -> [LibraryItem] {
        items.compactMap { item in
            guard item.progress >= SeriesGuide.creditsThreshold else { return item }
            guard item.type == "series" else { return nil }
            guard let videos = episodes[item.id], let current = item.state.videoId,
                  videos.contains(where: { $0.id == current }) else { return item }
            guard let next = SeriesGuide(videos: videos, state: nil).nextReleased(after: current) else { return nil }
            var advanced = item
            advanced.finish(nextId: next.id)
            return advanced
        }
    }

    private func resolveManifest(_ addon: InstalledAddon) async -> Manifest? {
        if let manifest = addon.manifest { return manifest }
        return try? await client.manifest(base: addon.base)
    }
}
