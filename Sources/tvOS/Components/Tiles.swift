import SwiftUI

/// Affiche d'un titre (2:3).
struct PosterTile: View {
    let meta: MetaPreview
    var progress: Double?
    var width: CGFloat = Stage.posterWidth

    var body: some View {
        RemoteImage(url: meta.posterURL, side: width * 1.5) {
            PosterFallback(name: meta.name ?? "", size: 24)
        }
        .frame(width: width, height: width * 1.5)
        .clipped()
        .overlay(alignment: .bottom) {
            if let progress, progress > 0 {
                ProgressLine(value: progress).padding(14)
            }
        }
        .accessibilityLabel(meta.name ?? "")
    }
}

/// Place d'une affiche en cours de chargement.
struct TilePlaceholder: View {
    var width: CGFloat = Stage.posterWidth
    var height: CGFloat = Stage.posterHeight
    @State private var bright = false

    var body: some View {
        RoundedRectangle(cornerRadius: Stage.radius, style: .continuous)
            .fill(.white.opacity(bright ? 0.10 : 0.05))
            .frame(width: width, height: height)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { bright = true }
            }
            .accessibilityHidden(true)
    }
}

/// Titre en cours : image large, logo, temps restant.
struct ResumeTile: View {
    let item: LibraryItem

    private var preview: MetaPreview { item.asPreview() }

    var body: some View {
        RemoteImage(url: preview.backdropURL, side: Stage.wideWidth) {
            PosterFallback(name: "", size: 24)
        }
        .frame(width: Stage.wideWidth, height: Stage.wideHeight)
        .clipped()
        .overlay {
            LinearGradient(colors: [.ink.opacity(0.95), .ink.opacity(0.25), .clear], startPoint: .bottom, endPoint: .top)
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 14) {
                TitleLogo(name: item.name, url: preview.logoURL, maxWidth: 240, maxHeight: 76, fontSize: 27)
                HStack(spacing: 10) {
                    if let code = item.episodeCode { Text(code).fontWeight(.semibold).foregroundStyle(Color.textPrimary) }
                    if let remaining = item.remainingLabel { Text(remaining) }
                }
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(Color.textSecondary)
                .lineLimit(1)
                if item.progress > 0.005 { ProgressLine(value: item.progress) }
            }
            .padding(18)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.name, item.episodeCode, item.remainingLabel].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Prochain épisode d'une série suivie, avec sa date.
struct UpcomingTile: View {
    let episode: HomeViewModel.UpcomingEpisode

    var body: some View {
        RemoteImage(url: episode.meta.backdropURL, side: Stage.wideWidth) {
            PosterFallback(name: "", size: 24)
        }
        .frame(width: Stage.wideWidth, height: Stage.wideHeight)
        .clipped()
        .overlay {
            LinearGradient(colors: [.ink.opacity(0.95), .ink.opacity(0.35), .ink.opacity(0.1)], startPoint: .bottom, endPoint: .top)
        }
        .overlay(alignment: .topLeading) {
            Tag(text: ReleaseLabel.date(episode.date), color: .dawn, size: 21, filled: true).padding(16)
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 10) {
                TitleLogo(name: episode.meta.name ?? "", url: episode.meta.logoURL, maxWidth: 240, maxHeight: 70, fontSize: 27)
                Text([episode.video.code, episode.video.cleanTitle].compactMap { $0 }.joined(separator: "  "))
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(1)
            }
            .padding(18)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(episode.meta.name ?? ""), \(episode.video.displayTitle), \(ReleaseLabel.availability(episode.date))")
    }
}

/// Dernière case d'une rangée : ouvre le catalogue complet.
struct SeeAllTile: View {
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "square.grid.2x2.fill").font(.system(size: 44))
            Text("Tout voir").font(.system(size: 26, weight: .semibold))
        }
        .foregroundStyle(Color.textPrimary)
        .frame(width: Stage.posterWidth, height: Stage.posterHeight)
        .background(Color.inkRaised)
    }
}

/// Grille d'affiches qui ouvre les fiches. `onReachEnd` sert à la pagination.
struct PosterGrid: View {
    let metas: [MetaPreview]
    var progress: (MetaPreview) -> Double? = { _ in nil }
    var onReachEnd: () -> Void = {}

    static let columns = Array(repeating: GridItem(.fixed(Stage.posterWidth), spacing: 36), count: 7)

    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 30) {
            ForEach(metas) { meta in
                NavigationLink(value: Route.detail(meta)) {
                    PosterTile(meta: meta, progress: progress(meta))
                }
                .buttonStyle(TitledTileStyle(title: meta.name ?? "", subtitle: meta.releaseInfo))
                .onAppear {
                    if meta.id == metas.suffix(14).first?.id { onReachEnd() }
                }
            }
        }
    }
}

/// Vignette de grille : le titre apparaît dessous quand elle est visée.
struct TitledTileStyle: ButtonStyle {
    let title: String
    var subtitle: String?

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 22) {
            TileButtonStyle().makeBody(configuration: configuration)
            Caption(title: title, subtitle: subtitle)
        }
    }

    private struct Caption: View {
        let title: String
        let subtitle: String?
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            VStack(spacing: 2) {
                Text(title).font(.system(size: 23, weight: .semibold)).foregroundStyle(Color.textPrimary)
                Text(subtitle ?? " ").font(.system(size: 20)).foregroundStyle(Color.textSecondary)
            }
            .lineLimit(1)
            .frame(width: Stage.posterWidth, height: 54)
            .opacity(isFocused ? 1 : 0)
            .animation(.easeOut(duration: 0.18), value: isFocused)
            .accessibilityHidden(true)
        }
    }
}
