import Foundation
import Observation

/// Recherche multi-add-ons : interroge **en parallèle** les catalogues qui
/// acceptent une recherche, puis fusionne et dédoublonne par identifiant.
@Observable
@MainActor
final class SearchViewModel {
    private(set) var results: [MetaPreview] = []
    private(set) var isSearching = false
    private(set) var lastQuery = ""
    /// Texte saisi dans la barre de recherche (conservé entre deux affichages).
    var query = ""

    private let client = AddonClient()

    /// Dernière requête allée à son terme : évite de relancer la même recherche
    /// quand l'écran réapparaît.
    @ObservationIgnored private var completedQuery: String?

    var movies: [MetaPreview] { results.filter { !$0.isSeries } }
    var series: [MetaPreview] { results.filter(\.isSeries) }

    /// À appeler à chaque frappe depuis une tâche annulable : attend une courte
    /// pause dans la saisie avant d'interroger les add-ons.
    func search(query: String, addons: [InstalledAddon], debounce: Duration = .milliseconds(350)) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == completedQuery { return }
        guard trimmed.count >= 2 else { clear(); return }

        try? await Task.sleep(for: debounce)
        if Task.isCancelled { return }

        completedQuery = nil
        lastQuery = trimmed
        isSearching = true
        defer { if lastQuery == trimmed { isSearching = false } }

        let found = await withTaskGroup(of: (Int, [MetaPreview]).self) { group in
            for (index, addon) in addons.enumerated() {
                group.addTask { (index, await self.search(trimmed, in: addon)) }
            }
            var byOrder: [Int: [MetaPreview]] = [:]
            for await (index, metas) in group { byOrder[index] = metas }
            return byOrder.keys.sorted().flatMap { byOrder[$0] ?? [] }
        }
        // La requête a pu changer entre-temps : résultats périmés ignorés.
        guard !Task.isCancelled, lastQuery == trimmed else { return }

        var seen = Set<String>()
        results = found.filter { seen.insert($0.id).inserted }
        completedQuery = trimmed
    }

    func clear() {
        results = []
        lastQuery = ""
        completedQuery = nil
        isSearching = false
    }

    private func search(_ query: String, in addon: InstalledAddon) async -> [MetaPreview] {
        var manifest = addon.manifest
        if manifest == nil { manifest = try? await client.manifest(base: addon.base) }
        var merged: [MetaPreview] = []
        for catalog in manifest?.catalogs ?? [] where catalog.extra?.contains(where: { $0.name == "search" }) ?? false {
            if Task.isCancelled { break }
            merged += (try? await client.catalog(base: addon.base, type: catalog.type, id: catalog.id, search: query)) ?? []
        }
        return merged
    }
}
