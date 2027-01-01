import SwiftUI

/// Accueil : un titre en lumière, puis ce que l'on regarde, ce qui arrive, et
/// les catalogues.
struct HomeScreen: View {
    @Environment(SessionStore.self) private var session
    @Environment(AddonRepository.self) private var repo
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackCenter.self) private var playback
    @Environment(DownloadStore.self) private var downloads
    @Environment(AppNavigator.self) private var navigator
    @Environment(HomeViewModel.self) private var model
    @Environment(HeroModel.self) private var hero
    @Environment(\.metrics) private var metrics

    @State private var busyId: String?
    @State private var isRefreshing = false
    @State private var isScrolled = false
    @State private var hasShownHero = false

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let full = CGSize(width: geometry.size.width + insets.leading + insets.trailing,
                              height: geometry.size.height + insets.top + insets.bottom)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: metrics.shelfSpacing) {
                    if hasFailed {
                        failure.frame(height: full.height * 0.8)
                    } else {
                        heroView(full, leading: insets.leading + metrics.margin)
                            .overlay(alignment: .topTrailing) {
                                if isPhone { browseLinks(top: insets.top).padding(.trailing, insets.trailing) }
                            }
                            .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 70 + insets.top } action: { isScrolled = $0 }
                        shelves(leading: insets.leading + metrics.margin)
                    }
                }
                .padding(.bottom, insets.bottom + 28)
            }
            .clearTopEdge()
            .ignoresSafeArea()
            .refreshable { await refresh() }
            .overlay(alignment: .top) {
                // L'image monte jusqu'en haut : l'indicateur du système passerait dessous.
                if isRefreshing {
                    ProgressView().tint(.white).padding(12).background(.ultraThinMaterial, in: Circle())
                        .padding(.top, 4).transition(.opacity)
                }
            }
        }
        .background(Color.ink.ignoresSafeArea())
        .overlay(alignment: .top) { statusVeil }
        // Barre masquée sur iPhone ; sur iPad elle porte le bouton du menu latéral.
        .toolbar(isPhone ? .hidden : .visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task(id: repo.addons.map(\.id)) { await model.load(addons: repo.addons) }
        .task(id: followedSeries.map(\.id)) { await model.loadUpcoming(series: followedSeries) }
        .task(id: awaitingNextEpisode) { await model.loadNextEpisodes(awaitingNextEpisode) }
        .onChange(of: heroItems.isEmpty, initial: true) { _, isEmpty in if !isEmpty { hasShownHero = true } }
    }

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    /// Une fois l'image partie, l'heure et la batterie restent lisibles.
    private var statusVeil: some View {
        LinearGradient(stops: [.init(color: .ink, location: 0), .init(color: .ink.opacity(0.9), location: 0.6), .init(color: .ink.opacity(0), location: 1)],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: 20)
            .background(alignment: .bottom) { Color.ink.frame(height: 100).offset(y: -20) }
            .opacity(isScrolled && isPhone ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: isScrolled)
            .allowsHitTesting(false)
    }

    /// Films et Séries, en haut de l'image : sur iPad, le menu latéral y mène.
    private func browseLinks(top: CGFloat) -> some View {
        HStack(spacing: 8) {
            browseLink("Films", "movie")
            browseLink("Séries", "series")
        }
        .padding(.top, top + 4)
        .padding(.trailing, metrics.margin)
    }

    private func browseLink(_ title: String, _ type: String) -> some View {
        NavigationLink(value: Route.browse(type)) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 16).frame(height: 36)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(TileButtonStyle())
    }

    // MARK: - Titre en lumière

    @ViewBuilder private func heroView(_ full: CGSize, leading: CGFloat) -> some View {
        let height = metrics.isWide
            ? min(full.height * 0.68, full.width * 0.62)
            : (full.width > full.height ? full.height * 0.84 : min(full.height * 0.68, full.width * 1.5))
        let size = CGSize(width: full.width, height: max(320, height))
        Group {
            if heroItems.isEmpty {
                HeroSkeleton(leading: leading).frame(width: size.width, height: size.height)
            } else {
                HeroPager(items: heroItems, size: size, leading: leading, busyId: busyId, onPlay: play)
            }
        }
        // Tirée vers le bas, l'image s'étire au lieu de découvrir du noir.
        .visualEffect { content, proxy in
            let pull = max(0, proxy.frame(in: .scrollView(axis: .vertical)).minY)
            return content.scaleEffect(1 + pull / size.height, anchor: .bottom)
        }
    }

    private var heroItems: [HeroItem] {
        // Le premier titre ne doit pas changer sous les yeux quand le compte répond.
        guard !isAwaitingLibrary else { return [] }
        var items = resumeItems.prefix(1).map { HeroItem(meta: $0.asPreview(), resume: $0) }
        let first = model.sections.first { !$0.metas.isEmpty }?.metas ?? []
        items += first.filter { meta in !items.contains { $0.meta.id == meta.id } }.prefix(5).map { HeroItem(meta: $0) }
        return items
    }

    private func play(_ item: HeroItem) {
        if let resume = item.resume {
            self.resume(resume)
        } else {
            playback.play(hero.details[item.meta.id] ?? MetaDetail(from: item.meta))
        }
    }

    private func resume(_ item: LibraryItem) {
        guard busyId == nil else { return }
        busyId = item.id
        Task { await playback.resume(item); busyId = nil }
    }

    // MARK: - Rangées

    @ViewBuilder private func shelves(leading: CGFloat) -> some View {
        if !resumeItems.isEmpty {
            Shelf(title: "Reprendre", leading: leading) {
                ForEach(resumeItems) { item in resumeTile(item) }
            }
        }
        if !model.upcoming.isEmpty {
            Shelf(title: "Bientôt dans tes séries", leading: leading) {
                ForEach(model.upcoming) { episode in
                    NavigationLink(value: Route.detail(episode.meta)) { UpcomingTile(episode: episode) }
                        .buttonStyle(TileButtonStyle())
                }
            }
        }
        if model.sections.isEmpty, let error = model.errorMessage, !model.isLoading {
            StageMessage(icon: "wifi.exclamationmark", title: "Impossible de charger les catalogues", detail: error,
                         actionTitle: "Réessayer") { Task { await model.load(addons: repo.addons, force: true) } }
        } else if model.sections.isEmpty {
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 14) {
                    Skeleton(radius: 5).frame(width: 170, height: 20).padding(.leading, leading)
                    posterSkeletons(leading: leading)
                }
            }
        }
        ForEach(model.sections) { section in
            Shelf(title: section.title, source: section.addonName, link: .catalog(section), leading: leading) {
                if section.isLoading {
                    ForEach(0..<9, id: \.self) { _ in
                        Skeleton().frame(width: metrics.posterWidth, height: metrics.posterHeight)
                    }
                } else {
                    ForEach(section.metas) { meta in
                        NavigationLink(value: Route.detail(meta)) { PosterTile(meta: meta).frame(width: metrics.posterWidth) }
                            .buttonStyle(TileButtonStyle())
                    }
                }
            }
            .frame(minHeight: metrics.posterHeight + 36, alignment: .top)
        }
    }

    private func posterSkeletons(leading: CGFloat) -> some View {
        HStack(spacing: metrics.gap) {
            ForEach(0..<10, id: \.self) { _ in Skeleton().frame(width: metrics.posterWidth, height: metrics.posterHeight) }
        }
        .padding(.leading, leading)
        .frame(width: 0, alignment: .leading)
    }

    private func resumeTile(_ item: LibraryItem) -> some View {
        Button { resume(item) } label: {
            ResumeTile(item: item)
                .overlay {
                    if busyId == item.id {
                        RoundedRectangle(cornerRadius: Metrics.radius + 2).fill(Color.ink.opacity(0.6)).overlay(ProgressView().tint(.white))
                    }
                }
        }
        .buttonStyle(TileButtonStyle())
        .contextMenu {
            Button { navigator.open(.detail(item.asPreview())) } label: { Label("Voir la fiche", systemImage: "info.circle") }
            Button(role: .destructive) {
                Task { await library.removeFromContinueWatching(item.id) }
            } label: { Label("Retirer de la liste", systemImage: "xmark.circle") }
        }
        .accessibilityHint("Reprend la lecture")
    }

    // MARK: - Données

    private var hasFailed: Bool { model.errorMessage != nil && model.sections.isEmpty && !model.isLoading && resumeItems.isEmpty }

    /// Compte pas encore lu, ou épisode arrêté au générique dont on cherche la
    /// suite : on attend, une seule fois, plutôt que de changer de titre après coup.
    private var isAwaitingLibrary: Bool {
        session.status == .loggedIn && (!library.hasLoaded || (!hasShownHero && !awaitingNextEpisode.isEmpty))
    }
    private var awaitingNextEpisode: [String] { model.awaitingNextEpisode(library.continueWatching) }

    /// « Reprendre » : un épisode fini laisse la place au suivant.
    private var resumeItems: [LibraryItem] { isAwaitingLibrary ? [] : model.resumable(library.continueWatching) }

    private var failure: some View {
        VStack(spacing: 16) {
            Spacer()
            StageMessage(icon: "wifi.exclamationmark", title: "Impossible de charger les catalogues",
                         detail: model.errorMessage ?? "", actionTitle: "Réessayer") {
                Task { await model.load(addons: repo.addons, force: true) }
            }
            if downloads.items.contains(where: \.isPlayable) {
                Button("Voir mes téléchargements") { navigator.show(.downloads) }.buttonStyle(PillButtonStyle())
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func refresh() async {
        withAnimation { isRefreshing = true }
        // Le geste se termine avant la réponse du réseau : on ne dépend pas de lui.
        await Task {
            async let catalogs: Void = model.load(addons: repo.addons, force: true)
            async let account: Void = library.refresh()
            _ = await (catalogs, account)
        }.value
        withAnimation { isRefreshing = false }
    }

    private var followedSeries: [LibraryItem] {
        var seen = Set<String>()
        return (library.continueWatching + library.library).filter { $0.type == "series" && seen.insert($0.id).inserted }
    }
}

private struct HeroSkeleton: View {
    let leading: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Skeleton().frame(width: 230, height: 70)
            Skeleton(radius: 5).frame(width: 190, height: 15)
            Skeleton(radius: 25).frame(width: 260, height: 50).padding(.top, 8)
        }
        .padding(.leading, leading)
        .padding(.bottom, 34)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
