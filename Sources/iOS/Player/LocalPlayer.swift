import Foundation
import Observation

/// Lecture d'un fichier téléchargé : tout est déjà sur l'appareil, il n'y a donc
/// ni recherche de source ni séance à mener.
@Observable
@MainActor
final class LocalPlayback: Identifiable {
    nonisolated let id = UUID()
    let item: DownloadItem
    let request: PlaybackRequest
    /// Le fichier n'a pas pu être lu.
    fileprivate(set) var hasFailed = false

    /// Épisodes de la série, pour cocher celui-ci comme vu et passer au suivant.
    @ObservationIgnored fileprivate var videos: [MetaVideo]
    @ObservationIgnored fileprivate var isClosed = false
    @ObservationIgnored fileprivate var reachedCredits = false

    init(item: DownloadItem, request: PlaybackRequest, videos: [MetaVideo]) {
        self.item = item
        self.request = request
        self.videos = videos
    }
}

@Observable
@MainActor
final class LocalPlayer {
    private(set) var current: LocalPlayback?

    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let repository: AddonRepository

    init(downloads: DownloadStore, library: LibraryStore, repository: AddonRepository) {
        self.downloads = downloads
        self.library = library
        self.repository = repository
    }

    /// `resumeMs` : position voulue par la fiche. Sans elle, la plus avancée
    /// entre ce fichier et le compte (on a pu regarder la suite ailleurs).
    func play(_ item: DownloadItem, meta: MetaDetail? = nil, resumeMs: UInt64? = nil) {
        guard item.isPlayable else { return }
        let playback = LocalPlayback(item: item, request: PlaybackRequest(
            url: downloads.localURL(for: item), metaId: item.metaId, type: item.type, name: item.name,
            poster: item.poster, videoId: item.videoId, resumeOffsetMs: resumeMs ?? resumeOffset(item),
            subtitles: downloads.localSubtitle(for: item).map { [$0] } ?? [],
            episodeTitle: item.type == "series" ? item.videoTitle : nil,
            background: meta?.background, logo: meta?.logo,
            range: StreamInfo.range(in: item.streamTitle + " " + item.sourceURL.lastPathComponent)
        ), videos: meta?.videos ?? [])
        current = playback
        if item.type == "series", playback.videos.isEmpty { loadVideos(for: playback) }
    }

    private func resumeOffset(_ item: DownloadItem) -> UInt64 {
        let isFinished = item.durationMs > 0 && Double(item.resumeOffsetMs) >= Double(item.durationMs) * SeriesGuide.creditsThreshold
        let saved = library.item(for: item.metaId)
        let onAccount = saved?.state.videoId == item.videoId ? saved?.resumeMs ?? 0 : 0
        return max(isFinished ? 0 : item.resumeOffsetMs, onAccount)
    }

    /// Lancé depuis « Téléchargements » : la liste des épisodes arrive pendant la
    /// lecture, s'il y a du réseau.
    private func loadVideos(for playback: LocalPlayback) {
        let preview = MetaPreview(id: playback.item.metaId, type: playback.item.type, name: playback.item.name,
                                  poster: playback.item.poster, posterShape: nil, background: nil, description: nil)
        let addons = repository.addons
        Task {
            let model = DetailViewModel()
            await model.loadMeta(preview: preview, addons: addons)
            playback.videos = model.meta?.videos ?? []
        }
    }

    /// Enregistre sur l'appareil, et sur le compte s'il est là. Le lecteur signale
    /// encore sa position en disparaissant : un titre déjà terminé ne doit pas
    /// revenir dans « Reprendre » pour autant.
    func record(_ playback: LocalPlayback, offset: UInt64, duration: UInt64) {
        guard !(playback.isClosed && playback.reachedCredits) else { return }
        playback.reachedCredits = duration > 0 && Double(offset) >= Double(duration) * SeriesGuide.creditsThreshold
        let item = playback.item, videos = playback.videos
        downloads.recordPlaybackProgress(id: item.id, offsetMs: offset, durationMs: duration)
        Task {
            await library.recordProgress(metaId: item.metaId, type: item.type, name: item.name, poster: item.poster,
                                         videoId: item.videoId, timeOffsetMs: offset, durationMs: duration, videos: videos)
        }
        if playback.isClosed { recordFinish(playback) }
    }

    func fail(_ playback: LocalPlayback) { playback.hasFailed = true }

    func close() {
        if let current {
            current.isClosed = true
            if current.reachedCredits { recordFinish(current) }
        }
        current = nil
    }

    /// Sans la liste des épisodes, une série reste sur celui-ci plutôt que de
    /// quitter « Reprendre » alors qu'il y a peut-être une suite.
    private func recordFinish(_ playback: LocalPlayback) {
        let item = playback.item, videos = playback.videos
        guard item.type != "series" || !videos.isEmpty else { return }
        let next = SeriesGuide(videos: videos, state: nil).nextReleased(after: item.videoId)
        Task { await library.finishPlayback(metaId: item.metaId, videoId: item.videoId, next: next) }
    }
}

/// Ce que le lecteur a à l'écran : une séance en ligne, ou un fichier local.
enum Playing: Identifiable {
    case session(PlaybackSession)
    case local(LocalPlayback)

    var id: UUID {
        switch self {
        case .session(let session): return session.id
        case .local(let playback): return playback.id
        }
    }
}

/// Habillage commun aux deux : titre, épisode, images.
@MainActor
struct PlayingInfo {
    let title: String
    let episodeLine: String?
    let backdropURL: URL?
    let logoURL: URL?
    /// Absente hors ligne : ni épisodes, ni sources à proposer.
    let session: PlaybackSession?

    init(_ session: PlaybackSession) {
        title = session.title
        episodeLine = session.episodeLine
        backdropURL = session.meta.backdropURL
        logoURL = session.meta.logoURL
        self.session = session
    }

    init(_ playback: LocalPlayback) {
        title = playback.item.name
        episodeLine = playback.request.episodeTitle
        backdropURL = Artwork.backdrop(id: playback.item.metaId, playback.request.background)
        logoURL = Artwork.logo(id: playback.item.metaId, playback.request.logo)
        session = nil
    }
}
