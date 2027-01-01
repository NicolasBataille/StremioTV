import SwiftUI

/// Fiche d'un titre. Une seule action principale, toujours à jour : lire,
/// reprendre, ou dire quand le titre sera disponible.
struct DetailView: View {
    let preview: MetaPreview

    @Environment(AddonRepository.self) private var repo
    @Environment(LibraryStore.self) private var library
    @Environment(SessionStore.self) private var session
    @Environment(PlaybackCenter.self) private var playback
    @State private var model = DetailViewModel()
    @State private var season: Int?
    @State private var episodesInView = false
    @FocusState private var focus: Field?

    private enum Field: Hashable { case play, season(Int), episode(String) }

    private var type: String { preview.type ?? "movie" }
    private var isSeries: Bool { type == "series" }
    private var detail: MetaDetail { model.meta ?? MetaDetail(from: preview) }
    private var saved: LibraryItem? { library.item(for: preview.id) }
    private var guide: SeriesGuide { SeriesGuide(videos: detail.videos ?? [], state: saved?.state) }

    var body: some View {
        let guide = guide
        // Toute la fiche tient sur un écran : rien ne défile verticalement.
        VStack(alignment: .leading, spacing: 0) {
            header(guide)
                .frame(height: isSeries ? 590 : 1000, alignment: .bottomLeading)
                .padding(.horizontal, Stage.margin)
            if isSeries { episodes(guide) }
            Spacer(minLength: 0)
        }
        .frame(width: 1920, height: 1080, alignment: .topLeading)
        .ignoresSafeArea()
        .background { backdrop }
        .defaultFocus($focus, .play)
        .onPlayPauseCommand { start(guide, resume: true) }
        .onChange(of: focus) { _, field in
            guard let field else { return }
            withAnimation(.easeInOut(duration: 0.35)) { episodesInView = field != .play }
        }
        .task { await model.loadMeta(preview: preview, addons: repo.addons) }
        .task { await library.ensureRead(preview.id) }
    }

    private var backdrop: some View {
        ZStack {
            SpotlightBackdrop(url: detail.backdropURL)
            Color.ink.opacity(episodesInView ? 0.55 : 0).ignoresSafeArea()
        }
    }

    // MARK: - En-tête

    private func header(_ guide: SeriesGuide) -> some View {
        VStack(alignment: .leading, spacing: isSeries ? 20 : 24) {
            TitleLogo(name: detail.name ?? preview.name ?? "", url: detail.logoURL,
                      maxWidth: 720, maxHeight: isSeries ? 150 : 200, fontSize: isSeries ? 64 : 76)
            MetaLine(releaseInfo: detail.releaseInfo, runtime: detail.runtime,
                     rating: detail.imdbRating, genres: detail.genres, genreLimit: 3)
                .font(.system(size: 28))
            if let description = detail.description {
                Text(description)
                    .font(.system(size: isSeries ? 26 : 28))
                    .foregroundStyle(Color.textPrimary.opacity(0.86))
                    .lineSpacing(4)
                    .lineLimit(isSeries ? 3 : 5)
                    .frame(maxWidth: 980, alignment: .leading)
            }
            if !isSeries { credits }
            status(guide)
            actions(guide)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, isSeries ? 28 : 90)
        .focusSection()
    }

    @ViewBuilder private var credits: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let director = detail.director, !director.isEmpty { credit("Réalisation", director) }
            if let cast = detail.cast, !cast.isEmpty { credit("Avec", cast) }
        }
    }

    private func credit(_ label: String, _ names: [String]) -> some View {
        (Text(label + "  ").foregroundStyle(Color.textTertiary)
            + Text(names.prefix(4).joined(separator: ", ")).foregroundStyle(Color.textSecondary))
            .font(.system(size: 24))
            .lineLimit(1)
    }

    /// Une ligne qui dit où on en est, ou ce qu'on attend.
    @ViewBuilder private func status(_ guide: SeriesGuide) -> some View {
        if let date = upcomingDate(guide) {
            HStack(spacing: 16) {
                Tag(text: "À venir", color: .dawn, size: 24, filled: true)
                Text(ReleaseLabel.availability(date)).font(.system(size: 27, weight: .semibold))
                if let countdown = ReleaseLabel.countdown(date) {
                    Text(countdown).font(.system(size: 27)).foregroundStyle(Color.textSecondary)
                }
            }
            .foregroundStyle(Color.textPrimary)
        } else {
            HStack(spacing: 18) {
                if let item = saved, resumeMs(guide) > 0, item.progress > 0 {
                    ProgressLine(value: item.progress, height: 7).frame(width: 300)
                    Text(item.remainingLabel ?? "").foregroundStyle(Color.textSecondary)
                }
                if let next = guide.nextUpcoming, let date = next.releaseDate {
                    HStack(spacing: 10) {
                        Image(systemName: "calendar")
                        Text("\(next.code ?? "Prochain épisode") · \(ReleaseLabel.date(date))")
                    }
                    .foregroundStyle(Color.dawn)
                }
            }
            .font(.system(size: 26, weight: .medium))
        }
    }

    // MARK: - Actions

    private func actions(_ guide: SeriesGuide) -> some View {
        HStack(spacing: 22) {
            playButton(guide)
            if resumeMs(guide) > 0 {
                Button { start(guide, resume: false) } label: { Label("Depuis le début", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(PillButtonStyle())
            }
            if canChooseSource(guide) {
                NavigationLink(value: Route.sources(.init(meta: detail, video: guide.target?.video, resumeMs: resumeMs(guide)))) {
                    Label("Sources", systemImage: "list.bullet")
                }
                .buttonStyle(PillButtonStyle())
            }
            if session.status == .loggedIn { libraryButton }
        }
        .padding(.top, 6)
    }

    private func playButton(_ guide: SeriesGuide) -> some View {
        Button { start(guide, resume: true) } label: {
            Label(playLabel(guide), systemImage: isWaiting(guide) ? "calendar" : "play.fill")
                .contentTransition(.identity)
        }
        .buttonStyle(PillButtonStyle(role: .primary))
        .focused($focus, equals: .play)
        .accessibilityIdentifier("playButton")
    }

    private var libraryButton: some View {
        let isSaved = library.isSaved(preview.id)
        return Button {
            Task {
                await library.setSaved(metaId: preview.id, type: type, name: detail.name ?? preview.name ?? "",
                                       poster: detail.poster ?? preview.poster, saved: !isSaved)
            }
        } label: {
            Label(isSaved ? "Dans ta bibliothèque" : "Ajouter", systemImage: isSaved ? "checkmark" : "plus")
        }
        .buttonStyle(PillButtonStyle())
    }

    private func playLabel(_ guide: SeriesGuide) -> String {
        if isSeries {
            guard let target = guide.target else { return model.isLoadingMeta || model.meta == nil ? "Chargement…" : "Pas encore diffusée" }
            let code = target.video.code ?? "l’épisode"
            return target.resumeMs > 0 ? "Reprendre \(code)" : "Lire \(code)"
        }
        if detail.isUpcomingMovie() { return "Pas encore sorti" }
        return resumeMs(guide) > 0 ? "Reprendre" : "Lecture"
    }

    private func start(_ guide: SeriesGuide, resume: Bool) {
        if isSeries {
            // Série pas encore diffusée : le lecteur annonce la date du premier épisode.
            guard let video = guide.target?.video ?? guide.nextUpcoming else { return }
            playback.play(detail, video: video, resumeMs: resume ? resumeMs(guide) : 0)
        } else {
            playback.play(detail, resumeMs: resume ? resumeMs(guide) : 0)
        }
    }

    private func isWaiting(_ guide: SeriesGuide) -> Bool { upcomingDate(guide) != nil }

    /// Date à annoncer quand il n'y a **rien** à regarder pour l'instant.
    private func upcomingDate(_ guide: SeriesGuide) -> Date? {
        if isSeries { return guide.target == nil ? guide.nextUpcoming?.releaseDate : nil }
        return detail.isUpcomingMovie() ? detail.releaseDate : nil
    }

    private func canChooseSource(_ guide: SeriesGuide) -> Bool {
        isSeries ? guide.target != nil : true
    }

    private func resumeMs(_ guide: SeriesGuide) -> UInt64 {
        if isSeries { return guide.target?.resumeMs ?? 0 }
        guard let saved, saved.state.timeOffset > 0, saved.progress < SeriesGuide.creditsThreshold else { return 0 }
        return saved.state.timeOffset
    }

    // MARK: - Épisodes

    @ViewBuilder private func episodes(_ guide: SeriesGuide) -> some View {
        if guide.videos.isEmpty {
            if model.isLoadingMeta {
                HStack(spacing: 34) { ForEach(0..<5, id: \.self) { _ in TilePlaceholder(width: EpisodeTile.width, height: EpisodeTile.height) } }
                    .padding(.horizontal, Stage.margin)
            } else {
                Text("Aucun épisode annoncé pour l’instant.")
                    .font(.system(size: 27)).foregroundStyle(Color.textSecondary)
                    .padding(.horizontal, Stage.margin)
            }
        } else {
            let current = season ?? guide.initialSeason
            VStack(alignment: .leading, spacing: 8) {
                if guide.seasons.count > 1 { seasonBar(guide, current: current) }
                episodeRail(guide, season: current).id(current)
            }
        }
    }

    private func seasonBar(_ guide: SeriesGuide, current: Int) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(guide.seasons, id: \.self) { value in
                        Button(SeriesGuide.seasonLabel(value)) { season = value }
                            .buttonStyle(ChipButtonStyle(isSelected: value == current))
                            .focused($focus, equals: .season(value))
                            .id(value)
                    }
                }
                .padding(.vertical, 8)
            }
            .contentMargins(.horizontal, Stage.margin, for: .scrollContent)
            .scrollClipDisabled()
            .onAppear { proxy.scrollTo(current, anchor: .center) }
        }
        .focusSection()
    }

    private func episodeRail(_ guide: SeriesGuide, season: Int) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 34) {
                    ForEach(guide.episodes(in: season)) { video in
                        Button { playback.play(detail, video: video, resumeMs: resume(video, guide)) } label: {
                            EpisodeTile(video: video, state: guide.state(of: video), fallback: detail.backdropURL)
                        }
                        .buttonStyle(EpisodeTileStyle(video: video, state: guide.state(of: video)))
                        .focused($focus, equals: .episode(video.id))
                        .onPlayPauseCommand { playback.play(detail, video: video, resumeMs: resume(video, guide)) }
                        .id(video.id)
                        .contextMenu {
                            NavigationLink(value: Route.sources(.init(meta: detail, video: video, resumeMs: resume(video, guide)))) {
                                Label("Choisir la source", systemImage: "list.bullet")
                            }
                        }
                    }
                }
                .padding(.vertical, 24)
            }
            .contentMargins(.horizontal, Stage.margin, for: .scrollContent)
            .scrollClipDisabled()
            .onAppear {
                // La rangée s'ouvre sur l'épisode en cours, pas sur le premier.
                guard let target = guide.target?.video, target.season == season else { return }
                proxy.scrollTo(target.id, anchor: .leading)
            }
        }
        .focusSection()
    }

    private func resume(_ video: MetaVideo, _ guide: SeriesGuide) -> UInt64 {
        guard let target = guide.target, target.video.id == video.id else { return 0 }
        return target.resumeMs
    }
}

/// Image d'un épisode et son état : à venir, vu, en cours.
struct EpisodeTile: View {
    static let width: CGFloat = 400
    static let height: CGFloat = 225

    let video: MetaVideo
    let state: SeriesGuide.EpisodeState
    let fallback: URL?

    var body: some View {
        RemoteImage(url: Artwork.thumbnail(video), side: Self.width) {
            // Un épisode à venir n'a pas encore d'image : celle de la série, assombrie.
            RemoteImage(url: fallback, side: Self.width) { Color.inkRaised }
                .overlay(Color.ink.opacity(0.45))
        }
        .frame(width: Self.width, height: Self.height)
        .clipped()
        .overlay { if isUpcoming { Color.ink.opacity(0.45) } }
        .overlay(alignment: .topLeading) { badge.padding(14) }
        .overlay(alignment: .bottom) {
            if case .inProgress(let value) = state { ProgressLine(value: value).padding(14) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var isUpcoming: Bool { if case .upcoming = state { return true } else { return false } }

    @ViewBuilder private var badge: some View {
        switch state {
        case .upcoming: Tag(text: "À venir", color: .dawn, size: 21, filled: true)
        case .watched: Tag(text: "Vu", size: 21).background(Color.ink.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
        default: EmptyView()
        }
    }

    private var accessibilityLabel: String {
        switch state {
        case .upcoming(let date): return "\(video.displayTitle), à venir, \(ReleaseLabel.availability(date))"
        case .watched: return "\(video.displayTitle), vu"
        default: return video.displayTitle
        }
    }
}

/// Vignette d'épisode avec son texte, qui s'éclaire quand on la vise.
private struct EpisodeTileStyle: ButtonStyle {
    let video: MetaVideo
    let state: SeriesGuide.EpisodeState

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            TileButtonStyle(scale: 1.05).makeBody(configuration: configuration)
            Caption(video: video, state: state)
        }
        .frame(width: EpisodeTile.width)
    }

    private struct Caption: View {
        let video: MetaVideo
        let state: SeriesGuide.EpisodeState
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    if let episode = video.episode {
                        Text("\(episode)").font(.numeral(34)).foregroundStyle(isFocused ? Color.textPrimary : Color.textTertiary)
                    }
                    Text(video.cleanTitle)
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(isFocused ? Color.textPrimary : Color.textSecondary)
                        .lineLimit(1)
                }
                line
            }
            .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
            .animation(.easeOut(duration: 0.18), value: isFocused)
            .accessibilityHidden(true)
        }

        @ViewBuilder private var line: some View {
            if case .upcoming(let date) = state {
                Text([ReleaseLabel.date(date), ReleaseLabel.countdown(date)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Color.dawn)
                    .lineLimit(1)
            } else if let overview = video.overview {
                Text(overview)
                    .font(.system(size: 21))
                    .foregroundStyle(isFocused ? Color.textSecondary : Color.textTertiary)
                    .lineLimit(2)
            } else if let date = video.releaseDate {
                Text(ReleaseLabel.past(date)).font(.system(size: 21)).foregroundStyle(Color.textTertiary)
            }
        }
    }
}
