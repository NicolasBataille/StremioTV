import SwiftUI

/// Accueil. Le titre visé occupe tout l'écran ; les rangées défilent dessous.
struct HomeView: View {
    @Environment(AddonRepository.self) private var repo
    @Environment(LibraryStore.self) private var library
    @Environment(SessionStore.self) private var session
    @Environment(PlaybackCenter.self) private var playback

    @State private var model = HomeViewModel()
    @State private var spotlight = SpotlightModel()
    @State private var resuming: String?
    @State private var hasLanded = false
    @FocusState private var focus: String?

    private static let infoHeight: CGFloat = 462

    var body: some View {
        ZStack(alignment: .top) {
            SpotlightBackdrop(url: spotlight.detail?.backdropURL ?? spotlight.item?.meta.backdropURL)
            if let error = model.errorMessage, model.sections.isEmpty, !model.isLoading {
                StageMessage(icon: "wifi.exclamationmark", title: "Impossible de charger les catalogues",
                             detail: error, actionTitle: "Réessayer") {
                    Task { await model.load(addons: repo.addons, force: true) }
                }
                .padding(.top, 360)
            } else {
                rows
                info
            }
        }
        .ignoresSafeArea()
        .task(id: repo.addons.map(\.id)) { await model.load(addons: repo.addons) }
        .task(id: followedSeries.map(\.id)) { await model.loadUpcoming(series: followedSeries) }
        .task(id: awaitingNextEpisode) { await model.loadNextEpisodes(awaitingNextEpisode) }
        .onChange(of: focus) { _, key in
            if let key, let item = item(for: key) { spotlight.show(item, addons: repo.addons) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
            // Remontée au menu : les rangées reviennent en haut, l'image aussi.
            guard note.reachedTabBar, let firstItem else { return }
            spotlight.show(firstItem, addons: repo.addons, after: .milliseconds(400))
        }
        .onChange(of: firstItem?.key, initial: true) { _, _ in
            // Avant tout déplacement, l'écran montre déjà le premier titre.
            guard focus == nil, let firstItem else { return }
            spotlight.show(firstItem, addons: repo.addons)
            // Première arrivée : la télécommande est sur ce titre, pas sur le menu.
            if !hasLanded { hasLanded = true; focus = firstItem.key }
        }
    }

    private var info: some View {
        ZStack(alignment: .bottomLeading) {
            // Relu à chaque affichage : la position a pu changer pendant la lecture.
            if let shown = spotlight.item { SpotlightInfo(item: item(for: shown.key) ?? shown, detail: spotlight.detail) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.infoHeight, alignment: .bottomLeading)
        .padding(.horizontal, Stage.margin)
        .allowsHitTesting(false)
    }

    // MARK: - Rangées

    private var rows: some View {
        ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                if !resumeItems.isEmpty {
                    Shelf(title: "Reprendre") {
                        ForEach(resumeItems) { item in resumeTile(item) }
                    }
                    .id("resume")
                } else if isAwaitingLibrary {
                    Shelf(title: "Reprendre") {
                        ForEach(0..<5, id: \.self) { _ in TilePlaceholder(width: Stage.wideWidth, height: Stage.wideHeight) }
                    }
                }
                if !model.upcoming.isEmpty {
                    Shelf(title: "Bientôt dans tes séries") {
                        ForEach(model.upcoming) { episode in
                            NavigationLink(value: Route.detail(episode.meta)) { UpcomingTile(episode: episode) }
                                .buttonStyle(TileButtonStyle())
                                .focused($focus, equals: "upcoming|\(episode.id)")
                        }
                    }
                    .id("upcoming")
                }
                ForEach(model.sections) { section in
                    Shelf(title: section.title, source: section.addonName) { posters(section) }
                        .id(section.id)
                }
            }
            .padding(.bottom, 420)
        }
        .contentMargins(.top, Self.infoHeight + 34, for: .scrollContent)
        // La rangée visée se cale toujours au même endroit, sous le titre.
        .onChange(of: focus.map(row(of:))) { _, row in
            guard let row else { return }
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(row, anchor: .top) }
        }
        }
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                Color.clear.frame(height: Self.infoHeight - 6)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 34)
                Color.black
            }
            .ignoresSafeArea()
        }
        .focusSection()
    }

    private func resumeTile(_ item: LibraryItem) -> some View {
        Button { resume(item) } label: {
            ResumeTile(item: item)
                .overlay { if resuming == item.id { Color.ink.opacity(0.55).overlay(ProgressView()) } }
        }
        .buttonStyle(TileButtonStyle())
        .focused($focus, equals: "resume|\(item.id)")
        .onPlayPauseCommand { resume(item) }
        .contextMenu {
            NavigationLink(value: Route.detail(item.asPreview())) { Label("Voir la fiche", systemImage: "info.circle") }
            Button(role: .destructive) {
                Task { await library.removeFromContinueWatching(item.id) }
            } label: { Label("Retirer de « Reprendre »", systemImage: "xmark.circle") }
        }
    }

    private func resume(_ item: LibraryItem) {
        guard resuming == nil else { return }
        resuming = item.id
        Task { await playback.resume(item); resuming = nil }
    }

    @ViewBuilder private func posters(_ section: HomeViewModel.CatalogSection) -> some View {
        if section.isLoading {
            ForEach(0..<8, id: \.self) { _ in TilePlaceholder() }
        } else {
            ForEach(section.metas) { meta in
                NavigationLink(value: Route.detail(meta)) { PosterTile(meta: meta) }
                    .buttonStyle(TileButtonStyle())
                    .focused($focus, equals: "\(section.id)|\(meta.id)")
            }
            NavigationLink(value: Route.catalog(section)) { SeeAllTile() }
                .buttonStyle(TileButtonStyle())
                .focused($focus, equals: "\(section.id)|tout")
        }
    }

    // MARK: - Données

    private var isAwaitingLibrary: Bool {
        session.status == .loggedIn && (!library.hasLoaded || isAwaitingEpisodes)
    }

    /// Un épisode arrêté au générique : il faut connaître le suivant avant de
    /// poser la télécommande, sinon la rangée changerait sous elle.
    private var isAwaitingEpisodes: Bool { !hasLanded && !awaitingNextEpisode.isEmpty }
    private var awaitingNextEpisode: [String] { model.awaitingNextEpisode(library.continueWatching) }

    private var resumeItems: [LibraryItem] {
        isAwaitingLibrary ? [] : model.resumable(library.continueWatching)
    }

    private var followedSeries: [LibraryItem] {
        var seen = Set<String>()
        return (library.continueWatching + library.library).filter { $0.type == "series" && seen.insert($0.id).inserted }
    }

    private var firstItem: SpotlightItem? {
        if let first = resumeItems.first {
            return SpotlightItem(key: "resume|\(first.id)", meta: first.asPreview(), resume: first)
        }
        // Ni la bibliothèque ni la première rangée ne doivent encore arriver :
        // sinon le focus se poserait plus bas, puis tout se décalerait.
        guard !isAwaitingLibrary, let section = model.sections.first, let meta = section.metas.first else { return nil }
        return SpotlightItem(key: "\(section.id)|\(meta.id)", meta: meta)
    }

    /// Rangée d'un élément visé. L'identifiant d'une rangée peut contenir « | »,
    /// celui d'un titre jamais.
    private func row(of key: String) -> String {
        key.lastIndex(of: "|").map { String(key[..<$0]) } ?? key
    }

    private func item(for key: String) -> SpotlightItem? {
        if key.hasPrefix("resume|") {
            return resumeItems.first { "resume|\($0.id)" == key }
                .map { SpotlightItem(key: key, meta: $0.asPreview(), resume: $0) }
        }
        if key.hasPrefix("upcoming|") {
            return model.upcoming.first { "upcoming|\($0.id)" == key }
                .map { SpotlightItem(key: key, meta: $0.meta, upcoming: $0) }
        }
        for section in model.sections where key.hasPrefix("\(section.id)|") {
            if let meta = section.metas.first(where: { "\(section.id)|\($0.id)" == key }) {
                return SpotlightItem(key: key, meta: meta)
            }
        }
        return nil
    }
}

private extension Notification {
    /// Vrai si le focus vient d'arriver sur la barre d'onglets (et pas sur un
    /// menu contextuel ou une autre page, qui le retirent aussi des rangées).
    @MainActor var reachedTabBar: Bool {
        let context = userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
        var view = context?.nextFocusedView
        while let current = view {
            if current is UITabBar || String(describing: type(of: current)).contains("TabBar") { return true }
            view = current.superview
        }
        return false
    }
}

/// Rangée horizontale titrée.
struct Shelf<Content: View>: View {
    let title: String
    var source: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(title).font(.system(size: 31, weight: .bold)).foregroundStyle(Color.textPrimary)
                if let source {
                    Text(source).font(.system(size: 21, weight: .medium)).foregroundStyle(Color.textTertiary)
                }
            }
            .padding(.horizontal, Stage.margin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 34) { content() }
                    .padding(.vertical, 26)
            }
            .contentMargins(.horizontal, Stage.margin, for: .scrollContent)
            .scrollClipDisabled()
        }
        .focusSection()
    }
}
