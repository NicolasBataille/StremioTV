import SwiftUI

/// Ce que l'on veut lire, pour l'écran de choix de la source.
struct SourcesRequest: Hashable {
    let meta: MetaDetail
    let video: MetaVideo?
    let resumeMs: UInt64

    static func == (a: Self, b: Self) -> Bool { a.meta.id == b.meta.id && a.video?.id == b.video?.id }
    func hash(into hasher: inout Hasher) { hasher.combine(meta.id); hasher.combine(video?.id) }
}

/// Choix manuel de la source : qualité d'abord, filtres en haut, et le
/// téléchargement de chaque fichier à droite.
struct SourcesScreen: View {
    let request: SourcesRequest

    @Environment(AddonRepository.self) private var repo
    @Environment(PlaybackCenter.self) private var playback
    @Environment(DownloadStore.self) private var downloads
    @Environment(AppNavigator.self) private var navigator
    @Environment(\.metrics) private var metrics
    @State private var model = DetailViewModel()
    @State private var subtitles: [SubtitleItem] = []
    @State private var filter: StreamInfo.Resolution?
    @State private var hasSearched = false

    private var meta: MetaDetail { request.meta }
    private var target: DownloadTarget { DownloadTarget(meta: meta, video: request.video) }
    private var upcomingDate: Date? {
        let date = request.video != nil ? request.video?.releaseDate : meta.releaseDate
        return date.flatMap { $0 > Date() ? $0 : nil }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                heading.padding(.horizontal, metrics.margin)
                if model.streams.isEmpty {
                    emptyState
                } else {
                    filters
                    list.padding(.horizontal, metrics.margin)
                }
            }
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 32)
        }
        .background {
            ZStack {
                Backdrop(url: meta.backdropURL, side: 1000)
                Color.ink.opacity(0.88)
            }
            .ignoresSafeArea()
        }
        .navigationTitle("Sources")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let type = meta.type ?? "movie", id = target.videoId
            async let found = StreamResolver(addons: repo.addons).subtitles(type: type, id: id)
            await model.loadStreams(type: type, id: id, addons: repo.addons, ranking: .preferred(for: meta.id))
            hasSearched = true
            subtitles = await found
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(meta.name ?? "").font(.wide(.title2)).foregroundStyle(Color.textPrimary).lineLimit(2)
            if let video = request.video {
                Text([video.code, video.cleanTitle].compactMap { $0 }.joined(separator: "  "))
                    .font(.subheadline.weight(.medium)).foregroundStyle(Color.textSecondary).lineLimit(1)
            }
        }
        .padding(.top, 8)
    }

    private var filters: some View {
        ChipBar {
            Chip(title: "Toutes", isSelected: filter == nil, count: model.streams.count) { filter = nil }
            ForEach(resolutions, id: \.self) { value in
                Chip(title: value.label, isSelected: filter == value,
                     count: model.streams.filter { $0.info.resolution == value }.count) { filter = value }
            }
        }
    }

    private var resolutions: [StreamInfo.Resolution] {
        let present = Set(model.streams.map(\.info.resolution))
        return StreamInfo.Resolution.allCases.reversed().filter(present.contains)
    }

    private var visible: [RankedStream] {
        filter.map { value in model.streams.filter { $0.info.resolution == value } } ?? model.streams
    }

    private var list: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(visible) { item in
                HStack(spacing: 0) {
                    Button { playback.play(meta, video: request.video, resumeMs: request.resumeMs, stream: item.stream) } label: {
                        SourceRow(item: item, isRecommended: filter == nil && item.id == model.streams.first?.id)
                            .padding(.leading, 16)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(RowButtonStyle())
                    download(item)
                }
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            if model.isLoadingStreams {
                ProgressView().frame(maxWidth: .infinity).padding(16)
            } else if model.unplayableCount > 0 {
                Text("\(model.unplayableCount) torrent\(model.unplayableCount > 1 ? "s masqués" : " masqué") : il faut un service debrid pour les lire ici.")
                    .font(.footnote).foregroundStyle(Color.textTertiary).padding(.top, 6)
            }
        }
    }

    /// Un seul fichier par titre : dès qu'il existe, son état remplace le bouton
    /// sur la source choisie, et les autres n'en proposent plus.
    @ViewBuilder private func download(_ item: RankedStream) -> some View {
        if let existing = downloads.item(id: target.id) {
            if existing.sourceURL == item.stream.playableURL {
                Menu { DownloadMenuItems(item: existing) } label: {
                    DownloadGlyph(item: existing).frame(width: 52, height: 52).contentShape(Rectangle())
                }
                .accessibilityLabel("Téléchargement : \(existing.statusLabel)")
            } else {
                Color.clear.frame(width: 16, height: 1)
            }
        } else if item.isDownloadable {
            Button { target.enqueue(item, in: downloads, subtitles: subtitles) } label: {
                Image(systemName: "arrow.down.circle").font(.system(size: 22)).foregroundStyle(Color.textSecondary)
                    .frame(width: 52, height: 52).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Télécharger cette source")
        } else {
            Color.clear.frame(width: 16, height: 1)
        }
    }

    @ViewBuilder private var emptyState: some View {
        if !hasSearched {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Recherche des sources…").font(.subheadline).foregroundStyle(Color.textSecondary)
                    Spacer()
                }
                .frame(height: 44)
                ForEach(0..<5, id: \.self) { _ in Skeleton(radius: 14).frame(height: 74) }
            }
            .padding(.horizontal, metrics.margin)
        } else if let upcomingDate {
            StageMessage(icon: "calendar", title: "À venir", detail: ReleaseLabel.availability(upcomingDate) + ".").padding(.top, 80)
        } else {
            let failure: PlaybackSession.Failure = !StreamResolver(addons: repo.addons).hasStreamProvider
                ? .noProvider : (model.unplayableCount > 0 ? .onlyTorrents : .noSource)
            let needsAddon = failure == .noProvider
            StageMessage(icon: needsAddon ? "puzzlepiece.extension" : "magnifyingglass", title: failure.title, detail: failure.message,
                         actionTitle: needsAddon ? "Ouvrir les réglages" : "Chercher à nouveau") {
                if needsAddon { navigator.show(.settings) } else { searchAgain() }
            }
            .padding(.top, 80)
        }
    }

    private func searchAgain() {
        hasSearched = false
        Task {
            await model.loadStreams(type: meta.type ?? "movie", id: target.videoId, addons: repo.addons,
                                    ranking: .preferred(for: meta.id))
            hasSearched = true
        }
    }
}

extension StreamInfo {
    /// « HDR · Web · Atmos ».
    var summary: String { tags.isEmpty ? "Qualité standard" : tags.joined(separator: " · ") }

    /// « Multilingue · Français, English ».
    var languageLabel: String {
        ((isMulti ? ["Multilingue"] : []) + (languages.isEmpty ? [] : [languages.prefix(3).joined(separator: ", ")]))
            .joined(separator: " · ")
    }
}

/// Une source : qualité d'abord, puis langue et taille ; le nom brut en dernier.
struct SourceRow: View {
    let item: RankedStream
    var isRecommended = false
    var isCurrent = false

    private var info: StreamInfo { item.info }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(info.resolution == .unknown ? "—" : info.resolution.label)
                    .font(.wide(.body, .heavy)).minimumScaleFactor(0.7)
                if isRecommended || isCurrent {
                    Tag(text: isCurrent ? "En cours" : "Conseillée", color: .brandSoft, size: 11)
                }
            }
            .frame(width: 78, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(info.summary).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 8)
                    Text(info.sizeLabel ?? "").font(.subheadline.weight(.medium)).monospacedDigit().layoutPriority(1)
                }
                Text(secondary).font(.caption).foregroundStyle(Color.textSecondary)
                Text(info.release).font(.caption2).foregroundStyle(Color.textTertiary).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Color.textPrimary)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Lit cette source")
    }

    private var secondary: String {
        [info.languageLabel, info.isCached == false ? "À télécharger d’abord" : "", item.stream.sourceName ?? "Add-on"]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
