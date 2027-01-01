import UIKit

/// Cœur de lecture partagé (Apple TV, iPhone, iPad) : tout ce qui ne dépend ni de
/// l'appareil ni du moteur. Choix du moteur et repli de l'un sur l'autre, reprise
/// à la bonne position, langues préférées, progression, fin et pannes.
///
/// Les sous-classes n'apportent que les commandes : télécommande d'un côté,
/// gestes de l'autre.
class PlayerCoreController: UIViewController {
    private(set) var currentRequest: PlaybackRequest
    let events: PlayerEvents
    private let prefs = PlaybackPreferences()

    /// Moteur qui lit presque tout, et moteur réservé à certaines vidéos.
    var makeUniversal: () -> PlayerEngine = { VLCEngine() }
    var makeNative: (PlaybackRequest) -> PlayerEngine? = { NativeEngine.suits($0) ? NativeEngine() : nil }
    private lazy var engine: PlayerEngine = makeUniversal()
    private(set) var isNative = false

    let spinner = UIActivityIndicatorView(style: .large)
    let trackController = TrackController()

    private var didResume = false
    private(set) var hasRenderedFirstFrame = false
    private var didApplyPrefs = false
    /// Piste son à retrouver en passant d'un moteur à l'autre : ils les numérotent
    /// chacun à leur façon, mais dans le même ordre.
    private var wantedAudio: (rank: Int, language: String?)?
    private var lastReportedMs: UInt64 = 0
    /// Dernière position réelle : en fin de média, VLC remet la sienne à zéro.
    private var lastKnownMs: UInt64 = 0
    /// Faux tant que la reprise demandée n'est pas atteinte : sur une source qui
    /// ne sait pas se déplacer, VLC ignore le saut sans le dire, et enregistrer
    /// les premières secondes effacerait la vraie position.
    private var isPositionTrusted = true
    private var isRejected = false

    /// Cible d'un saut en attente : plusieurs appuis rapprochés s'additionnent,
    /// puis un seul déplacement part vers le réseau.
    private(set) var pendingSeekMs: UInt64?
    private var seekWork: DispatchWorkItem?
    /// Vrai tant que VLC peut encore annoncer l'ancienne position.
    private var isSeekSettling = false

    /// Sous-titres des add-ons. Ils peuvent arriver après le début de la lecture.
    private var externalSubtitles: [SubtitleItem] = []

    init(request: PlaybackRequest, events: PlayerEvents) {
        self.currentRequest = request
        self.events = events
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non supporté") }

    // MARK: - Cycle de vie

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupVideo()
        setupControls()
        loadAndPlay(currentRequest)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Sans cela, l'économiseur d'écran se lance en plein film.
        UIApplication.shared.isIdleTimerDisabled = true
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
        shutDown()
    }

    /// Enregistre la position puis arrête tout. Sans effet au second appel.
    func shutDown() {
        guard !isShutDown else { return }
        reportProgress()
        isShutDown = true
        seekWork?.cancel()
        engine.stop()
    }

    private var isShutDown = false

    private func setupVideo() {
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .white
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        spinner.startAnimating()
        install(engine)
    }

    private func install(_ next: PlayerEngine) {
        if engine !== next {
            if let current = engine as? NativeEngine, let next = next as? NativeEngine { current.handOverDisplay(to: next) }
            engine.stop()
            engine.view.removeFromSuperview()
            engine = next
        }
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(next.view, at: 0)
        next.onEvent = { [weak self] in self?.handle($0) }
    }

    // MARK: - Hooks à surcharger par la plateforme

    /// Construit l'overlay de contrôles (télécommande sur tvOS, tactile sur iOS).
    func setupControls() {}

    /// Appelé à chaque tick de temps : la sous-classe met à jour scrubber/labels.
    func onTimeUpdate(currentMs: UInt64, durationMs: UInt64, position: Float) {}

    /// Appelé une fois la première image rendue (spinner masqué).
    func onRenderedFirstFrame() {}

    /// Appelé quand l'état lecture/pause change (mise à jour de l'icône ⏯).
    func onPlaybackStateChanged(isPlaying: Bool) {}

    /// Appelé au chargement d'une nouvelle requête (titre, bouton « suivant »…).
    func onLoadNewRequest(_ request: PlaybackRequest) {}

    /// Appelé quand le flux s'interrompt pour charger, puis quand il repart.
    func onBufferingChanged(isBuffering: Bool) {}

    // MARK: - Intentions (déclenchées par les contrôles de la sous-classe)

    /// Charge et lit une requête (épisode courant ou suivant).
    func loadAndPlay(_ request: PlaybackRequest) {
        wantedAudio = nil
        if let native = makeNative(request) {
            load(request, with: native, isNative: true)
        } else {
            load(request, with: isNative ? makeUniversal() : engine, isNative: false)
        }
    }

    private func load(_ request: PlaybackRequest, with next: PlayerEngine, isNative: Bool) {
        install(next)
        self.isNative = isNative
        currentRequest = request
        didResume = false
        hasRenderedFirstFrame = false
        didApplyPrefs = false
        lastReportedMs = 0
        lastKnownMs = 0
        isPositionTrusted = request.resumeOffsetMs == 0
        isRejected = false
        pendingSeekMs = nil
        isSeekSettling = false
        seekWork?.cancel()
        externalSubtitles = request.subtitles
        onLoadNewRequest(request)
        spinner.startAnimating()
        engine.load(request)
    }

    /// L'autre moteur prend la suite, là où en est la vidéo.
    private func continueWithUniversal() {
        var request = currentRequest
        if hasRenderedFirstFrame, isPositionTrusted { request.resumeOffsetMs = pendingSeekMs ?? lastKnownMs }
        let arrived = externalSubtitles
        load(request, with: makeUniversal(), isNative: false)
        externalSubtitles = arrived
    }

    func togglePlayPause() {
        if engine.isPlaying {
            engine.pause()
            reportProgress()
        } else {
            engine.play()
        }
        onPlaybackStateChanged(isPlaying: engine.isPlaying)
    }

    /// Saute de `seconds` (négatif = recule). Les appuis rapprochés s'additionnent.
    func skip(_ seconds: Int) {
        let origin = Int64(positionMs)
        let limit = durationMs > 2000 ? Int64(durationMs) - 2000 : Int64.max
        seek(toMs: UInt64(min(max(0, origin + Int64(seconds) * 1000), limit)), delay: 0.35)
    }

    /// Va à une position choisie par la personne, après un court délai pour
    /// grouper les demandes.
    func seek(toMs target: UInt64, delay: TimeInterval = 0) {
        isPositionTrusted = true
        move(toMs: target, delay: delay)
    }

    private func move(toMs target: UInt64, delay: TimeInterval = 0) {
        pendingSeekMs = target
        isSeekSettling = true
        seekWork?.cancel()
        lastKnownMs = target
        onTimeUpdate(currentMs: target, durationMs: durationMs, position: ratio(of: target))
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isShutDown else { return }
            self.engine.seek(toMs: target)
            // La position annoncée met un instant à suivre, et ne bouge
            // pas du tout en pause : la cible reste la référence jusqu'à la
            // première annonce qui suit (voir `timeChanged`).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                if self?.pendingSeekMs == target { self?.isSeekSettling = false }
            }
        }
        seekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func seek(toPosition position: Float) {
        guard durationMs > 0 else { return }
        seek(toMs: UInt64(Double(max(0, min(1, position))) * Double(durationMs)))
    }

    private func ratio(of ms: UInt64) -> Float {
        durationMs > 0 ? Float(Double(ms) / Double(durationMs)) : 0
    }

    var isPlaying: Bool { engine.isPlaying }

    // MARK: - Menu pistes (audio / sous-titres)

    /// Liste les pistes et branche les actions, avant d'ouvrir le panneau.
    func buildTracks() {
        trackController.audioOptions = engine.audioTracks.enumerated().map { offset, track in
            AudioOption(id: track.id, label: track.language ?? trackLabel(track.name ?? "", index: offset))
        }
        trackController.currentAudioId = engine.currentAudioId

        var subtitles = [SubtitleOption(id: Self.id(of: .off), language: TrackController.off, source: "", kind: .off)]
        for (offset, track) in engine.subtitleTracks.enumerated() {
            subtitles.append(SubtitleOption(
                id: Self.id(of: .embedded(track.id)),
                language: track.language ?? "Intégrés",
                source: track.isForced ? "Passages étrangers" : track.language == nil ? "Piste \(offset + 1)" : "Intégré",
                kind: .embedded(track.id)
            ))
        }
        for subtitle in externalSubtitles {
            guard let url = URL(string: subtitle.url) else { continue }
            subtitles.append(SubtitleOption(
                id: Self.id(of: .external(url)),
                language: subtitle.displayLanguage,
                source: "OpenSubtitles",
                kind: .external(url)
            ))
        }
        trackController.subtitleOptions = subtitles
        trackController.currentSubtitleId = Self.id(of: engine.currentSubtitle)
        trackController.subtitleDelayMs = engine.subtitleDelayMs

        trackController.selectAudio = { [weak self] id in
            guard let self else { return }
            self.engine.selectAudio(id)
            self.prefs.audioLanguage = self.trackController.audioOptions.first { $0.id == id }?.label
        }
        trackController.selectSubtitle = { [weak self] option in
            guard let self else { return }
            self.engine.selectSubtitle(option.kind)
            self.prefs.subtitleLanguage = option.language
        }
        trackController.setDelay = { [weak self] in self?.engine.subtitleDelayMs = $0 }
    }

    private static func id(of kind: SubtitleOption.Kind) -> String {
        switch kind {
        case .off: return "off"
        case .embedded(let track): return "emb\(track)"
        case .external(let url): return "ext\(url.absoluteString)"
        }
    }

    /// Les sous-titres des add-ons sont arrivés (éventuellement en cours de lecture).
    func setExternalSubtitles(_ subtitles: [SubtitleItem]) {
        guard subtitles.map(\.url) != externalSubtitles.map(\.url) else { return }
        externalSubtitles = subtitles
        if didApplyPrefs { applyPreferredSubtitle() }
    }

    /// Sans la ligne « désactivé » que VLC met en tête.
    private var audioTracks: [EngineTrack] { engine.audioTracks.filter { $0.id >= 0 } }

    /// Remet les langues choisies la dernière fois, une fois la lecture démarrée.
    private func applyPreferredTracks() {
        let tracks = audioTracks
        if let wanted = wantedAudio, tracks.indices.contains(wanted.rank), tracks[wanted.rank].language == wanted.language {
            engine.selectAudio(tracks[wanted.rank].id)
        } else if let preferred = prefs.audioLanguage,
           // Entre plusieurs pistes de cette langue, le lecteur d'Apple a déjà
           // choisi la bonne ; VLC, lui, préfère parfois un commentaire au film.
           !isNative || tracks.first(where: { $0.id == engine.currentAudioId })?.language != preferred,
           let match = tracks.first(where: { $0.language == preferred }) {
            engine.selectAudio(match.id)
        }
        wantedAudio = nil
        applyPreferredSubtitle()
    }

    private func applyPreferredSubtitle() {
        guard let preferred = prefs.subtitleLanguage else { return }
        if preferred == TrackController.off {
            engine.selectSubtitle(.off)
        } else if let match = engine.subtitleTracks.first(where: { $0.language == preferred }) {
            engine.selectSubtitle(.embedded(match.id))
        } else if let external = externalSubtitles.first(where: { $0.displayLanguage == preferred }),
                  let url = URL(string: external.url) {
            engine.selectSubtitle(.external(url))
        }
    }

    private func isGenericName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.lowercased().hasPrefix("track")
    }

    private func trackLabel(_ name: String, index: Int) -> String {
        isGenericName(name) ? "Piste \(index + 1)" : LanguageNames.display(name)
    }

    // MARK: - Progression

    private var currentMs: UInt64 { engine.currentMs }
    /// Position à afficher et à enregistrer : la cible d'un saut en cours, sinon
    /// celle de la vidéo.
    var positionMs: UInt64 { pendingSeekMs ?? currentMs }
    var durationMs: UInt64 { engine.durationMs }

    func reportProgress() {
        let time = positionMs
        guard time > 0, !isShutDown, !isRejected, isPositionTrusted else { return }
        lastReportedMs = time
        events.onProgress(currentRequest.videoId, time, durationMs)
    }

    /// Formatage `h:mm:ss` / `mm:ss` d'une durée en millisecondes.
    func format(ms: UInt64) -> String {
        let totalSeconds = Int(ms / 1000)
        let h = totalSeconds / 3600, m = (totalSeconds % 3600) / 60, s = totalSeconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    // MARK: - Évènements du moteur

    private func handle(_ event: PlayerEngineEvent) {
        guard !isRejected, !isShutDown else { return }
        switch event {
        case .buffering:
            if !hasRenderedFirstFrame { spinner.startAnimating() }
            onBufferingChanged(isBuffering: true)
        case .playing:
            if !didResume, currentRequest.resumeOffsetMs > 0 {
                didResume = true
                if !engine.startsAtResumePoint { move(toMs: currentRequest.resumeOffsetMs) }
            }
            if !didApplyPrefs {
                didApplyPrefs = true
                applyPreferredTracks()
            }
            onPlaybackStateChanged(isPlaying: true)
        case .paused:
            onPlaybackStateChanged(isPlaying: false)
        case .time:
            timeChanged()
        case .failed(let canTryOther):
            // Après la première image, la séance rouvre d'elle-même la source là où
            // elle s'est arrêtée. Un fichier téléchargé n'a pas de séance.
            if canTryOther, isNative, !hasRenderedFirstFrame || currentRequest.url.isFileURL {
                continueWithUniversal()
            } else {
                spinner.stopAnimating()
                reportLastKnown()
                events.onFailed()
            }
        case .needsOther(let audioId):
            reportProgress()
            wantedAudio = audioTracks.firstIndex { $0.id == audioId }.map { ($0, audioTracks[$0].language) }
            continueWithUniversal()
        case .ended:
            spinner.stopAnimating()
            if rejectsPlaceholder() {
                return
            } else if !hasRenderedFirstFrame {
                events.onFailed()           // rien montré : la source a échoué
            } else if wasCutShort {
                // VLC annonce aussi la « fin » quand le réseau lâche : la
                // position est gardée, et la lecture reprend ailleurs.
                reportLastKnown()
                events.onFailed()
            } else {
                reportEnd(); events.onEnded()
            }
        case .stopped:
            spinner.stopAnimating()
        }
    }

    private func timeChanged() {
        // Deux secondes de recul : certains flux annoncent d'abord une durée trop courte.
        if currentMs > 2_000, rejectsPlaceholder() { return }
        if currentMs > 0, !hasRenderedFirstFrame {
            hasRenderedFirstFrame = true
            spinner.stopAnimating()
            onRenderedFirstFrame()
        }
        onBufferingChanged(isBuffering: false)
        if pendingSeekMs != nil, !isSeekSettling { pendingSeekMs = nil }
        if positionMs > 0 { lastKnownMs = positionMs }
        if pendingSeekMs == nil, currentMs + 15_000 >= currentRequest.resumeOffsetMs { isPositionTrusted = true }
        onTimeUpdate(currentMs: positionMs, durationMs: durationMs, position: ratio(of: positionMs))
        if abs(Int64(positionMs) - Int64(lastReportedMs)) > 20_000 { reportProgress() }
    }

    /// La source lâche : la suivante reprend là où l'image s'est arrêtée.
    private func reportLastKnown() {
        guard hasRenderedFirstFrame, isPositionTrusted, lastKnownMs > 0 else { return }
        events.onProgress(currentRequest.videoId, lastKnownMs, durationMs)
    }

    private func rejectsPlaceholder() -> Bool {
        guard currentRequest.isPlaceholder(durationMs: durationMs) else { return false }
        isRejected = true
        (events.onPlaceholder ?? events.onFailed)()
        return true
    }

    /// Durée inconnue : on ne peut pas affirmer que c'est fini.
    private var wasCutShort: Bool {
        let total = durationMs > 0 ? durationMs : currentRequest.expectedMs ?? .max
        return Double(lastKnownMs) < Double(total) * SeriesGuide.creditsThreshold
    }

    /// La dernière position date d'un peu avant la fin : on enregistre la durée.
    private func reportEnd() {
        let end = durationMs > 0 ? durationMs : lastKnownMs
        guard end > 0, isPositionTrusted else { return }
        events.onProgress(currentRequest.videoId, end, end)
    }
}

/// Ce que le lecteur signale à la séance de lecture.
struct PlayerEvents {
    var onProgress: (_ videoId: String, _ offsetMs: UInt64, _ durationMs: UInt64) -> Void = { _, _, _ in }
    var onEnded: () -> Void = {}
    var onFailed: () -> Void = {}
    /// Vidéo d'information à la place du titre. Sans réponse : compte comme un échec.
    var onPlaceholder: (() -> Void)?
    var onClose: () -> Void = {}
}
