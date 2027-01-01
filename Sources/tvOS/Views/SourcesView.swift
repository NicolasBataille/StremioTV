import SwiftUI

/// Ce que l'on veut lire, pour l'écran de choix de la source.
struct SourcesRequest: Hashable {
    let meta: MetaDetail
    let video: MetaVideo?
    let resumeMs: UInt64

    static func == (a: Self, b: Self) -> Bool { a.meta.id == b.meta.id && a.video?.id == b.video?.id }
    func hash(into hasher: inout Hasher) { hasher.combine(meta.id); hasher.combine(video?.id) }
}

/// Choix manuel de la source. Les filtres, à gauche, sont toujours là : même
/// pendant la recherche, le focus a une place et Retour revient à la fiche.
struct SourcesView: View {
    let request: SourcesRequest

    @Environment(AddonRepository.self) private var repo
    @Environment(PlaybackCenter.self) private var playback
    @State private var model = DetailViewModel()
    @State private var filter: StreamInfo.Resolution?

    private var meta: MetaDetail { request.meta }
    private var videoId: String { request.video?.id ?? meta.id }
    private var upcomingDate: Date? {
        let date = request.video != nil ? request.video?.releaseDate : meta.releaseDate
        return date.flatMap { $0 > Date() ? $0 : nil }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 70) {
            sidebar.frame(width: 420, alignment: .leading)
            results.frame(maxWidth: .infinity)
        }
        .padding(.horizontal, Stage.margin)
        .ignoresSafeArea()
        .background {
            ZStack {
                SpotlightBackdrop(url: meta.backdropURL)
                Color.ink.opacity(0.72).ignoresSafeArea()
            }
        }
        .task {
            let preferences = PlaybackPreferences()
            await model.loadStreams(
                type: meta.type ?? "movie", id: videoId, addons: repo.addons,
                ranking: StreamRanking(quality: preferences.quality, audioLanguage: preferences.audioLanguage,
                                       bingeGroup: preferences.sourceFamily(for: meta.id))
            )
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 30) {
            TitleLogo(name: meta.name ?? "", url: meta.logoURL, maxWidth: 400, maxHeight: 130, fontSize: 44)
            if let video = request.video {
                VStack(alignment: .leading, spacing: 4) {
                    Text(video.code ?? "").foregroundStyle(Color.textTertiary)
                    Text(video.cleanTitle).foregroundStyle(Color.textPrimary).lineLimit(2)
                }
                .font(.system(size: 26, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 8) {
                chip("Toutes", nil, count: model.streams.count)
                ForEach(resolutions, id: \.self) { value in
                    chip(value.label, value, count: model.streams.filter { $0.info.resolution == value }.count)
                }
            }
            .focusSection()
        }
        .padding(.top, 110)
    }

    private func chip(_ label: String, _ value: StreamInfo.Resolution?, count: Int) -> some View {
        Button { filter = value } label: {
            HStack {
                Text(label)
                Spacer()
                if count > 0 { Text("\(count)").monospacedDigit().opacity(0.6) }
            }
            .frame(width: 250)
        }
        .buttonStyle(ChipButtonStyle(isSelected: filter == value))
    }

    private var resolutions: [StreamInfo.Resolution] {
        let present = Set(model.streams.map(\.info.resolution))
        return StreamInfo.Resolution.allCases.reversed().filter(present.contains)
    }

    private var results: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 16) {
                if model.streams.isEmpty {
                    emptyState.padding(.top, 180)
                } else {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
                        Button { playback.play(meta, video: request.video, resumeMs: request.resumeMs, stream: item.stream) } label: {
                            SourceRow(item: item, isRecommended: index == 0 && filter == nil)
                        }
                        .buttonStyle(RowButtonStyle())
                    }
                    if model.isLoadingStreams {
                        ProgressView().frame(maxWidth: .infinity).padding(24)
                    } else if model.unplayableCount > 0 {
                        Text("\(model.unplayableCount) torrent\(model.unplayableCount > 1 ? "s masqués" : " masqué") : il faut un service debrid pour les lire ici.")
                            .font(.system(size: 22)).foregroundStyle(Color.textTertiary).padding(.top, 10)
                    }
                }
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 110)
        }
        .focusSection()
    }

    private var visible: [RankedStream] {
        filter.map { value in model.streams.filter { $0.info.resolution == value } } ?? model.streams
    }

    @ViewBuilder private var emptyState: some View {
        if model.isLoadingStreams {
            VStack(spacing: 24) {
                ProgressView()
                Text("Recherche des sources…").font(.system(size: 28)).foregroundStyle(Color.textSecondary)
            }
            .frame(maxWidth: .infinity)
        } else if let upcomingDate {
            StageMessage(icon: "calendar", title: "À venir", detail: ReleaseLabel.availability(upcomingDate) + ".")
        } else {
            let failure: PlaybackSession.Failure = !StreamResolver(addons: repo.addons).hasStreamProvider
                ? .noProvider : (model.unplayableCount > 0 ? .onlyTorrents : .noSource)
            StageMessage(icon: "magnifyingglass", title: failure.title, detail: failure.message)
        }
    }
}

/// Une source : qualité d'abord, puis langue et taille ; le nom brut en dernier.
struct SourceRow: View {
    let item: RankedStream
    var isRecommended = false
    var isCurrent = false
    var compact = false
    @Environment(\.rowIsFocused) private var isFocused

    private var info: StreamInfo { item.info }

    var body: some View {
        HStack(alignment: .center, spacing: compact ? 20 : 30) {
            Text(info.resolution == .unknown ? "—" : info.resolution.label)
                .font(.display(compact ? 27 : 34, weight: .heavy))
                .frame(width: compact ? 110 : 150, alignment: .leading)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text(summary).font(.system(size: compact ? 23 : 27, weight: .semibold)).lineLimit(1)
                    if isRecommended { Tag(text: "Conseillée", color: isFocused ? .brand : .brandSoft, size: 19) }
                    if isCurrent { Tag(text: "En cours", color: isFocused ? .brand : .brandSoft, size: 19) }
                }
                RowDetail(text: compact ? secondary : "\(secondary)  ·  \(info.release)", size: 21).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let size = info.sizeLabel {
                Text(size).font(.system(size: compact ? 23 : 27, weight: .medium)).monospacedDigit()
            }
        }
    }

    private var summary: String {
        let parts = info.tags.isEmpty ? ["Qualité standard"] : info.tags
        return parts.joined(separator: " · ")
    }

    private var secondary: String {
        var parts: [String] = []
        if info.isMulti { parts.append("Multilingue") }
        if !info.languages.isEmpty { parts.append(info.languages.prefix(3).joined(separator: ", ")) }
        if info.isCached == false { parts.append("À télécharger d’abord") }
        parts.append(item.stream.sourceName ?? "Add-on")
        return parts.joined(separator: "  ·  ")
    }
}
