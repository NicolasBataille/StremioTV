import SwiftUI

/// Bibliothèque du compte, filtrable et triable.
struct LibraryScreen: View {
    private enum Filter: String, CaseIterable { case all = "Tout", movies = "Films", series = "Séries" }
    private enum Order: String, CaseIterable { case recent = "Récents", title = "De A à Z" }

    @Environment(LibraryStore.self) private var library
    @Environment(SessionStore.self) private var session
    @Environment(AppNavigator.self) private var navigator
    @SceneStorage("library.filter") private var filter: Filter = .all
    @SceneStorage("library.order") private var order: Order = .recent

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if session.status != .loggedIn {
                    StageMessage(icon: "person.crop.circle", title: "Ta bibliothèque t’attend",
                                 detail: "Connecte ton compte Stremio pour retrouver tes titres et reprendre où tu en étais.",
                                 actionTitle: "Se connecter") { session.requestLogin() }
                        .padding(.top, 110)
                } else if library.library.isEmpty, library.isLoading {
                    PosterGridSkeleton().padding(.top, 8)
                } else if library.library.isEmpty {
                    StageMessage(icon: "rectangle.stack.badge.plus", title: "Rien ici pour l’instant",
                                 detail: "Depuis une fiche, choisis « Ajouter » pour garder un film ou une série sous la main.",
                                 actionTitle: "Actualiser") { Task { await library.refresh() } }
                        .padding(.top, 110)
                } else {
                    ChipBar {
                        ForEach(Filter.allCases, id: \.self) { value in
                            Chip(title: value.rawValue, isSelected: filter == value) { filter = value }
                        }
                    }
                    if items.isEmpty {
                        StageMessage(icon: "rectangle.stack", title: "Aucun titre dans ce filtre",
                                     detail: "Ta bibliothèque ne contient rien de ce type.", actionTitle: "Tout afficher") { filter = .all }
                            .padding(.top, 80)
                    } else {
                        grid
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .refreshable { await Task { await library.refresh() }.value }
        .background(Color.ink.ignoresSafeArea())
        .navigationTitle("Bibliothèque")
        .sectionTitleDisplay()
        .toolbar {
            if session.status == .loggedIn, !library.library.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Trier", selection: $order) {
                            ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: { Image(systemName: "arrow.up.arrow.down").foregroundStyle(Color.textPrimary) }
                        .accessibilityLabel("Trier : \(order.rawValue)")
                }
            }
        }
    }

    private var grid: some View {
        PosterGrid(metas: items.map { $0.asPreview() }, progress: { library.item(for: $0.id)?.progress }) { meta in
            Button { navigator.open(.detail(meta)) } label: { Label("Voir la fiche", systemImage: "info.circle") }
            Button(role: .destructive) {
                Task {
                    await library.setSaved(metaId: meta.id, type: meta.type ?? "movie", name: meta.name ?? "",
                                           poster: meta.poster, saved: false)
                }
            } label: { Label("Retirer de la bibliothèque", systemImage: "minus.circle") }
        }
    }

    private var items: [LibraryItem] {
        let kept = library.library.filter {
            switch filter {
            case .all: return true
            case .movies: return $0.type == "movie"
            case .series: return $0.type == "series"
            }
        }
        return order == .recent ? kept : kept.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
