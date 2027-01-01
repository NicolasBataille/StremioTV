import SwiftUI

/// Pages que l'on peut empiler depuis n'importe quel onglet.
enum Route: Hashable {
    case detail(MetaPreview)
    case catalog(HomeViewModel.CatalogSection)
    case sources(SourcesRequest)
}

/// Sections principales. Chaque onglet a sa pile de pages.
///
/// Règle de navigation : **Retour remonte toujours d'un seul niveau.** La barre
/// d'onglets disparaît dans les pages empilées : elle ne peut donc plus capter
/// le focus, ce qui faisait quitter l'app en appuyant sur Retour.
struct MainTabView: View {
    enum Section: Hashable { case home, movies, series, library, search, settings }

    @State private var selection: Section = .home
    /// Vrai quand la télécommande est dans la page, faux quand elle est sur le menu.
    @FocusState private var isInPage: Bool

    var body: some View {
        TabView(selection: $selection) {
            page { HomeView() }
                .tabItem { Text("Accueil") }.tag(Section.home)
            page { BrowseView(type: "movie") }
                .tabItem { Text("Films") }.tag(Section.movies)
            page { BrowseView(type: "series") }
                .tabItem { Text("Séries") }.tag(Section.series)
            page { LibraryView() }
                .tabItem { Text("Bibliothèque") }.tag(Section.library)
            page { SearchView() }
                .tabItem { Image(systemName: "magnifyingglass").accessibilityLabel("Recherche") }.tag(Section.search)
            page { SettingsView() }
                .tabItem { Image(systemName: "gearshape.fill").accessibilityLabel("Réglages") }.tag(Section.settings)
        }
        // Retour depuis une page remonte au menu (tvOS s'en charge) ; depuis le
        // menu d'un autre onglet, à l'accueil. Seul l'accueil fait quitter l'app.
        .onExitCommand(perform: selection == .home || isInPage ? nil : { selection = .home })
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            content()
                .navigationDestination(for: Route.self) { route in
                    Group {
                        switch route {
                        case .detail(let preview): DetailView(preview: preview)
                        case .catalog(let section): CatalogView(section: section)
                        case .sources(let request): SourcesView(request: request)
                        }
                    }
                    .toolbar(.hidden, for: .tabBar)
                }
        }
        .focused($isInPage)
    }
}
