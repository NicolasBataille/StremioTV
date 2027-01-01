import SwiftUI

/// Affiche d'un titre (2:3), à la largeur proposée.
struct PosterTile: View {
    let meta: MetaPreview
    var progress: Double?

    var body: some View {
        Color.inkRaised
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                RemoteImage(url: meta.posterURL, side: 270) { PosterFallback(name: meta.name ?? "", size: 14) }
            }
            .overlay(alignment: .bottom) {
                if let progress, progress > 0.005 {
                    ProgressLine(value: progress, height: 4)
                        .padding(8)
                        .background(alignment: .bottom) {
                            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                                .frame(height: 44)
                        }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityLabel(meta.name ?? "")
    }
}

/// Grille d'affiches légendées qui ouvre les fiches.
struct PosterGrid<MenuContent: View>: View {
    let metas: [MetaPreview]
    var progress: (MetaPreview) -> Double? = { _ in nil }
    var onReachEnd: () -> Void = {}
    @ViewBuilder var menu: (MetaPreview) -> MenuContent
    @Environment(\.metrics) private var metrics

    static func columns(_ metrics: Metrics) -> [GridItem] {
        [GridItem(.adaptive(minimum: metrics.isWide ? 140 : 102, maximum: 210), spacing: metrics.isWide ? 20 : 12, alignment: .top)]
    }

    var body: some View {
        LazyVGrid(columns: Self.columns(metrics), alignment: .leading, spacing: metrics.isWide ? 26 : 20) {
            ForEach(metas) { meta in
                NavigationLink(value: Route.detail(meta)) {
                    VStack(alignment: .leading, spacing: 7) {
                        PosterTile(meta: meta, progress: progress(meta))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(meta.name ?? "").font(.footnote.weight(.medium)).foregroundStyle(Color.textPrimary)
                            // Toujours deux lignes : les rangées restent alignées.
                            Text(meta.releaseInfo ?? " ").font(.caption).foregroundStyle(Color.textTertiary)
                        }
                        .lineLimit(1)
                    }
                }
                .buttonStyle(TileButtonStyle())
                .contextMenu { menu(meta) }
                .onAppear { if meta.id == metas.suffix(12).first?.id { onReachEnd() } }
            }
        }
        .padding(.horizontal, metrics.margin)
    }
}

extension PosterGrid where MenuContent == EmptyView {
    init(metas: [MetaPreview], onReachEnd: @escaping () -> Void = {}) {
        self.init(metas: metas, onReachEnd: onReachEnd, menu: { _ in EmptyView() })
    }
}

/// Même grille, en attente.
struct PosterGridSkeleton: View {
    @Environment(\.metrics) private var metrics
    var body: some View {
        LazyVGrid(columns: PosterGrid<EmptyView>.columns(metrics), spacing: metrics.isWide ? 26 : 20) {
            ForEach(0..<(metrics.isWide ? 18 : 12), id: \.self) { _ in
                VStack(alignment: .leading, spacing: 7) {
                    Skeleton().aspectRatio(2 / 3, contentMode: .fit)
                    Skeleton(radius: 4).frame(width: 70, height: 11).frame(height: 32, alignment: .top)
                }
            }
        }
        .padding(.horizontal, metrics.margin)
    }
}

/// Vignette large : image, logo, une ligne.
private struct WideTile<Caption: View, Badge: View>: View {
    let name: String
    let backdrop: URL?
    let logo: URL?
    @ViewBuilder var caption: () -> Caption
    @ViewBuilder var badge: () -> Badge
    @Environment(\.metrics) private var metrics

    var body: some View {
        RemoteImage(url: backdrop, side: metrics.tileWidth) { PosterFallback(name: "", size: 14) }
            .frame(width: metrics.tileWidth, height: metrics.tileHeight)
            .overlay {
                LinearGradient(stops: [
                    .init(color: .ink.opacity(0.96), location: 0), .init(color: .ink.opacity(0.6), location: 0.38),
                    .init(color: .ink.opacity(0), location: 0.85),
                ], startPoint: .bottom, endPoint: .top)
            }
            .overlay(alignment: .topLeading) { badge().padding(10) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    TitleLogo(name: name, url: logo, maxWidth: metrics.tileWidth * 0.56, maxHeight: metrics.tileHeight * 0.34,
                              fontSize: 18)
                    caption()
                }
                .padding(12)
            }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radius + 2, style: .continuous))
            .contentShape(Rectangle())
    }
}

/// Titre en cours : image large, logo, temps restant.
struct ResumeTile: View {
    let item: LibraryItem

    var body: some View {
        let preview = item.asPreview()
        WideTile(name: item.name, backdrop: preview.backdropURL, logo: preview.logoURL) {
            HStack(spacing: 6) {
                if let code = item.episodeCode { Text(code).fontWeight(.semibold).foregroundStyle(Color.textPrimary) }
                Text(item.remainingLabel ?? "En cours")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.textSecondary)
            .lineLimit(1)
            // Épisode suivant pas encore commencé : une barre vide ne dirait rien.
            if item.progress > 0.005 { ProgressLine(value: item.progress, height: 4) }
        } badge: { EmptyView() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.name, item.episodeCode, item.remainingLabel].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Prochain épisode d'une série suivie, avec sa date.
struct UpcomingTile: View {
    let episode: HomeViewModel.UpcomingEpisode

    var body: some View {
        WideTile(name: episode.meta.name ?? "", backdrop: episode.meta.backdropURL, logo: episode.meta.logoURL) {
            HStack(spacing: 6) {
                if let code = episode.video.code { Text(code).fontWeight(.semibold).foregroundStyle(Color.textPrimary) }
                Text(episode.video.cleanTitle)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.textSecondary)
            .lineLimit(1)
        } badge: {
            Tag(text: ReleaseLabel.date(episode.date), color: .dawn, size: 12, filled: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(episode.meta.name ?? ""), \(episode.video.displayTitle), \(ReleaseLabel.availability(episode.date))")
    }
}

/// Rangée horizontale titrée. `leading` tient compte de la barre latérale, sous
/// laquelle les vignettes défilent.
struct Shelf<Content: View>: View {
    let title: String
    var source: String?
    var link: Route?
    var leading: CGFloat
    @ViewBuilder var content: () -> Content
    @Environment(\.metrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.title3.weight(.bold)).foregroundStyle(Color.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .layoutPriority(1)
                if let source { Text(source).font(.footnote).foregroundStyle(Color.textTertiary) }
                Spacer(minLength: 8)
                if let link {
                    NavigationLink(value: link) {
                        Text("Tout voir")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.textSecondary)
                            .padding(.vertical, 12).padding(.leading, 12)
                            .contentShape(Rectangle())
                            .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -12)
                    .accessibilityLabel("Tout voir, \(title)")
                }
            }
            .lineLimit(1)
            .padding(.leading, leading)
            .padding(.trailing, metrics.margin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: metrics.gap) { content() }
            }
            .contentMargins(.leading, leading, for: .scrollContent)
            .contentMargins(.trailing, metrics.margin, for: .scrollContent)
        }
    }
}
