import SwiftUI

/// Ce que l'on veut garder hors ligne : un film, ou un épisode.
struct DownloadTarget: Identifiable {
    let meta: MetaDetail
    let video: MetaVideo?

    var videoId: String { video?.id ?? meta.id }
    var id: String { DownloadItem.makeId(metaId: meta.id, videoId: videoId) }

    @MainActor
    func enqueue(_ ranked: RankedStream, in store: DownloadStore, subtitles: [SubtitleItem]) {
        guard let url = ranked.stream.playableURL else { return }
        let quality = ranked.info.resolution == .unknown ? nil : ranked.info.resolution.label
        let source = [quality, ranked.stream.sourceName ?? "Add-on"].compactMap { $0 }.joined(separator: " · ")
        let preferred = PlaybackPreferences().subtitleLanguage
        let subtitle = preferred == TrackController.off ? nil : subtitles.first { $0.displayLanguage == preferred }
        Task {
            await store.enqueue(
                sourceURL: url, metaId: meta.id, type: meta.type ?? "movie", videoId: videoId,
                name: meta.name ?? "", videoTitle: video.map { [$0.code, $0.cleanTitle].compactMap { $0 }.joined(separator: "  ") } ?? meta.name ?? "", poster: meta.poster,
                streamTitle: source, subtitle: subtitle
            )
        }
    }
}

extension RankedStream {
    /// Fichier que l'on peut garder (un flux découpé ne se télécharge pas d'un bloc).
    var isDownloadable: Bool { stream.playableURL.map(StreamDownloadRules.isLikelyDownloadable) ?? false }
}

/// Pictogramme d'un téléchargement : avancement, pause, terminé, échec.
struct DownloadGlyph: View {
    let item: DownloadItem
    var size: CGFloat = 24

    var body: some View {
        switch item.status {
        case .downloading, .queued:
            ZStack {
                Circle().stroke(.white.opacity(0.22), lineWidth: 2.5)
                Circle().trim(from: 0, to: max(0.03, item.progress))
                    .stroke(Color.brandSoft, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "pause.fill").font(.system(size: size * 0.36)).foregroundStyle(Color.textPrimary)
            }
            .frame(width: size, height: size)
        case .paused: glyph("arrow.down.circle", .textSecondary)
        case .completed: glyph("arrow.down.circle.fill", .brandSoft)
        case .failed: glyph("arrow.clockwise.circle", .dawn)
        }
    }

    private func glyph(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).font(.system(size: size * 0.92, weight: .regular)).foregroundStyle(color)
    }
}

extension DownloadItem {
    /// Poids reçu sur le total, dans la langue de l'interface (Mo, Go).
    var weightLabel: String? {
        guard totalBytes > 0 else { return bytesReceived > 0 ? DeviceStorage.label(bytesReceived) : nil }
        let total = DeviceStorage.label(totalBytes)
        return status == .completed ? total : "\(DeviceStorage.label(bytesReceived)) sur \(total)"
    }

    var statusLabel: String {
        switch status {
        case .queued: return "En attente"
        case .downloading: return totalBytes > 0 ? "\(Int(progress * 100)) %" : "En cours"
        case .paused: return "En pause"
        case .completed: return "Téléchargé"
        case .failed: return "Échec"
        }
    }
}

/// Actions d'un téléchargement existant, pour un menu.
struct DownloadMenuItems: View {
    let item: DownloadItem
    @Environment(DownloadStore.self) private var downloads

    var body: some View {
        switch item.status {
        case .downloading, .queued:
            Button { downloads.pause(id: item.id) } label: { Label("Mettre en pause", systemImage: "pause") }
        case .paused:
            Button { downloads.resume(id: item.id) } label: { Label("Reprendre le téléchargement", systemImage: "arrow.down") }
        case .failed:
            Button { downloads.retry(id: item.id) } label: { Label("Réessayer", systemImage: "arrow.clockwise") }
        case .completed: EmptyView()
        }
        Button(role: .destructive) { downloads.delete(id: item.id) } label: {
            Label(item.isPlayable ? "Supprimer de l’appareil" : "Annuler le téléchargement", systemImage: "trash")
        }
    }
}

/// « Télécharger » : la meilleure source de chaque qualité, avec son poids. On
/// choisit en voyant ce que ça coûte, au lieu de récupérer 20 Go par surprise.
struct DownloadSheet: View {
    let target: DownloadTarget
    let onChooseSource: () -> Void

    @Environment(AddonRepository.self) private var repo
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var model = DetailViewModel()
    @State private var subtitles: [SubtitleItem] = []
    @State private var hasSearched = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Télécharger").font(.wide(.title3)).foregroundStyle(Color.textPrimary)
                    Text(subtitle).font(.subheadline).foregroundStyle(Color.textSecondary).lineLimit(1)
                }
                Spacer()
                CloseButton { dismiss() }
            }
            .padding(.bottom, 18)
            content
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.inkRaised)
        .task {
            let resolver = StreamResolver(addons: repo.addons)
            async let found = resolver.subtitles(type: target.meta.type ?? "movie", id: target.videoId)
            await model.loadStreams(type: target.meta.type ?? "movie", id: target.videoId, addons: repo.addons,
                                    ranking: .preferred(for: target.meta.id))
            hasSearched = true
            subtitles = await found
        }
    }

    private var subtitle: String {
        [target.video?.code, target.video?.cleanTitle ?? target.meta.name].compactMap { $0 }.joined(separator: "  ")
    }

    @ViewBuilder private var content: some View {
        if options.isEmpty {
            if !hasSearched {
                VStack(spacing: 10) { ForEach(0..<3, id: \.self) { _ in Skeleton(radius: 14).frame(height: 62) } }
            } else {
                StageMessage(icon: "arrow.down.circle", title: "Rien à télécharger",
                             detail: "Aucune source de ce titre ne peut être gardée sur l’appareil pour l’instant.")
                    .padding(.top, 24)
            }
        } else {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(options) { option in row(option) }
                    Button { dismiss(); onChooseSource() } label: {
                        Text("Voir toutes les sources").font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.textSecondary).frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(RowButtonStyle())
                    if let free = DeviceStorage.freeLabel {
                        Text("\(free) libres sur l’appareil").font(.caption).foregroundStyle(Color.textTertiary)
                    }
                }
                .padding(.bottom, 24)
            }
        }
    }

    private func row(_ option: RankedStream) -> some View {
        Button {
            target.enqueue(option, in: downloads, subtitles: subtitles)
            dismiss()
        } label: {
            HStack(spacing: 14) {
                Text(option.info.resolution == .unknown ? "—" : option.info.resolution.label)
                    .font(.wide(.body, .heavy)).frame(width: 74, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.info.summary).font(.subheadline.weight(.semibold))
                    if !option.info.languageLabel.isEmpty {
                        // La place manque pour « Multilingue » en plus des langues.
                        Text(option.info.languages.isEmpty ? option.info.languageLabel : option.info.languages.prefix(3).joined(separator: ", "))
                            .font(.caption).foregroundStyle(Color.textSecondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                Text(option.info.sizeLabel ?? "").font(.subheadline.weight(.medium)).monospacedDigit().fixedSize()
                Image(systemName: "arrow.down.circle").font(.system(size: 22)).foregroundStyle(Color.brandSoft)
            }
            .foregroundStyle(Color.textPrimary)
            .padding(.horizontal, 16)
            .frame(minHeight: 62)
            .background(Color.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(RowButtonStyle())
    }

    /// La mieux classée de chaque qualité, de la plus légère à la plus lourde.
    private var options: [RankedStream] {
        var seen = Set<Int>()
        return model.streams
            .filter { $0.isDownloadable && $0.info.isCached != false && seen.insert($0.info.resolution.rawValue).inserted }
            .sorted { $0.info.resolution < $1.info.resolution }
    }
}

extension StreamRanking {
    /// Classement selon les réglages de lecture et la dernière version choisie.
    static func preferred(for metaId: String) -> StreamRanking {
        let preferences = PlaybackPreferences()
        return StreamRanking(quality: preferences.quality, audioLanguage: preferences.audioLanguage,
                             bingeGroup: preferences.sourceFamily(for: metaId))
    }
}

enum DeviceStorage {
    static var freeLabel: String? {
        let values = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage.map(label)
    }

    static func label(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "fr_FR"))) }
}

/// Croix de fermeture, cible de 44 pt.
struct CloseButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.textPrimary)
                .frame(width: 32, height: 32).background(Color.fillStrong, in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-6)
        .accessibilityLabel("Fermer")
    }
}
