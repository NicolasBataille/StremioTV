import SwiftUI
import Observation

/// Titre mis en lumière sur l'accueil : celui que l'on vise dans les rangées.
struct SpotlightItem: Equatable {
    let key: String
    let meta: MetaPreview
    var resume: LibraryItem?
    var upcoming: HomeViewModel.UpcomingEpisode?

    /// La date compte : SwiftUI s'y fie pour redessiner après une lecture.
    static func == (lhs: SpotlightItem, rhs: SpotlightItem) -> Bool {
        lhs.key == rhs.key && lhs.resume?.mtime == rhs.resume?.mtime
    }
}

/// Suit le focus avec un léger retard : en traversant une rangée à toute
/// vitesse, l'image de fond ne clignote pas.
@Observable
@MainActor
final class SpotlightModel {
    private(set) var item: SpotlightItem?
    private(set) var detail: MetaDetail?

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var target: SpotlightItem?
    @ObservationIgnored private var details: [String: MetaDetail] = [:]

    func show(_ next: SpotlightItem, addons: [InstalledAddon], after delay: Duration = .milliseconds(220)) {
        // Déjà affiché ou en route : surtout ne pas interrompre son chargement.
        guard next != target else { return }
        target = next
        work?.cancel()
        let isFirst = item == nil
        work = Task {
            if !isFirst { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            if next != item {
                withAnimation(.easeInOut(duration: 0.45)) {
                    item = next
                    detail = details[next.meta.id]
                }
            }
            guard details[next.meta.id] == nil, needsDetail(next) else { return }
            let type = next.meta.type ?? "movie"
            for addon in StreamResolver.providers(of: "meta", type: type, id: next.meta.id, in: addons) {
                guard let found = try? await AddonClient().meta(base: addon.base, type: type, id: next.meta.id) else { continue }
                details[next.meta.id] = found
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.3)) { detail = found }
                return
            }
        }
    }

    /// Les éléments de la bibliothèque n'ont ni synopsis ni titre d'épisode.
    private func needsDetail(_ item: SpotlightItem) -> Bool {
        item.resume != nil || item.meta.description == nil
    }
}

/// Image plein écran du titre visé, en fondu.
struct SpotlightBackdrop: View {
    let url: URL?

    var body: some View {
        ZStack {
            Color.ink
            Color.clear
                .overlay { RemoteImage(url: url, side: 1920) { Color.ink } }
                .clipped()
                .id(url)
                .transition(.opacity)
            BackdropScrim()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Texte du titre visé : logo, infos, synopsis ou position de reprise.
struct SpotlightInfo: View {
    let item: SpotlightItem
    let detail: MetaDetail?

    private var meta: MetaPreview { item.meta }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            TitleLogo(name: meta.name ?? "", url: detail?.logoURL ?? meta.logoURL,
                      maxWidth: 620, maxHeight: 150, fontSize: 62)
            headline
            if let text = synopsis {
                Text(text)
                    .font(.system(size: 26))
                    .foregroundStyle(Color.textSecondary)
                    .lineSpacing(3)
                    .lineLimit(2)
                    .frame(maxWidth: 900, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .bottomLeading)
        .id(item.key)
        .transition(.opacity)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var headline: some View {
        if let upcoming = item.upcoming {
            HStack(spacing: 16) {
                Tag(text: "À venir", color: .dawn, size: 23, filled: true)
                Text(ReleaseLabel.availability(upcoming.date))
                    .foregroundStyle(Color.textPrimary).fontWeight(.semibold)
                if let countdown = ReleaseLabel.countdown(upcoming.date) {
                    Text(countdown).foregroundStyle(Color.textSecondary)
                }
            }
            .font(.system(size: 26))
        } else if let resume = item.resume {
            HStack(spacing: 14) {
                if let code = resume.episodeCode {
                    Text(code).fontWeight(.semibold).foregroundStyle(Color.textPrimary)
                    if let title = episode?.cleanTitle { Text(title).foregroundStyle(Color.textPrimary) }
                    Text("·").foregroundStyle(Color.textTertiary)
                }
                Text(resume.remainingLabel ?? "Reprendre").foregroundStyle(Color.brandSoft)
            }
            .font(.system(size: 26))
        } else {
            MetaLine(releaseInfo: meta.releaseInfo ?? detail?.releaseInfo, runtime: meta.runtime ?? detail?.runtime,
                     rating: meta.imdbRating ?? detail?.imdbRating, genres: meta.genres ?? detail?.genres)
                .font(.system(size: 26))
        }
    }

    private var episode: MetaVideo? {
        detail?.videos?.first { $0.id == item.resume?.state.videoId }
    }

    private var synopsis: String? {
        if let upcoming = item.upcoming {
            return [upcoming.video.code, upcoming.video.cleanTitle].compactMap { $0 }.joined(separator: "  ")
        }
        return episode?.overview ?? detail?.description ?? meta.description
    }
}
