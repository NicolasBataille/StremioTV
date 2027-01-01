import SwiftUI

/// Catalogue complet en grille, avec filtre par genre et chargement progressif.
struct CatalogView: View {
    let section: HomeViewModel.CatalogSection

    @State private var model = CatalogGridViewModel()
    @State private var genre: String?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 30) {
                PageTitle(text: section.title)
                GenreBar(genres: section.genres, selection: $genre)
                CatalogResults(model: model)
            }
            .padding(.horizontal, Stage.margin)
            .padding(.vertical, 60)
        }
        .ignoresSafeArea()
        .background(Color.ink.ignoresSafeArea())
        .task(id: genre) {
            await model.open(base: section.base, type: section.type, catalogId: section.catalogId, genre: genre)
        }
    }
}

/// Films ou Séries : tous les catalogues de ce type, au choix, filtrables.
struct BrowseView: View {
    let type: String

    @Environment(AddonRepository.self) private var repo
    @State private var model = CatalogGridViewModel()
    @State private var catalogs: [HomeViewModel.CatalogSection] = []
    @State private var selected: HomeViewModel.CatalogSection?
    @State private var genre: String?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                if catalogs.count > 1 { catalogBar }
                GenreBar(genres: selected?.genres ?? [], selection: $genre)
                CatalogResults(model: model).padding(.top, 14)
            }
            .padding(.horizontal, Stage.margin)
            .padding(.top, 170)
            .padding(.bottom, 60)
        }
        .ignoresSafeArea()
        .task(id: repo.addons.map(\.id)) { await loadCatalogs() }
        .task(id: [selected?.id, genre]) {
            guard let selected else { return }
            await model.open(base: selected.base, type: selected.type, catalogId: selected.catalogId, genre: genre)
        }
    }

    private var catalogBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(catalogs) { catalog in
                    Button(catalog.title) {
                        genre = nil
                        selected = catalog
                    }
                    .buttonStyle(ChipButtonStyle(isSelected: catalog.id == selected?.id))
                }
            }
            .padding(.vertical, 8)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func loadCatalogs() async {
        var found: [HomeViewModel.CatalogSection] = []
        for addon in repo.addons {
            var manifest = addon.manifest
            if manifest == nil { manifest = try? await AddonClient().manifest(base: addon.base) }
            for catalog in manifest?.catalogs ?? [] where catalog.type == type && catalog.isBrowsable {
                found.append(.init(id: "\(addon.base)|\(catalog.uniqueKey)", title: catalog.friendlyTitle,
                                   addonName: manifest?.name ?? addon.name, base: addon.base, type: catalog.type,
                                   catalogId: catalog.id, genres: catalog.genres))
            }
        }
        catalogs = found
        if selected == nil || !found.contains(where: { $0.id == selected?.id }) { selected = found.first }
    }
}

/// Genres proposés par le catalogue.
private struct GenreBar: View {
    let genres: [String]
    @Binding var selection: String?

    var body: some View {
        if !genres.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("Tous") { selection = nil }
                        .buttonStyle(ChipButtonStyle(isSelected: selection == nil))
                    ForEach(genres, id: \.self) { genre in
                        Button(GenreNames.display(genre)) { selection = genre }
                            .buttonStyle(ChipButtonStyle(isSelected: selection == genre))
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollClipDisabled()
            .focusSection()
        }
    }
}

/// Grille du catalogue ouvert, avec ses états d'attente et d'erreur.
private struct CatalogResults: View {
    let model: CatalogGridViewModel

    var body: some View {
        if model.failed {
            StageMessage(icon: "wifi.exclamationmark", title: "Ce catalogue ne répond pas",
                         detail: "L’add-on est peut-être indisponible un moment.", actionTitle: "Réessayer") {
                Task { await model.retry() }
            }
            .padding(.top, 120)
        } else if model.metas.isEmpty && model.reachedEnd {
            StageMessage(icon: "film.stack", title: "Rien dans ce genre", detail: "Essaie un autre genre ou un autre catalogue.")
                .padding(.top, 120)
        } else if model.metas.isEmpty {
            LazyVGrid(columns: PosterGrid.columns, alignment: .leading, spacing: 46) {
                ForEach(0..<14, id: \.self) { _ in TilePlaceholder() }
            }
        } else {
            PosterGrid(metas: model.metas, onReachEnd: { Task { await model.loadMore() } })
            if model.isLoading { ProgressView().frame(maxWidth: .infinity).padding(40) }
        }
    }
}
