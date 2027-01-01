import Foundation
import Observation

/// Une séance de lecture, du bouton « Lecture » à la fermeture : cherche les
/// sources, lance la meilleure, passe à la suivante si elle échoue, enchaîne les
/// épisodes et enregistre la progression. L'interface ne fait que l'afficher.
@Observable
@MainActor
final class PlaybackSession: Identifiable {
    enum Phase: Equatable {
        case searching
        case playing
        case failed(Failure)
    }

    enum Failure: Equatable {
        case upcoming(Date)
        case noProvider
        case noSource
        case onlyTorrents
        case allFailed
        case notReady

        /// Des sources existent, mais aucune n'a pu être lue.
        var isAboutSources: Bool { self == .allFailed || self == .notReady }

        var title: String {
            switch self {
            case .upcoming: return "Pas encore disponible"
            case .noProvider: return "Aucun add-on de sources"
            case .noSource: return "Aucune source pour l’instant"
            case .onlyTorrents: return "Sources illisibles ici"
            case .allFailed: return "Lecture impossible"
            case .notReady: return "Sources pas prêtes"
            }
        }

        var message: String {
            switch self {
            case .upcoming(let date):
                return ReleaseLabel.availability(date) + "."
            case .noProvider:
                return "Installe un add-on de sources sur ton compte Stremio (Torrentio avec RealDebrid, par exemple), puis rafraîchis les add-ons dans Réglages."
            case .noSource:
                return "Tes add-ons n’ont rien trouvé pour ce titre. S’il vient de sortir, réessaie dans quelques heures."
            case .onlyTorrents:
                return "Tes add-ons ne proposent que des torrents. Il faut un service debrid (RealDebrid…) pour les lire sur cet appareil."
            case .allFailed:
                return "Les sources essayées n’ont pas répondu. Choisis-en une autre, ou réessaie dans un moment."
            case .notReady:
                return "Ton add-on a envoyé un court message vidéo à la place du titre : fichier en préparation, limite atteinte ou abonnement debrid à renouveler. Essaie une autre source, ou vérifie ton compte debrid."
            }
        }
    }

    /// Nombre de sources essayées d'affilée avant de rendre la main.
    private static let maxAttempts = 4

    let id = UUID()
    let meta: MetaDetail
    private(set) var video: MetaVideo?
    private(set) var phase: Phase = .searching
    private(set) var request: PlaybackRequest?
    private(set) var candidates: [RankedStream] = []
    private(set) var current: RankedStream?
    /// Sous-titres des add-ons : arrivent à part, sans retarder la lecture.
    private(set) var subtitles: [SubtitleItem] = []
    /// Message bref affiché par-dessus l'image (« Source suivante… »).
    private(set) var notice: String?

    @ObservationIgnored private let addons: [InstalledAddon]
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let preferences = PlaybackPreferences()
    @ObservationIgnored private var resumeMs: UInt64
    @ObservationIgnored private var subtitleWork: Task<Void, Never>?
    @ObservationIgnored private var failedIds = Set<String>()
    /// Sources déjà relancées une fois après une coupure en cours de lecture.
    @ObservationIgnored private var retriedIds = Set<String>()
    @ObservationIgnored private var hasPlayedCurrent = false
    @ObservationIgnored private var sawPlaceholder = false
    /// Le compte n'avait pas pu être lu au lancement : une lecture plus avancée
    /// qu'on y découvrirait ensuite ne doit pas être remplacée.
    @ObservationIgnored private let keepsPlace: Bool
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var requestedStream: StreamItem?
    /// Demande au lecteur sa position exacte : il ne l'annonce que toutes les 20 s.
    @ObservationIgnored var askPosition: () -> Void = {}

    init(meta: MetaDetail, video: MetaVideo?, resumeMs: UInt64, stream: StreamItem? = nil,
         addons: [InstalledAddon], library: LibraryStore) {
        self.meta = meta
        self.video = video
        self.resumeMs = resumeMs
        self.requestedStream = stream
        self.addons = addons
        self.library = library
        keepsPlace = !library.isRead(meta.id)
    }

    private var type: String { meta.type ?? "movie" }
    var videoId: String { video?.id ?? meta.id }
    var title: String { meta.name ?? "" }
    var episodeLine: String? {
        video.flatMap { video in video.code.map { "\($0)  \(video.cleanTitle)" } }
    }
    var guide: SeriesGuide {
        SeriesGuide(videos: meta.videos ?? [], state: library.item(for: meta.id)?.state)
    }
    var nextEpisode: MetaVideo? { video.flatMap { guide.nextReleased(after: $0.id) } }
    /// Épisode suivant pas encore sorti, pour annoncer sa date à la fin.
    var upcomingEpisode: MetaVideo? {
        guard let video, let next = guide.following(video.id), next.isUpcoming() else { return nil }
        return next
    }
    var autoPlaysNext: Bool { preferences.autoPlayNext }

    // MARK: - Commandes

    func start() {
        guard work == nil, request == nil else { return }
        search()
    }

    /// Cherche même si le titre est annoncé pour plus tard.
    func searchAnyway() {
        failedIds = []
        retriedIds = []
        search(ignoringRelease: true)
    }

    func play(_ ranked: RankedStream) {
        failedIds.remove(ranked.id)
        askPosition()
        launch(ranked, at: lastOffset ?? resumeMs)
    }

    func play(episode: MetaVideo) {
        recordFinish()
        video = episode
        resumeMs = guide.target?.video.id == episode.id ? guide.target?.resumeMs ?? 0 : 0
        requestedStream = nil
        candidates = []; subtitles = []; failedIds = []; retriedIds = []; lastOffset = nil; reachedCredits = false; current = nil; request = nil
        search()
    }

    func playNextEpisode() {
        if let nextEpisode { play(episode: nextEpisode) }
    }

    func close() {
        work?.cancel()
        subtitleWork?.cancel()
        isClosed = true
        recordFinish()
    }

    // MARK: - Évènements du lecteur

    /// Fin de la vidéo : enchaîne si possible. `false` = plus rien à lire.
    func playerDidEnd() -> Bool {
        guard preferences.autoPlayNext, nextEpisode != nil else { return false }
        playNextEpisode()
        return true
    }

    @ObservationIgnored private var lastOffset: UInt64?
    /// Générique atteint à la dernière position connue.
    @ObservationIgnored private var reachedCredits = false

    func playerDidProgress(videoId: String, offset: UInt64, duration: UInt64) {
        // Le lecteur signale encore sa position en disparaissant, donc après la
        // fermeture : utile en cours de film (au plus près de l'arrêt), mais un
        // titre déjà terminé reviendrait dans « Reprendre ».
        guard videoId == self.videoId, !(isClosed && reachedCredits), !isLive else { return }
        lastOffset = offset
        reachedCredits = duration > 0 && Double(offset) >= Double(duration) * SeriesGuide.creditsThreshold
        hasPlayedCurrent = true
        notice = nil
        Task {
            await library.recordProgress(
                metaId: meta.id, type: type, name: title, poster: meta.poster,
                videoId: videoId, timeOffsetMs: offset, durationMs: duration, videos: meta.videos ?? [],
                keepingPlace: keepsPlace
            )
        }
        if isClosed { recordFinish() }
    }

    /// Une chaîne en direct n'a pas de position à reprendre.
    private var isLive: Bool { type == "tv" }

    /// Message vidéo de l'add-on au lieu du titre (voir `isPlaceholder`).
    func playerDidGetPlaceholder() {
        sawPlaceholder = true
        playerDidFail()
    }

    /// La source a échoué : la suivante prend le relais, à la même position.
    /// Coupée en pleine lecture, la même a droit à un second essai.
    func playerDidFail() {
        guard !isClosed else { return }
        if let current, hasPlayedCurrent, retriedIds.insert(current.id).inserted {
            notice = "La lecture s’est interrompue. Reprise…"
            launch(current, at: lastOffset ?? resumeMs)
            return
        }
        if let current { failedIds.insert(current.id) }
        guard failedIds.count < Self.maxAttempts,
              let next = candidates.first(where: { !failedIds.contains($0.id) && $0.info.isCached != false })
                ?? candidates.first(where: { !failedIds.contains($0.id) }) else {
            request = nil
            phase = .failed(sawPlaceholder ? .notReady : .allFailed)
            return
        }
        notice = "Cette source ne répond pas. Essai de la suivante…"
        launch(next, at: lastOffset ?? resumeMs)
    }

    // MARK: - Recherche

    private func search(ignoringRelease: Bool = false) {
        work?.cancel()
        phase = .searching
        sawPlaceholder = false
        if !ignoringRelease, requestedStream == nil, let date = releaseDate, date > Date() {
            phase = .failed(.upcoming(date))
            return
        }
        work = Task { [weak self] in await self?.resolve() }
    }

    private var releaseDate: Date? { video != nil ? video?.releaseDate : meta.releaseDate }

    private func resolve() async {
        let resolver = StreamResolver(addons: addons)
        loadSubtitles(with: resolver)

        if let requestedStream {
            // Source choisie à la main : on la lance, les autres servent de repli.
            launch(RankedStream(stream: requestedStream, info: StreamInfo(requestedStream)), at: lastOffset ?? resumeMs)
        }

        guard resolver.hasStreamProvider || requestedStream != nil else {
            phase = .failed(.noProvider)
            return
        }

        let ranking = StreamRanking(
            quality: preferences.quality, audioLanguage: preferences.audioLanguage,
            bingeGroup: preferences.sourceFamily(for: meta.id),
            playsDolbyVision: preferences.usesNativeHDR && NativeEngine.decodesDolbyVision
        )
        var sawTorrent = false
        var deadline: Task<Void, Never>?
        for await found in resolver.streams(type: type, id: videoId) {
            if Task.isCancelled { return }
            sawTorrent = sawTorrent || found.contains(where: \.isTorrent)
            candidates = await Task.detached { ranking.rank(found) }.value
            // Une source prête suffit : on n'attend pas indéfiniment les add-ons lents.
            if request == nil, deadline == nil, candidates.contains(where: { $0.info.isCached != false }) {
                deadline = Task { [weak self] in
                    try? await Task.sleep(for: StreamResolver.graceAfterFirstResult)
                    if !Task.isCancelled { self?.launchBest() }
                }
            }
        }
        deadline?.cancel()
        if Task.isCancelled { return }
        if request == nil, phase == .searching {
            if candidates.isEmpty {
                phase = .failed(sawTorrent ? .onlyTorrents : .noSource)
            } else {
                launchBest()
            }
        }
    }

    private func launchBest() {
        guard request == nil, phase == .searching,
              let best = candidates.first(where: { !failedIds.contains($0.id) }) ?? candidates.first else { return }
        launch(best, at: lastOffset ?? resumeMs)
    }

    private func loadSubtitles(with resolver: StreamResolver) {
        subtitleWork?.cancel()
        let type = type, videoId = videoId
        subtitleWork = Task { [weak self] in
            let found = await resolver.subtitles(type: type, id: videoId)
            if !Task.isCancelled { self?.subtitles = found }
        }
    }

    private func launch(_ ranked: RankedStream, at offset: UInt64) {
        guard let url = ranked.stream.playableURL else { return }
        current = ranked
        hasPlayedCurrent = false
        preferences.setSourceFamily(ranked.stream.behaviorHints?.bingeGroup, for: meta.id)
        request = PlaybackRequest(
            url: url, metaId: meta.id, type: type, name: title, poster: meta.poster,
            videoId: videoId, resumeOffsetMs: offset, subtitles: subtitles,
            providerBase: ranked.stream.sourceBase, episodeTitle: episodeLine,
            background: meta.background, logo: meta.logo, expectedMs: expectedMs, range: ranked.info.range
        )
        phase = .playing
    }

    /// Durée attendue : l'annonce, ou celle déjà mesurée pour cette vidéo.
    private var expectedMs: UInt64? {
        let state = library.item(for: meta.id)?.state
        return [DurationLabel.milliseconds(meta.runtime), state?.videoId == videoId ? state?.duration : nil]
            .compactMap { $0 }.max()
    }

    private func recordFinish() {
        let videoId = videoId, next = nextEpisode, metaId = meta.id, library = library
        Task { await library.finishPlayback(metaId: metaId, videoId: videoId, next: next) }
    }
}

/// Point d'entrée unique de la lecture, présenté à la racine de l'app : le
/// lecteur ne dépend plus de l'écran d'où il a été lancé.
@Observable
@MainActor
final class PlaybackCenter {
    var session: PlaybackSession?

    @ObservationIgnored private let addons: AddonRepository
    @ObservationIgnored private let library: LibraryStore
    private let client = AddonClient()

    init(addons: AddonRepository, library: LibraryStore) {
        self.addons = addons
        self.library = library
    }

    func play(_ meta: MetaDetail, video: MetaVideo? = nil, resumeMs: UInt64 = 0, stream: StreamItem? = nil) {
        session = PlaybackSession(meta: meta, video: video, resumeMs: resumeMs, stream: stream,
                                  addons: addons.addons, library: library)
    }

    /// Reprise directe depuis « Reprendre » : la fiche complète est chargée
    /// d'abord, pour connaître les épisodes suivants.
    func resume(_ item: LibraryItem) async {
        let preview = item.asPreview()
        var meta = MetaDetail(from: preview)
        for addon in StreamResolver.providers(of: "meta", type: item.type, id: item.id, in: addons.addons) {
            if let detail = try? await client.meta(base: addon.base, type: item.type, id: item.id) {
                meta = detail
                break
            }
        }
        // Une autre lecture a pu être lancée pendant ce chargement.
        guard !Task.isCancelled, session == nil else { return }
        if item.type == "series" {
            let guide = SeriesGuide(videos: meta.videos ?? [], state: item.state)
            if let current = MetaVideo(inProgress: item.state), !guide.videos.contains(where: { $0.id == current.id }) {
                // Épisode inconnu de cet add-on (autre numérotation) : on le
                // reprend quand même, plutôt que de repartir au premier.
                play(meta, video: current, resumeMs: item.state.timeOffset)
            } else if let target = guide.target {
                play(meta, video: target.video, resumeMs: target.resumeMs)
            }
        } else {
            play(meta, resumeMs: item.resumeMs)
        }
    }

    func close() {
        session?.close()
        session = nil
    }
}
