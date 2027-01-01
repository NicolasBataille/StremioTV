import SwiftUI

/// Fiche d'un titre. Une seule action principale, toujours à jour : lire,
/// reprendre, ou dire quand le titre sera disponible.
struct DetailScreen: View {
    let preview: MetaPreview

    @Environment(AddonRepository.self) private var repo
    @Environment(LibraryStore.self) private var library
    @Environment(SessionStore.self) private var session
    @Environment(PlaybackCenter.self) private var playback
    @Environment(LocalPlayer.self) private var localPlayer
    @Environment(DownloadStore.self) private var downloads
    @Environment(AppNavigator.self) private var navigator
    @Environment(\.metrics) private var metrics

    @State private var model = DetailViewModel()
    @State private var season: Int?
    @State private var showsTitle = false
    @State private var downloading: DownloadTarget?

    private var type: String { preview.type ?? "movie" }
    private var isSeries: Bool { type == "series" }
    private var detail: MetaDetail { model.meta ?? MetaDetail(from: preview) }
    private var name: String { detail.name ?? preview.name ?? "" }
    private var saved: LibraryItem? { library.item(for: preview.id) }
    private var isLoading: Bool { model.meta == nil }
    private var guide: SeriesGuide { SeriesGuide(videos: detail.videos ?? [], state: saved?.state) }

    var body: some View {
        let guide = guide
        GeometryReader { geometry in
            if metrics.isWide, geometry.size.width > geometry.size.height, geometry.size.width > 860 {
                wide(guide, geometry).onAppear { showsTitle = false }
            } else {
                narrow(guide, geometry)
            }
        }
        .background(Color.ink.ignoresSafeArea())
        .navigationTitle(showsTitle ? name : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(showsTitle ? .visible : .hidden, for: .navigationBar)
        .task { await model.loadMeta(preview: preview, addons: repo.addons) }
        .task { await library.ensureRead(preview.id) }
        .sheet(item: $downloading) { target in
            DownloadSheet(target: target) {
                navigator.open(.sources(.init(meta: target.meta, video: target.video, resumeMs: resume(target.video, self.guide))))
            }
        }
    }

    // MARK: - Mise en page étroite (iPhone, iPad debout)

    private func narrow(_ guide: SeriesGuide, _ geometry: GeometryProxy) -> some View {
        let insets = geometry.safeAreaInsets
        let full = geometry.size.width + insets.leading + insets.trailing
        let isLandscapePhone = geometry.size.width > geometry.size.height
        let height = isLandscapePhone ? (geometry.size.height + insets.top + insets.bottom) * 0.82
            : min(full * (metrics.isWide ? 0.72 : 1.12), (geometry.size.height + insets.top) * 0.62)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Backdrop(url: detail.backdropURL, side: max(full, height * 16 / 9))
                    .overlay { if isLandscapePhone || metrics.isWide { BackdropScrim() } else { PortraitScrim() } }
                    .frame(width: full, height: height)
                    .visualEffect { content, proxy in
                        let pull = max(0, proxy.frame(in: .scrollView).minY)
                        return content.scaleEffect(1 + pull / height, anchor: .bottom)
                    }
                    .overlay(alignment: .bottomLeading) {
                        title.padding(.leading, insets.leading + metrics.margin).padding(.trailing, metrics.margin)
                    }
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 150 } action: { value in
                        withAnimation(.easeOut(duration: 0.2)) { showsTitle = value }
                    }
                VStack(alignment: .leading, spacing: 20) {
                    actions(guide)
                    about
                }
                .frame(maxWidth: metrics.isWide ? 620 : 520, alignment: .leading)
                .padding(.top, 16)
                .padding(.leading, insets.leading + metrics.margin)
                .padding(.trailing, insets.trailing + metrics.margin)
                if isSeries {
                    episodesHeader(guide, leading: insets.leading + metrics.margin).padding(.top, 30).padding(.bottom, 16)
                    episodes(guide, leading: insets.leading + metrics.margin, trailing: insets.trailing + metrics.margin)
                }
            }
            .padding(.bottom, insets.bottom + 32)
        }
        .clearTopEdge(!showsTitle)
        .ignoresSafeArea()
    }

    // MARK: - Mise en page large (iPad couché)

    /// L'image tient tout l'écran ; le titre et l'action restent en place pendant
    /// que les épisodes défilent à droite.
    private func wide(_ guide: SeriesGuide, _ geometry: GeometryProxy) -> some View {
        let insets = geometry.safeAreaInsets
        let hasEpisodes = isSeries
        return HStack(alignment: .top, spacing: 40) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    Spacer(minLength: 0)
                    title
                    actions(guide)
                    about
                }
                .frame(width: hasEpisodes ? 400 : 500, alignment: .leading)
                .frame(minHeight: geometry.size.height - 48, alignment: .bottomLeading)
                .padding(.bottom, 48)
            }
            .frame(width: hasEpisodes ? 400 : 500)
            if hasEpisodes {
                VStack(alignment: .leading, spacing: 0) {
                episodesHeader(guide, leading: 0).padding(.top, 4)
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        episodes(guide, leading: 0, trailing: 0).padding(.top, 14).padding(.bottom, 40)
                    }
                    .clearTopEdge()
                    // Les épisodes s'effacent sous les saisons, qui restent en place.
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
                            Color.black
                        }
                        .ignoresSafeArea(edges: .bottom)
                    }
                    .onChange(of: model.meta?.id, initial: true) { _, loaded in
                        guard loaded != nil, let target = self.guide.target?.video, (target.episode ?? 0) > 3 else { return }
                        DispatchQueue.main.async { proxy.scrollTo(target.id, anchor: .center) }
                    }
                }
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, metrics.margin + 8)
        .background {
            ZStack {
                Backdrop(url: detail.backdropURL, side: geometry.size.width + insets.leading)
                BackdropScrim()
                // Les épisodes se lisent sur un fond calme, l'image reste devinée.
                if hasEpisodes { Color.ink.opacity(0.62) }
            }
            .ignoresSafeArea()
        }
    }

    // MARK: - Titre et informations

    private var title: some View {
        VStack(alignment: .leading, spacing: 12) {
            TitleLogo(name: name, url: detail.logoURL, maxWidth: metrics.isWide ? 400 : 290,
                      maxHeight: metrics.isWide ? 150 : 110, fontSize: metrics.isWide ? 46 : 32)
            if isLoading, detail.releaseInfo == nil {
                Skeleton(radius: 4).frame(width: 190, height: 14).frame(height: 20)
            } else {
                MetaLine(releaseInfo: detail.releaseInfo, runtime: detail.runtime, rating: detail.imdbRating,
                         genres: detail.genres, genreLimit: metrics.isWide ? 3 : 2)
                    .font(.subheadline)
                    .frame(minHeight: 20)
            }
        }
    }

    @ViewBuilder private var about: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let description = detail.description {
                ExpandableText(text: description, limit: 4)
            } else if isLoading {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach([1.0, 0.95, 0.6], id: \.self) { ratio in
                        Skeleton(radius: 4).frame(maxWidth: 340 * ratio).frame(height: 13)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                if let director = detail.director, !director.isEmpty { credit("Réalisation", director) }
                if let cast = detail.cast, !cast.isEmpty { credit("Avec", cast) }
            }
        }
    }

    private func credit(_ label: String, _ names: [String]) -> some View {
        (Text(label + "  ").foregroundStyle(Color.textTertiary)
            + Text(names.prefix(5).joined(separator: ", ")).foregroundStyle(Color.textSecondary))
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Où on en est

    /// Une ligne qui dit où on en est, ou ce qu'on attend.
    @ViewBuilder private func status(_ guide: SeriesGuide) -> some View {
        if let date = upcomingDate(guide) {
            HStack(spacing: 9) {
                Tag(text: "À venir", color: .dawn, size: 13, filled: true)
                Text(ReleaseLabel.availability(date)).font(.subheadline.weight(.semibold)).foregroundStyle(Color.textPrimary)
                if let countdown = ReleaseLabel.countdown(date) {
                    Text(countdown).font(.subheadline).foregroundStyle(Color.textSecondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        } else {
            if let item = saved, resumeMs(guide) > 0, item.progress > 0 {
                HStack(spacing: 12) {
                    ProgressLine(value: item.progress, height: 5)
                    Text(item.remainingLabel ?? "").foregroundStyle(Color.textSecondary).fixedSize()
                }
                .font(.footnote.weight(.medium))
            }
            if let next = guide.nextUpcoming, let date = next.releaseDate {
                Label("\(next.code ?? "Prochain épisode") · \(ReleaseLabel.date(date))", systemImage: "calendar")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.dawn)
            }
        }
    }

    // MARK: - Actions

    private func actions(_ guide: SeriesGuide) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            status(guide)
            playButton(guide)
            HStack(alignment: .top, spacing: 4) {
                if resumeMs(guide) > 0 {
                    Button { start(guide, resume: false) } label: { ActionLabel("Du début", systemImage: "arrow.counterclockwise") }
                }
                if canChooseSource(guide) {
                    NavigationLink(value: Route.sources(.init(meta: detail, video: guide.target?.video, resumeMs: resumeMs(guide)))) {
                        ActionLabel("Sources", systemImage: "list.bullet")
                    }
                }
                if session.status == .loggedIn { libraryButton }
                if canDownload(guide) { downloadButton(DownloadTarget(meta: detail, video: guide.target?.video)) }
            }
            .buttonStyle(RowButtonStyle())
        }
    }

    private func playButton(_ guide: SeriesGuide) -> some View {
        let waits = upcomingDate(guide) != nil
        return Button { start(guide, resume: true) } label: {
            Label(playLabel(guide), systemImage: waits ? "calendar" : "play.fill")
        }
        .buttonStyle(PillButtonStyle(role: waits || (isSeries && guide.target == nil) ? .plain : .play, fillsWidth: true))
        .disabled(isSeries && guide.target == nil && guide.nextUpcoming == nil)
        .accessibilityIdentifier("playButton")
    }

    private var libraryButton: some View {
        let isSaved = library.isSaved(preview.id)
        return Button {
            Task {
                await library.setSaved(metaId: preview.id, type: type, name: name,
                                       poster: detail.poster ?? preview.poster, saved: !isSaved)
            }
        } label: {
            ActionLabel(isSaved ? "Ajouté" : "Ajouter", systemImage: isSaved ? "checkmark" : "plus")
                .contentTransition(.symbolEffect(.replace))
        }
        .accessibilityLabel(isSaved ? "Retirer de la bibliothèque" : "Ajouter à la bibliothèque")
        .sensoryFeedback(.success, trigger: isSaved) { _, new in new }
    }

    @ViewBuilder private func downloadButton(_ target: DownloadTarget) -> some View {
        if let item = downloads.item(id: target.id) {
            Menu { DownloadMenuItems(item: item) } label: {
                ActionLabel(title: item.statusLabel) { DownloadGlyph(item: item) }
            }
        } else {
            Button { downloading = target } label: { ActionLabel("Télécharger", systemImage: "arrow.down.to.line") }
        }
    }

    private func playLabel(_ guide: SeriesGuide) -> String {
        if isSeries {
            guard let target = guide.target else {
                return isLoading ? "Chargement…" : (guide.videos.isEmpty ? "Épisodes indisponibles" : "Pas encore diffusée")
            }
            let code = target.video.code ?? "l’épisode"
            return target.resumeMs > 0 ? "Reprendre \(code)" : "Lire \(code)"
        }
        if detail.isUpcomingMovie() { return "Pas encore sorti" }
        return resumeMs(guide) > 0 ? "Reprendre" : "Lecture"
    }

    private func start(_ guide: SeriesGuide, resume: Bool) {
        // Série pas encore diffusée : le lecteur annonce la date du premier épisode.
        let video = isSeries ? guide.target?.video ?? guide.nextUpcoming : nil
        guard !isSeries || video != nil else { return }
        play(video, resumeMs: resume ? resumeMs(guide) : 0)
    }

    /// Un titre téléchargé se lit depuis l'appareil : rien à chercher, et ça
    /// marche sans réseau.
    private func play(_ video: MetaVideo?, resumeMs: UInt64) {
        if let item = downloads.item(metaId: preview.id, videoId: video?.id ?? preview.id), item.isPlayable {
            localPlayer.play(item, meta: detail, resumeMs: resumeMs)
        } else {
            playback.play(detail, video: video, resumeMs: resumeMs)
        }
    }

    /// Date à annoncer quand il n'y a **rien** à regarder pour l'instant.
    private func upcomingDate(_ guide: SeriesGuide) -> Date? {
        if isSeries { return guide.target == nil ? guide.nextUpcoming?.releaseDate : nil }
        return detail.isUpcomingMovie() ? detail.releaseDate : nil
    }

    private func canChooseSource(_ guide: SeriesGuide) -> Bool { isSeries ? guide.target != nil : true }
    private func canDownload(_ guide: SeriesGuide) -> Bool { isSeries ? guide.target != nil : !detail.isUpcomingMovie() }

    private func resumeMs(_ guide: SeriesGuide) -> UInt64 {
        if isSeries { return guide.target?.resumeMs ?? 0 }
        return saved?.resumeMs ?? 0
    }

    private func resume(_ video: MetaVideo?, _ guide: SeriesGuide) -> UInt64 {
        guard let video else { return resumeMs(guide) }
        guard let target = guide.target, target.video.id == video.id else { return 0 }
        return target.resumeMs
    }

    // MARK: - Épisodes

    @ViewBuilder private func episodesHeader(_ guide: SeriesGuide, leading: CGFloat) -> some View {
        if guide.seasons.count > 1 {
            SeasonBar(seasons: guide.seasons, current: season ?? guide.initialSeason, leading: leading) { season = $0 }
        } else if !guide.videos.isEmpty || isLoading {
            Text("Épisodes").font(.title3.weight(.bold)).foregroundStyle(Color.textPrimary).padding(.leading, leading)
        }
    }

    @ViewBuilder private func episodes(_ guide: SeriesGuide, leading: CGFloat, trailing: CGFloat) -> some View {
        if guide.videos.isEmpty {
            Group {
                if isLoading {
                    VStack(spacing: 20) { ForEach(0..<4, id: \.self) { _ in EpisodeSkeleton() } }
                } else if detail.videos == nil {
                    StageMessage(icon: "wifi.exclamationmark", title: "Épisodes introuvables",
                                 detail: "Tes add-ons n’ont pas répondu.", actionTitle: "Réessayer") {
                        Task { await model.loadMeta(preview: preview, addons: repo.addons) }
                    }
                } else {
                    Text("Aucun épisode annoncé pour l’instant.").font(.subheadline).foregroundStyle(Color.textSecondary)
                }
            }
            .padding(.leading, leading).padding(.trailing, trailing)
        } else {
            LazyVStack(alignment: .leading, spacing: 22) {
                ForEach(guide.episodes(in: season ?? guide.initialSeason)) { video in
                    episodeRow(video, guide).id(video.id)
                }
            }
            .padding(.leading, leading).padding(.trailing, trailing)
        }
    }

    private func episodeRow(_ video: MetaVideo, _ guide: SeriesGuide) -> some View {
        let state = guide.state(of: video)
        let item = downloads.item(metaId: preview.id, videoId: video.id)
        return EpisodeRow(video: video, state: state, fallback: detail.backdropURL, download: item,
                          isNext: guide.target?.video.id == video.id) {
            play(video, resumeMs: resume(video, guide))
        } menu: {
            Button { navigator.open(.sources(.init(meta: detail, video: video, resumeMs: resume(video, guide)))) } label: {
                Label("Choisir la source", systemImage: "list.bullet")
            }
            if let item {
                DownloadMenuItems(item: item)
            } else if !video.isUpcoming() {
                Button { downloading = DownloadTarget(meta: detail, video: video) } label: {
                    Label("Télécharger", systemImage: "arrow.down.to.line")
                }
            }
        }
    }
}
