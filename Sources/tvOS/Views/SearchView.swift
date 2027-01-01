import SwiftUI

/// Recherche dans tous les add-ons. Sans saisie, propose les titres populaires.
struct SearchView: View {
    @Environment(AddonRepository.self) private var repo
    @State private var model = SearchViewModel()
    @State private var popular: [MetaPreview] = []

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                if model.lastQuery.isEmpty {
                    shelf("Populaires en ce moment", popular)
                } else if model.results.isEmpty {
                    if model.isSearching {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 90)
                    } else {
                        StageMessage(icon: "magnifyingglass", title: "Aucun résultat pour « \(model.lastQuery) »",
                                     detail: "Vérifie l’orthographe, ou essaie le titre original.")
                            .padding(.top, 60)
                    }
                } else {
                    shelf("Films", model.movies)
                    shelf("Séries", model.series)
                }
            }
            .padding(.top, 20)
            .padding(.bottom, 60)
        }
        .ignoresSafeArea(edges: [.horizontal, .bottom])
        .searchable(text: $model.query, prompt: "Film, série…")
        .task(id: model.query) { await model.search(query: model.query, addons: repo.addons) }
        .task {
            guard popular.isEmpty else { return }
            let base = AddonRepository.cinemeta.base
            popular = Array(((try? await AddonClient().catalog(base: base, type: "movie", id: "top")) ?? []).prefix(20))
        }
    }

    @ViewBuilder private func shelf(_ title: String, _ metas: [MetaPreview]) -> some View {
        if !metas.isEmpty {
            Shelf(title: title) {
                ForEach(metas) { meta in
                    NavigationLink(value: Route.detail(meta)) { PosterTile(meta: meta) }
                        .buttonStyle(TitledTileStyle(title: meta.name ?? "", subtitle: meta.releaseInfo))
                }
            }
        }
    }
}
