import SwiftUI

/// Recherche dans tous les add-ons. Sans saisie, propose les titres populaires.
struct SearchScreen: View {
    private enum Scope: String, CaseIterable { case all = "Tout", movies = "Films", series = "Séries" }

    @Environment(AddonRepository.self) private var repo
    /// Partagé via `MainShell` : la saisie et les résultats survivent à un
    /// changement de section.
    @Environment(SearchViewModel.self) private var model
    @Environment(HomeViewModel.self) private var home
    @Environment(\.metrics) private var metrics
    @State private var scope: Scope = .all

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content }
                .padding(.top, 8)
                .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.ink.ignoresSafeArea())
        .navigationTitle("Recherche")
        .sectionTitleDisplay()
        // Toujours visible sous le titre : sinon il faut tirer la page (iPhone)
        // ou le chercher dans le coin (iPad).
        .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Film, série…")
        .autocorrectionDisabled()
        .task(id: model.query) { await model.search(query: model.query, addons: repo.addons) }
        .task { await home.load(addons: repo.addons) }
        .onChange(of: model.lastQuery) { _, _ in scope = .all }
    }

    @ViewBuilder private var content: some View {
        if model.lastQuery.isEmpty {
            popular
        } else if model.results.isEmpty {
            if model.isSearching {
                PosterGridSkeleton()
            } else {
                StageMessage(icon: "magnifyingglass", title: "Aucun résultat pour « \(model.lastQuery) »",
                             detail: "Vérifie l’orthographe, ou essaie le titre original.", actionTitle: "Effacer") { model.query = "" }
                    .padding(.top, 80)
            }
        } else {
            if !model.movies.isEmpty, !model.series.isEmpty {
                ChipBar {
                    ForEach(Scope.allCases, id: \.self) { value in
                        Chip(title: value.rawValue, isSelected: scope == value, count: results(value).count) { scope = value }
                    }
                }
            }
            PosterGrid(metas: results(scope)).opacity(model.isSearching ? 0.5 : 1)
        }
    }

    private func results(_ scope: Scope) -> [MetaPreview] {
        switch scope {
        case .all: return model.results
        case .movies: return model.movies
        case .series: return model.series
        }
    }

    @ViewBuilder private var popular: some View {
        if let section = home.sections.first(where: { !$0.metas.isEmpty }) {
            Text("Populaires en ce moment").font(.title3.weight(.bold)).foregroundStyle(Color.textPrimary)
                .padding(.horizontal, metrics.margin)
            PosterGrid(metas: Array(section.metas.prefix(24)))
        } else if home.isLoading || home.errorMessage == nil {
            PosterGridSkeleton()
        } else {
            StageMessage(icon: "magnifyingglass", title: "Que veux-tu regarder ?",
                         detail: "Cherche un film ou une série dans tous tes add-ons.").padding(.top, 80)
        }
    }
}
