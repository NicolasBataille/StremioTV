import SwiftUI

/// Enveloppe de navigation : onglets sur iPhone, barre latérale sur iPad.
///
/// On aiguille sur l'appareil, stable, et non sur la classe de largeur : elle
/// change en Split View, ce qui recréerait tout et perdrait l'état.
/// `NavigationSplitView` se replie seul quand la largeur manque.
///
/// Les modèles de l'accueil, de la recherche et des catalogues vivent **ici** :
/// changer de section ne relance aucune requête et garde la saisie.
struct MainShell: View {
    @State private var navigator = AppNavigator()
    @State private var home = HomeViewModel()
    @State private var hero = HeroModel()
    @State private var search = SearchViewModel()
    @State private var browse = BrowseModels()

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad { SidebarShell() } else { TabShell() }
        }
        .environment(navigator)
        .environment(home)
        .environment(hero)
        .environment(search)
        .environment(browse)
    }
}

private struct TabShell: View {
    @Environment(AppNavigator.self) private var navigator

    var body: some View {
        @Bindable var navigator = navigator
        TabView(selection: $navigator.section) {
            ForEach(AppSection.tabs) { section in
                SectionStack(section: section)
                    .tabItem { Label(section.rawValue, systemImage: section.icon) }
                    .tag(section)
            }
        }
        .tint(.textPrimary)
    }
}

private struct SidebarShell: View {
    @Environment(AppNavigator.self) private var navigator

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<AppSection?>(get: { navigator.section }, set: { if let value = $0 { navigator.show(value) } })) {
                rows([.home, .search])
                Section { rows([.movies, .series]) }
                Section { rows([.library, .downloads]) }
                Section { rows([.settings]) }
            }
            .listStyle(.sidebar)
            .tint(.clear)      // pas de cadre de focus : la ligne choisie est déjà éclairée
            .scrollContentBackground(.hidden)
            .background(Color.inkRaised.ignoresSafeArea())
            .navigationTitle("StremioTV")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 300)
        } detail: {
            // Une seule pile pour toutes les sections : la recréer à chaque changement
            // faisait perdre la première page ouverte ensuite.
            SectionStack(section: navigator.section)
        }
        .navigationSplitViewStyle(.balanced)
    }

    private func rows(_ sections: [AppSection]) -> some View {
        ForEach(sections) { section in
            Label {
                Text(section.rawValue)
            } icon: {
                Image(systemName: section.icon).foregroundStyle(Color.textPrimary)
            }
            .fontWeight(section == navigator.section ? .semibold : .regular)
            .foregroundStyle(Color.textPrimary)
            .tag(section)
            .listRowBackground(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(section == navigator.section ? Color.fillStrong : .clear)
            )
        }
    }
}

/// Une section et ses pages empilées.
private struct SectionStack: View {
    let section: AppSection
    @Environment(AppNavigator.self) private var navigator

    var body: some View {
        NavigationStack(path: navigator.path(section)) {
            section.screen
                .id(section)
                .navigationDestination(for: Route.self) { route in
                    Group {
                        switch route {
                        case .detail(let preview): DetailScreen(preview: preview)
                        case .catalog(let catalog): CatalogScreen(catalog: catalog)
                        case .browse(let type): BrowseScreen(type: type)
                        case .sources(let request): SourcesScreen(request: request)
                        }
                    }
                    .adaptiveMetrics()      // une page empilée n'hérite pas de la pile
                }
                .adaptiveMetrics()
        }
    }
}
