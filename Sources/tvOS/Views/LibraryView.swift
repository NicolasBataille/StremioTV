import SwiftUI

/// Bibliothèque du compte, filtrable et triable.
struct LibraryView: View {
    private enum Filter: String, CaseIterable { case all = "Tout", movies = "Films", series = "Séries" }
    private enum Order: String, CaseIterable { case recent = "Récents", title = "A – Z" }

    @Environment(LibraryStore.self) private var library
    @Environment(SessionStore.self) private var session
    @State private var filter: Filter = .all
    @State private var order: Order = .recent

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 32) {
                if session.status != .loggedIn {
                    StageMessage(icon: "person.crop.circle", title: "Ta bibliothèque t’attend",
                                 detail: "Connecte ton compte Stremio pour retrouver tes titres et reprendre où tu en étais.",
                                 actionTitle: "Se connecter") { session.requestLogin() }
                        .padding(.top, 200)
                } else if library.library.isEmpty {
                    StageMessage(icon: "rectangle.stack.badge.plus", title: "Rien ici pour l’instant",
                                 detail: "Depuis une fiche, choisis « Ajouter » pour garder un film ou une série sous la main.",
                                 actionTitle: "Actualiser") { Task { await library.refresh() } }
                        .padding(.top, 200)
                } else {
                    bar
                    PosterGrid(metas: items.map { $0.asPreview() },
                               progress: { meta in library.item(for: meta.id)?.progress })
                }
            }
            .padding(.horizontal, Stage.margin)
            .padding(.top, 170)
            .padding(.bottom, 60)
        }
        .ignoresSafeArea()
    }

    private var bar: some View {
        HStack(spacing: 10) {
            ForEach(Filter.allCases, id: \.self) { value in
                Button(value.rawValue) { filter = value }
                    .buttonStyle(ChipButtonStyle(isSelected: filter == value))
            }
            Spacer()
            ForEach(Order.allCases, id: \.self) { value in
                Button(value.rawValue) { order = value }
                    .buttonStyle(ChipButtonStyle(isSelected: order == value))
            }
        }
        .focusSection()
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
