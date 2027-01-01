import SwiftUI
import Observation

/// Pages que l'on peut empiler depuis n'importe quelle section.
enum Route: Hashable {
    case detail(MetaPreview)
    case catalog(HomeViewModel.CatalogSection)
    case browse(String)          // « movie » ou « series »
    case sources(SourcesRequest)
}

/// Sections principales. Films et Séries ne sont proposées comme sections que
/// dans la barre latérale de l'iPad ; sur iPhone, l'accueil y mène.
enum AppSection: String, Hashable, CaseIterable, Identifiable {
    case home = "Accueil"
    case search = "Recherche"
    case movies = "Films"
    case series = "Séries"
    case library = "Bibliothèque"
    case downloads = "Téléchargements"
    case settings = "Réglages"

    static let tabs: [AppSection] = [.home, .search, .library, .downloads, .settings]

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .movies: return "film"
        case .series: return "tv"
        case .library: return "rectangle.stack"
        case .downloads: return "arrow.down.circle"
        case .settings: return "gearshape"
        }
    }

    @MainActor @ViewBuilder var screen: some View {
        switch self {
        case .home: HomeScreen()
        case .search: SearchScreen()
        case .movies: BrowseScreen(type: "movie")
        case .series: BrowseScreen(type: "series")
        case .library: LibraryScreen()
        case .downloads: DownloadsScreen()
        case .settings: SettingsScreen()
        }
    }
}

/// Où l'on est : section affichée et pages empilées dans chacune. Tenu ici et
/// non dans les écrans, car la barre latérale de l'iPad recrée l'écran affiché
/// à chaque changement de section.
@Observable
@MainActor
final class AppNavigator {
    var section: AppSection = .home
    private var paths: [AppSection: [Route]] = [:]

    func path(_ section: AppSection) -> Binding<[Route]> {
        Binding(get: { self.paths[section] ?? [] }, set: { self.paths[section] = $0 })
    }

    /// Ouvre une section à sa première page, sans rejouer de transition.
    func show(_ section: AppSection) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            paths[section] = []
            self.section = section
        }
    }

    /// Changement de compte : on repart de l'accueil.
    func reset() {
        section = .home
        paths = [:]
    }

    func open(_ route: Route) { paths[section, default: []].append(route) }
}
