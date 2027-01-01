import Foundation
import Observation

/// Catalogue complet paginé (chargement progressif via l'extra `skip`),
/// filtrable par genre.
@Observable
@MainActor
final class CatalogGridViewModel {
    private(set) var metas: [MetaPreview] = []
    private(set) var isLoading = false
    private(set) var reachedEnd = false
    private(set) var failed = false

    private let client = AddonClient()
    /// Nombre d'éléments reçus, doublons compris : c'est lui que `skip` attend.
    @ObservationIgnored private var received = 0
    @ObservationIgnored private var source: [String] = []
    /// Change à chaque ouverture : une réponse en retard, même du même
    /// catalogue, ne compte plus.
    @ObservationIgnored private var generation = 0

    /// Ouvre un catalogue. Sans effet s'il est déjà affiché (retour d'une fiche).
    func open(base: String, type: String, catalogId: String, genre: String? = nil) async {
        let wanted = [base, type, catalogId, genre ?? ""]
        guard wanted != source || (metas.isEmpty && !isLoading) else { return }
        source = wanted
        generation += 1
        metas = []; received = 0; reachedEnd = false; failed = false; isLoading = false
        await loadMore()
    }

    /// Le chargement appartient au modèle, pas à l'écran : un aller-retour entre
    /// onglets ne l'interrompt pas à mi-chemin.
    func loadMore() async {
        guard !isLoading, !reachedEnd, source.count == 4 else { return }
        isLoading = true
        await Task { await fetchPage() }.value
    }

    private func fetchPage() async {
        let request = source, generation = generation
        do {
            let page = try await client.catalog(
                base: request[0], type: request[1], id: request[2],
                skip: received, genre: request[3].isEmpty ? nil : request[3]
            )
            guard generation == self.generation else { return }   // catalogue changé entre-temps
            received += page.count
            // La taille d'une page varie selon l'add-on (49 chez Cinemeta) : seule
            // une page sans rien de neuf marque la fin.
            var seen = Set(metas.map(\.id))
            let fresh = page.filter { seen.insert($0.id).inserted }
            metas += fresh
            reachedEnd = fresh.isEmpty
        } catch {
            guard generation == self.generation else { return }
            failed = metas.isEmpty
            reachedEnd = true
        }
        isLoading = false
    }

    func retry() async {
        reachedEnd = false; failed = false
        await loadMore()
    }
}
