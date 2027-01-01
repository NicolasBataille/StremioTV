import SwiftUI
import Observation

/// Films ou Séries : les catalogues de ce type et leur état, gardés d'une
/// section à l'autre.
@Observable
@MainActor
final class BrowseModel {
    let type: String
    let grid = CatalogGridViewModel()
    private(set) var catalogs: [HomeViewModel.CatalogSection] = []
    private(set) var hasLoadedCatalogs = false
    var selectedId: String?
    var genre: String?
    @ObservationIgnored private var loadedKey: [String]?

    init(type: String) { self.type = type }

    var selected: HomeViewModel.CatalogSection? { catalogs.first { $0.id == selectedId } }

    func loadCatalogs(_ addons: [InstalledAddon]) async {
        guard loadedKey != addons.map(\.id) || catalogs.isEmpty else { return }
        var found: [HomeViewModel.CatalogSection] = []
        for addon in addons {
            var manifest = addon.manifest
            if manifest == nil { manifest = try? await AddonClient().manifest(base: addon.base) }
            for catalog in manifest?.catalogs ?? [] where catalog.type == type && catalog.isBrowsable {
                found.append(.init(id: "\(addon.base)|\(catalog.uniqueKey)", title: catalog.friendlyTitle,
                                   addonName: manifest?.name ?? addon.name, base: addon.base, type: catalog.type,
                                   catalogId: catalog.id, genres: catalog.genres))
            }
        }
        guard !Task.isCancelled else { return }
        catalogs = found
        hasLoadedCatalogs = true
        loadedKey = addons.map(\.id)
        if selected == nil { selectedId = found.first?.id; genre = nil }
    }

    func openSelection() async {
        guard let selected else { return }
        await grid.open(base: selected.base, type: selected.type, catalogId: selected.catalogId, genre: genre)
    }
}

@Observable
@MainActor
final class BrowseModels {
    @ObservationIgnored private var models: [String: BrowseModel] = [:]
    func model(for type: String) -> BrowseModel {
        if let model = models[type] { return model }
        let model = BrowseModel(type: type)
        models[type] = model
        return model
    }
}

/// Films ou Séries, par catalogue et par genre.
struct BrowseScreen: View {
    let type: String
    @Environment(BrowseModels.self) private var models

    var body: some View { Content(model: models.model(for: type)) }

    private struct Content: View {
        @Bindable var model: BrowseModel
        @Environment(AddonRepository.self) private var repo

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if model.catalogs.count > 1 {
                        ChipBar {
                            ForEach(model.catalogs) { catalog in
                                Chip(title: catalog.title, isSelected: catalog.id == model.selectedId) {
                                    model.genre = nil
                                    model.selectedId = catalog.id
                                }
                            }
                        }
                    }
                    if model.hasLoadedCatalogs, model.catalogs.isEmpty {
                        StageMessage(icon: "wifi.exclamationmark", title: "Aucun catalogue",
                                     detail: "Tes add-ons n’ont pas répondu, ou n’en proposent pas.", actionTitle: "Réessayer") {
                            Task { await model.loadCatalogs(repo.addons) }
                        }
                        .padding(.top, 90)
                    } else {
                        CatalogResults(model: model.grid).padding(.top, 12)
                    }
                }
                .padding(.bottom, 24)
            }
            .background(Color.ink.ignoresSafeArea())
            .navigationTitle(CatalogDescriptor.typeLabel(model.type))
            .sectionTitleDisplay()
            .toolbar { GenreMenu(genres: model.selected?.genres ?? [], selection: $model.genre) }
            .task(id: repo.addons.map(\.id)) { await model.loadCatalogs(repo.addons) }
            .task(id: [model.selectedId, model.genre]) { await model.openSelection() }
        }
    }
}

/// Un catalogue entier (« Tout voir »).
struct CatalogScreen: View {
    let catalog: HomeViewModel.CatalogSection
    @State private var model = CatalogGridViewModel()
    @State private var genre: String?

    var body: some View {
        ScrollView {
            CatalogResults(model: model).padding(.vertical, 12)
        }
        .background(Color.ink.ignoresSafeArea())
        .navigationTitle(catalog.title)
        .toolbar { GenreMenu(genres: catalog.genres, selection: $genre) }
        .task(id: genre) {
            await model.open(base: catalog.base, type: catalog.type, catalogId: catalog.catalogId, genre: genre)
        }
    }
}

/// Filtre par genre, dans la barre de navigation : une vingtaine de choix
/// tiennent mieux dans un menu que dans une seconde rangée de pilules.
private struct GenreMenu: ToolbarContent {
    let genres: [String]
    @Binding var selection: String?

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if !genres.isEmpty {
                Menu {
                    Picker("Genre", selection: $selection) {
                        Text("Tous les genres").tag(String?.none)
                        ForEach(genres, id: \.self) { Text(GenreNames.display($0)).tag(Optional($0)) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(selection.map(GenreNames.display) ?? "Tous les genres")
                        Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.textPrimary)
                    .padding(.horizontal, 4)
                }
                .accessibilityLabel("Genre : \(selection.map(GenreNames.display) ?? "tous")")
            }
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
            .padding(.top, 90)
        } else if model.metas.isEmpty && model.reachedEnd {
            StageMessage(icon: "film.stack", title: "Rien dans ce genre", detail: "Essaie un autre genre ou un autre catalogue.")
                .padding(.top, 90)
        } else if model.metas.isEmpty {
            PosterGridSkeleton()
        } else {
            PosterGrid(metas: model.metas) { Task { await model.loadMore() } }
            if model.isLoading { ProgressView().frame(maxWidth: .infinity).padding(24) }
        }
    }
}
