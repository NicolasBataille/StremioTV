import SwiftUI
import Observation

/// Titre mis en lumière en haut de l'accueil.
struct HeroItem: Identifiable, Equatable {
    let meta: MetaPreview
    var resume: LibraryItem?
    var id: String { (resume == nil ? "titre|" : "reprise|") + meta.id }
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.resume?.mtime == b.resume?.mtime }
}

/// Fiches complètes des titres en lumière : la bibliothèque n'a ni synopsis ni
/// titre d'épisode.
@Observable
@MainActor
final class HeroModel {
    private(set) var details: [String: MetaDetail] = [:]
    /// Page affichée, gardée d'une section à l'autre.
    var page: String?
    @ObservationIgnored private var loading = Set<String>()

    func load(_ item: HeroItem, addons: [InstalledAddon]) async {
        let id = item.meta.id
        guard details[id] == nil, item.resume != nil || item.meta.description == nil, loading.insert(id).inserted else { return }
        defer { loading.remove(id) }
        let type = item.meta.type ?? "movie"
        for addon in StreamResolver.providers(of: "meta", type: type, id: id, in: addons) {
            if let found = try? await AddonClient().meta(base: addon.base, type: type, id: id) {
                withAnimation(.easeOut(duration: 0.3)) { details[id] = found }
                return
            }
        }
    }
}

/// Une page par titre, que l'on balaie. L'image remplit toute la largeur, y
/// compris sous la barre latérale.
struct HeroPager: View {
    let items: [HeroItem]
    let size: CGSize
    let leading: CGFloat
    let busyId: String?
    let onPlay: (HeroItem) -> Void

    @Environment(HeroModel.self) private var model
    @Environment(AddonRepository.self) private var repo

    var body: some View {
        @Bindable var model = model
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(items) { item in
                    HeroPage(item: item, detail: model.details[item.meta.id], size: size, leading: leading,
                             isBusy: busyId == item.meta.id) { onPlay(item) }
                        .task { await model.load(item, addons: repo.addons) }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $model.page)
        .scrollDisabled(items.count < 2)
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .bottomLeading) {
            if items.count > 1 { dots.padding(.leading, leading).padding(.bottom, 10) }
        }
    }

    private var dots: some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                let isCurrent = item.id == (model.page ?? items.first?.id)
                Capsule().fill(.white.opacity(isCurrent ? 0.9 : 0.28)).frame(width: isCurrent ? 16 : 6, height: 6)
            }
        }
        .animation(.snappy(duration: 0.25), value: model.page)
        .accessibilityHidden(true)
    }
}

private struct HeroPage: View {
    let item: HeroItem
    let detail: MetaDetail?
    let size: CGSize
    let leading: CGFloat
    let isBusy: Bool
    let onPlay: () -> Void

    @Environment(\.metrics) private var metrics

    private var meta: MetaPreview { item.meta }
    private var isPanoramic: Bool { size.width > size.height * 1.15 }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Backdrop(url: detail?.backdropURL ?? meta.backdropURL, side: max(size.width, size.height * 16 / 9))
                .frame(width: size.width, height: size.height)
                .overlay { if isPanoramic { BackdropScrim() } else { PortraitScrim() } }
            info
                .padding(.leading, leading)
                .padding(.trailing, metrics.margin)
                .padding(.bottom, 34)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: metrics.isWide ? 14 : 12) {
            TitleLogo(name: meta.name ?? "", url: detail?.logoURL ?? meta.logoURL,
                      maxWidth: metrics.isWide ? 440 : min(300, size.width - 80),
                      maxHeight: metrics.isWide ? 150 : 112, fontSize: metrics.isWide ? 48 : 34)
            headline
            if let synopsis, metrics.isWide || !isPanoramic {
                Text(synopsis)
                    .font(metrics.isWide ? .body : .subheadline)
                    .foregroundStyle(Color.textSecondary)
                    .lineSpacing(2)
                    .lineLimit(2)
                    .frame(maxWidth: 560, alignment: .leading)
            }
            buttons.padding(.top, 6)
        }
    }

    @ViewBuilder private var headline: some View {
        if let resume = item.resume {
            HStack(spacing: 7) {
                if let code = resume.episodeCode {
                    Text(code).fontWeight(.semibold).foregroundStyle(Color.textPrimary).layoutPriority(1)
                    if let title = episode?.cleanTitle { Text(title).foregroundStyle(Color.textPrimary) }
                    Text("·").foregroundStyle(Color.textTertiary)
                }
                Text(resume.remainingLabel ?? "En cours").foregroundStyle(Color.brandSoft).layoutPriority(1)
            }
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
        } else {
            MetaLine(releaseInfo: meta.releaseInfo ?? detail?.releaseInfo, runtime: meta.runtime ?? detail?.runtime,
                     rating: meta.imdbRating ?? detail?.imdbRating, genres: meta.genres ?? detail?.genres)
                .font(.subheadline)
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            if let playLabel {
                Button(action: onPlay) {
                    Label(playLabel, systemImage: "play.fill")
                        .opacity(isBusy ? 0 : 1)
                        .overlay { if isBusy { ProgressView().tint(.white) } }
                }
                .buttonStyle(PillButtonStyle(role: .play, fillsWidth: !metrics.isWide))
                .disabled(isBusy)
                NavigationLink(value: Route.detail(meta)) {
                    Image(systemName: "info").font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                        .background(Color.fillStrong, in: Circle())
                }
                .buttonStyle(TileButtonStyle())
                .accessibilityLabel("Voir la fiche de \(meta.name ?? "ce titre")")
            } else {
                NavigationLink(value: Route.detail(meta)) { Text("Voir la fiche") }
                    .buttonStyle(PillButtonStyle(fillsWidth: !metrics.isWide))
            }
        }
        .frame(maxWidth: metrics.isWide ? nil : 420, alignment: .leading)
    }

    /// `nil` : rien à lancer directement (série à choisir, film pas encore sorti).
    private var playLabel: String? {
        if let resume = item.resume {
            return resume.episodeCode.map { "Reprendre \($0)" } ?? "Reprendre"
        }
        return meta.isSeries || (detail ?? MetaDetail(from: meta)).isUpcomingMovie() ? nil : "Lecture"
    }

    private var episode: MetaVideo? { detail?.videos?.first { $0.id == item.resume?.state.videoId } }
    private var synopsis: String? { episode?.overview ?? detail?.description ?? meta.description }
}
