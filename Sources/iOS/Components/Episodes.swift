import SwiftUI

/// Saisons, calées sur celle en cours.
struct SeasonBar: View {
    let seasons: [Int]
    let current: Int
    let leading: CGFloat
    let onSelect: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ChipBar(leadingInset: leading) {
                ForEach(seasons, id: \.self) { value in
                    Chip(title: SeriesGuide.seasonLabel(value), isSelected: value == current) { onSelect(value) }.id(value)
                }
            }
            .onAppear { proxy.scrollTo(current, anchor: .center) }
        }
    }
}

/// Image d'un épisode et son état : vu, en cours, à venir.
struct EpisodeThumb: View {
    let video: MetaVideo
    let state: SeriesGuide.EpisodeState
    let fallback: URL?
    var width: CGFloat

    var body: some View {
        RemoteImage(url: Artwork.thumbnail(video), side: width) {
            // Un épisode à venir n'a pas encore d'image : celle de la série, assombrie.
            RemoteImage(url: fallback, side: width) { Color.inkRaised }.overlay(Color.ink.opacity(0.45))
        }
        .frame(width: width, height: width * 9 / 16)
        .overlay { if isUpcoming { Color.ink.opacity(0.4) } }
        .overlay(alignment: .bottomLeading) {
            if case .inProgress(let value) = state {
                ProgressLine(value: value, height: 4).padding(7)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }

    private var isUpcoming: Bool { if case .upcoming = state { return true } else { return false } }
}

/// Épisode dans la fiche : image, numéro, titre, état, résumé.
struct EpisodeRow<MenuContent: View>: View {
    let video: MetaVideo
    let state: SeriesGuide.EpisodeState
    let fallback: URL?
    let download: DownloadItem?
    var isNext = false
    let onPlay: () -> Void
    @ViewBuilder var menu: () -> MenuContent

    @Environment(\.metrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 0) {
                Button(action: onPlay) {
                    HStack(alignment: .center, spacing: 14) {
                        EpisodeThumb(video: video, state: state, fallback: fallback, width: metrics.isWide ? 176 : 134)
                        VStack(alignment: .leading, spacing: 4) {
                            heading
                            line
                            if metrics.isWide { overview.padding(.top, 2) }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityAddTraits(.isButton)
                if let download { DownloadGlyph(item: download, size: 20).padding(.leading, 8) }
                Menu { menu() } label: {
                    Image(systemName: "ellipsis").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.textSecondary)
                        .frame(width: 44, height: 56).contentShape(Rectangle())
                }
                .padding(.trailing, -12)
                .accessibilityLabel("Options de l’épisode \(video.episode ?? 0)")
            }
            if !metrics.isWide { overview }
        }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12))
        .contextMenu { menu() }
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let episode = video.episode {
                Text("\(episode)").font(.numeral(23)).foregroundStyle(isNext ? Color.brandSoft : Color.textTertiary)
            }
            Text(video.cleanTitle).font(.subheadline.weight(.semibold))
                .foregroundStyle(state == .watched ? Color.textSecondary : Color.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder private var line: some View {
        switch state {
        case .upcoming(let date):
            VStack(alignment: .leading, spacing: 4) {
                Tag(text: "À venir", color: .dawn, size: 11, filled: true)
                Text([ReleaseLabel.date(date), ReleaseLabel.countdown(date)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption.weight(.medium)).foregroundStyle(Color.dawn).lineLimit(1).minimumScaleFactor(0.85)
            }
        case .watched:
            Label("Vu", systemImage: "checkmark").font(.caption.weight(.medium)).foregroundStyle(Color.textTertiary)
        case .inProgress:
            Text("En cours").font(.caption.weight(.medium)).foregroundStyle(Color.brandSoft)
        case .available:
            if let date = video.releaseDate { Text(ReleaseLabel.past(date)).font(.caption).foregroundStyle(Color.textTertiary) }
        }
    }

    @ViewBuilder private var overview: some View {
        if let text = video.overview {
            Text(text).font(.footnote).foregroundStyle(Color.textSecondary).lineSpacing(2).lineLimit(metrics.isWide ? 2 : 3)
                .multilineTextAlignment(.leading)
        }
    }

    private var accessibilityLabel: String {
        switch state {
        case .upcoming(let date): return "\(video.displayTitle), à venir, \(ReleaseLabel.availability(date))"
        case .watched: return "\(video.displayTitle), vu"
        case .inProgress: return "\(video.displayTitle), en cours"
        case .available: return video.displayTitle
        }
    }
}

struct EpisodeSkeleton: View {
    @Environment(\.metrics) private var metrics
    var body: some View {
        HStack(spacing: 14) {
            Skeleton().frame(width: metrics.isWide ? 176 : 134, height: metrics.isWide ? 99 : 75)
            VStack(alignment: .leading, spacing: 9) {
                Skeleton(radius: 4).frame(width: 150, height: 14)
                Skeleton(radius: 4).frame(width: 80, height: 11)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Synopsis replié, qui ne propose « Lire la suite » que s'il y a une suite.
struct ExpandableText: View {
    let text: String
    let limit: Int
    @State private var isExpanded = false
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            styled.lineLimit(isExpanded ? nil : limit)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { if !isExpanded { shownHeight = $0 } }
                .background(alignment: .topLeading) {
                    styled.fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
                        .accessibilityHidden(true)
                }
            if fullHeight > shownHeight + 1, shownHeight > 0 {
                Button(isExpanded ? "Réduire" : "Lire la suite") {
                    withAnimation(.easeInOut(duration: 0.25)) { isExpanded.toggle() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.textPrimary)
                .buttonStyle(.plain)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
        }
    }

    private var styled: some View {
        Text(text).font(.subheadline).foregroundStyle(Color.textPrimary.opacity(0.86)).lineSpacing(3)
    }
}
