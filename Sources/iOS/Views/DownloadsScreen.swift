import SwiftUI

/// Titres gardés sur l'appareil. Fonctionne **sans compte et sans réseau**.
struct DownloadsScreen: View {
    @Environment(DownloadStore.self) private var downloads
    @Environment(NetworkMonitor.self) private var network
    @Environment(LocalPlayer.self) private var localPlayer
    @Environment(AppNavigator.self) private var navigator
    @Environment(\.metrics) private var metrics

    private var pending: [DownloadItem] { downloads.sortedItems.filter { !$0.isPlayable } }
    private var ready: [DownloadItem] { downloads.sortedItems.filter(\.isPlayable) }

    var body: some View {
        Group {
            if downloads.items.isEmpty {
                ScrollView {
                    StageMessage(icon: "arrow.down.circle", title: "Rien sur l’appareil",
                                 detail: "Depuis une fiche, choisis « Télécharger » pour regarder un film ou un épisode sans réseau.",
                                 actionTitle: network.isOffline ? nil : "Parcourir le catalogue") { navigator.show(.home) }
                        .padding(.top, 110)
                }
            } else {
                list
            }
        }
        .background(Color.ink.ignoresSafeArea())
        .navigationTitle("Téléchargements")
        .sectionTitleDisplay()
    }

    private var list: some View {
        List {
            if network.isOffline {
                Label("Pas de réseau : la lecture se fait depuis l’appareil.", systemImage: "wifi.slash")
                    .font(.footnote.weight(.medium)).foregroundStyle(Color.dawn).rowStyle(metrics)
            }
            if !pending.isEmpty { section("En cours", pending) }
            if !ready.isEmpty { section("Prêts à regarder", ready) }
            Text(storage).font(.footnote).foregroundStyle(Color.textTertiary).rowStyle(metrics).padding(.top, 8)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 10)
    }

    private func section(_ title: String, _ items: [DownloadItem]) -> some View {
        Section {
            ForEach(items) { item in
                DownloadRow(item: item) { localPlayer.play(item) }
                    .rowStyle(metrics)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { downloads.delete(id: item.id) } label: { Label("Supprimer", systemImage: "trash") }
                    }
                    .contextMenu {
                        Button { navigator.open(.detail(item.asPreview)) } label: { Label("Voir la fiche", systemImage: "info.circle") }
                        DownloadMenuItems(item: item)
                    }
            }
        } header: {
            Text(title).font(.title3.weight(.bold)).foregroundStyle(Color.textPrimary).textCase(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, metrics.margin).padding(.vertical, 8)
                .background(Color.ink)
                .listRowInsets(EdgeInsets())
        }
    }

    private var storage: String {
        let used = ready.reduce(Int64(0)) { $0 + $1.totalBytes }
        return [used > 0 ? "\(DeviceStorage.label(used)) utilisés" : nil, DeviceStorage.freeLabel.map { "\($0) libres" }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private extension View {
    func rowStyle(_ metrics: Metrics) -> some View {
        listRowInsets(EdgeInsets(top: 8, leading: metrics.margin, bottom: 8, trailing: metrics.margin))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

private extension DownloadItem {
    var asPreview: MetaPreview {
        MetaPreview(id: metaId, type: type, name: name, poster: poster, posterShape: nil, background: nil, description: nil)
    }

    /// Part déjà regardée, tant qu'il reste quelque chose à voir.
    var watchedRatio: Double? {
        guard durationMs > 0, resumeOffsetMs > 0 else { return nil }
        let ratio = Double(resumeOffsetMs) / Double(durationMs)
        return ratio < SeriesGuide.creditsThreshold ? ratio : nil
    }
}

/// Un titre téléchargé : image, épisode, état.
private struct DownloadRow: View {
    let item: DownloadItem
    let onPlay: () -> Void
    @Environment(DownloadStore.self) private var downloads
    @Environment(AppNavigator.self) private var navigator
    @Environment(\.metrics) private var metrics

    private var thumbWidth: CGFloat { metrics.isWide ? 176 : 134 }

    var body: some View {
        HStack(spacing: 0) {
            Button { if item.isPlayable { onPlay() } } label: {
                HStack(spacing: 14) {
                    thumbnail
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.textPrimary).lineLimit(2)
                        if item.type == "series", item.videoTitle != item.name {
                            Text(item.videoTitle).font(.caption).foregroundStyle(Color.textSecondary).lineLimit(1)
                        }
                        status
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                }
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityHint(item.isPlayable ? "Lance la lecture" : "")
            control
        }
    }

    private var thumbnail: some View {
        RemoteImage(url: Artwork.backdrop(id: item.metaId, nil) ?? Artwork.poster(item.poster), side: thumbWidth) {
            PosterFallback(name: item.name, size: 12)
        }
        .frame(width: thumbWidth, height: thumbWidth * 9 / 16)
        .overlay {
            if item.isPlayable {
                Image(systemName: "play.fill").font(.system(size: 15)).foregroundStyle(.white)
                    .frame(width: 38, height: 38).background(.black.opacity(0.55), in: Circle())
            } else {
                Color.ink.opacity(0.5)
            }
        }
        .overlay(alignment: .bottom) {
            if let ratio = item.watchedRatio { ProgressLine(value: ratio, height: 4).padding(7) }
        }
        .clipShape(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var status: some View {
        switch item.status {
        case .completed:
            Text([item.weightLabel, item.streamTitle.replacingOccurrences(of: "\n", with: " ")].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Color.textTertiary).lineLimit(1)
        case .downloading, .queued:
            Text([item.statusLabel, item.weightLabel].compactMap { $0 }.joined(separator: " · "))
                .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Color.brandSoft).lineLimit(1)
        case .paused:
            Text(["En pause", item.weightLabel].compactMap { $0 }.joined(separator: " · "))
                .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Color.textSecondary).lineLimit(1)
        case .failed:
            Text(item.failureReason ?? "Le téléchargement a échoué.")
                .font(.caption.weight(.medium)).foregroundStyle(Color.dawn).lineLimit(2)
        }
    }

    @ViewBuilder private var control: some View {
        switch item.status {
        case .completed:
            Menu {
                Button { navigator.open(.detail(item.asPreview)) } label: { Label("Voir la fiche", systemImage: "info.circle") }
                DownloadMenuItems(item: item)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.textSecondary)
                    .frame(width: 48, height: 56).contentShape(Rectangle())
            }
            .padding(.trailing, -10)
            .accessibilityLabel("Plus d’actions pour \(item.name)")
        case .downloading, .queued: controlButton("Mettre en pause") { downloads.pause(id: item.id) }
        case .paused: controlButton("Reprendre le téléchargement") { downloads.resume(id: item.id) }
        case .failed: controlButton("Réessayer") { downloads.retry(id: item.id) }
        }
    }

    private func controlButton(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DownloadGlyph(item: item, size: 28).frame(width: 48, height: 56).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, -10)
        .accessibilityLabel(label)
    }
}
