import UIKit
import SwiftUI
#if os(tvOS)
import TVVLCKit
#else
import MobileVLCKit
#endif

/// Cœur de lecture VLC **partagé** (tvOS + iOS).
///
/// Encapsule tout ce qui est indépendant de la plateforme : le player libVLC,
/// la reprise à la position sauvegardée, les pistes audio (doublage) et
/// sous-titres (embarqués + externes), l'application des préférences persistées
/// et la remontée throttlée de progression.
///
/// Les sous-classes fournissent uniquement l'**habillage des contrôles** :
/// - tvOS : télécommande (`pressesBegan`) + overlay statique ;
/// - iOS : gestes tactiles + barre de lecture (scrubber, boutons).
///
/// L'import VLCKit est conditionnel : `TVVLCKit` sur tvOS, `MobileVLCKit` sur
/// iOS. Les deux exposent une API `VLCMediaPlayer` identique.
class VLCPlayerCoreController: UIViewController, VLCMediaPlayerDelegate {
    private(set) var currentRequest: PlaybackRequest
    let events: PlayerEvents
    private let prefs = PlaybackPreferences()

    // Options libVLC d'init :
    // - taille des sous-titres depuis les réglages (défaut ~65 %) ;
    // - `--no-mouse-events` : sinon la vout iOS installe son propre
    //   UITapGestureRecognizer sur la superview du drawable (notre vue racine)
    //   dès la première image rendue, qui gagne l'arbitrage des gestes et
    //   avale tous les taps — impossible de réafficher les contrôles.
    let player = VLCMediaPlayer(options: [
        "--sub-text-scale=\(PlaybackPreferences().subtitleScale)",
        "--no-mouse-events",
    ])
    let videoView = UIView()
    let spinner = UIActivityIndicatorView(style: .large)
    let trackController = TrackController()

    private var didResume = false
    private(set) var hasRenderedFirstFrame = false
    private var didApplyPrefs = false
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
    /// Piste VLC créée pour chaque sous-titre externe déjà chargé.
    private var externalTracks: [String: Int32] = [:]
    private var loadingExternal: (id: String, known: Set<Int32>)?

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
        player.delegate = nil
        player.stop()
    }

    private var isShutDown = false

    private func setupVideo() {
        videoView.frame = view.bounds
        videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoView.backgroundColor = .black
        view.addSubview(videoView)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .white
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        spinner.startAnimating()

        player.drawable = videoView
        player.delegate = self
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
        externalTracks = [:]
        loadingExternal = nil
        onLoadNewRequest(request)
        let media = VLCMedia(url: request.url)
        media.addOption(":network-caching=1500")
        player.media = media
        player.play()
        spinner.startAnimating()
    }

    func togglePlayPause() {
        if player.isPlaying {
            player.pause()
            reportProgress()
        } else {
            player.play()
        }
        onPlaybackStateChanged(isPlaying: player.isPlaying)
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
            self.player.time = VLCTime(int: Int32(clamping: target))
            // La position annoncée par VLC met un instant à suivre, et ne bouge
            // pas du tout en pause : la cible reste la référence jusqu'à la
            // première annonce qui suit (voir `mediaPlayerTimeChanged`).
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

    var isPlaying: Bool { player.isPlaying }

    // MARK: - Menu pistes (audio / sous-titres)

    /// Construit la liste des pistes (audio + sous-titres intégrés + externes)
    /// et câble les actions VLC, avant d'ouvrir le panneau.
    func buildTracks() {
        let trackLanguage = trackLanguages()

        let audioNames = (player.audioTrackNames as? [String]) ?? []
        let audioIndexes = (player.audioTrackIndexes as? [NSNumber]) ?? []
        trackController.audioOptions = zip(audioNames, audioIndexes).enumerated().map { offset, pair in
            let id = pair.1.int32Value
            let label = trackLanguage[id].map(LanguageNames.display) ?? trackLabel(pair.0, index: offset)
            return AudioOption(id: id, label: label)
        }
        trackController.currentAudioId = player.currentAudioTrackIndex

        settleExternalTrack()
        let externalIndexes = Set(externalTracks.values)
        var subtitles: [SubtitleOption] = [SubtitleOption(id: "off", language: TrackController.off, source: "", kind: .off)]
        let subNames = (player.videoSubTitlesNames as? [String]) ?? []
        let subIndexes = (player.videoSubTitlesIndexes as? [NSNumber]) ?? []
        for (offset, pair) in zip(subNames, subIndexes).enumerated()
        where pair.1.int32Value >= 0 && !externalIndexes.contains(pair.1.int32Value) {
            let id = pair.1.int32Value
            let language = trackLanguage[id].map(LanguageNames.display)
            subtitles.append(SubtitleOption(
                id: "emb\(id)",
                language: language ?? "Intégrés",
                source: language == nil ? "Piste \(offset + 1)" : "Intégré",
                kind: .embedded(id)
            ))
        }
        for subtitle in externalSubtitles {
            guard let url = URL(string: subtitle.url) else { continue }
            subtitles.append(SubtitleOption(
                id: Self.externalId(url),
                language: subtitle.displayLanguage,
                source: "OpenSubtitles",
                kind: .external(url)
            ))
        }
        trackController.subtitleOptions = subtitles
        let current = player.currentVideoSubTitleIndex
        trackController.currentSubtitleId = current == -1
            ? "off" : externalTracks.first { $0.value == current }?.key ?? "emb\(current)"
        trackController.subtitleDelayMs = Int(player.currentVideoSubTitleDelay / 1000)

        trackController.selectAudio = { [weak self] index in
            guard let self else { return }
            self.player.currentAudioTrackIndex = index
            self.prefs.audioLanguage = self.trackController.audioOptions.first { $0.id == index }?.label
        }
        trackController.selectSubtitle = { [weak self] option in
            guard let self else { return }
            switch option.kind {
            case .off: self.player.currentVideoSubTitleIndex = -1
            case .embedded(let index): self.player.currentVideoSubTitleIndex = index
            case .external(let url): self.selectExternalSubtitle(url)
            }
            self.prefs.subtitleLanguage = option.language
        }
        trackController.setDelay = { [weak self] milliseconds in
            self?.player.currentVideoSubTitleDelay = milliseconds * 1000
        }
    }

    private static func externalId(_ url: URL) -> String { "ext\(url.absoluteString)" }

    /// Affiche un sous-titre externe ; s'il a déjà été chargé, réutilise sa piste.
    private func selectExternalSubtitle(_ url: URL) {
        settleExternalTrack()
        let id = Self.externalId(url)
        if let track = externalTracks[id] {
            player.currentVideoSubTitleIndex = track
            return
        }
        loadingExternal = (id, subtitleIndexes)
        player.addPlaybackSlave(url, type: .subtitle, enforce: true)
    }

    /// Associe la piste apparue depuis le dernier ajout au sous-titre demandé.
    private func settleExternalTrack() {
        guard let loadingExternal else { return }
        if let added = subtitleIndexes.subtracting(loadingExternal.known).max() {
            externalTracks[loadingExternal.id] = added
            self.loadingExternal = nil
        }
    }

    private var subtitleIndexes: Set<Int32> {
        Set(((player.videoSubTitlesIndexes as? [NSNumber]) ?? []).map(\.int32Value).filter { $0 >= 0 })
    }

    /// Les sous-titres des add-ons sont arrivés (éventuellement en cours de lecture).
    func setExternalSubtitles(_ subtitles: [SubtitleItem]) {
        guard subtitles.map(\.url) != externalSubtitles.map(\.url) else { return }
        externalSubtitles = subtitles
        if didApplyPrefs { applyPreferredSubtitle() }
    }

    /// Langue réelle de chaque piste (id → langue) via les métadonnées du média.
    private func trackLanguages() -> [Int32: String] {
        var map: [Int32: String] = [:]
        for info in (player.media?.tracksInformation as? [[String: Any]]) ?? [] {
            guard let id = (info[VLCMediaTracksInformationId] as? NSNumber)?.int32Value,
                  let lang = info[VLCMediaTracksInformationLanguage] as? String,
                  !lang.isEmpty else { continue }
            map[id] = lang
        }
        return map
    }

    /// Réapplique la langue audio / sous-titres préférée (persistée) une fois la
    /// lecture démarrée.
    private func applyPreferredTracks() {
        let langs = trackLanguages()
        if let preferred = prefs.audioLanguage {
            let indexes = (player.audioTrackIndexes as? [NSNumber]) ?? []
            if let match = indexes.first(where: { langs[$0.int32Value].map(LanguageNames.display) == preferred }) {
                player.currentAudioTrackIndex = match.int32Value
            }
        }
        applyPreferredSubtitle()
    }

    private func applyPreferredSubtitle() {
        let langs = trackLanguages()
        guard let preferred = prefs.subtitleLanguage else { return }
        if preferred == TrackController.off {
            player.currentVideoSubTitleIndex = -1
            return
        }
        let indexes = (player.videoSubTitlesIndexes as? [NSNumber]) ?? []
        if let match = indexes.first(where: { $0.int32Value >= 0 && langs[$0.int32Value].map(LanguageNames.display) == preferred }) {
            player.currentVideoSubTitleIndex = match.int32Value
        } else if let external = externalSubtitles.first(where: { $0.displayLanguage == preferred }),
                  let url = URL(string: external.url) {
            selectExternalSubtitle(url)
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

    private var currentMs: UInt64 { UInt64(max(0, player.time.intValue)) }
    /// Position à afficher et à enregistrer : la cible d'un saut en cours, sinon
    /// celle de la vidéo.
    var positionMs: UInt64 { pendingSeekMs ?? currentMs }
    var durationMs: UInt64 { UInt64(max(0, player.media?.length.intValue ?? 0)) }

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

    // MARK: - VLCMediaPlayerDelegate

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        guard !isRejected else { return }
        switch player.state {
        case .buffering, .opening:
            if !hasRenderedFirstFrame { spinner.startAnimating() }
            onBufferingChanged(isBuffering: true)
        case .playing:
            if !didResume, currentRequest.resumeOffsetMs > 0 {
                didResume = true
                move(toMs: currentRequest.resumeOffsetMs)
            }
            if !didApplyPrefs {
                didApplyPrefs = true
                applyPreferredTracks()
            }
            onPlaybackStateChanged(isPlaying: true)
        case .paused:
            onPlaybackStateChanged(isPlaying: false)
        case .error:
            spinner.stopAnimating(); events.onFailed()
        case .ended:
            spinner.stopAnimating()
            if rejectsPlaceholder() {
                return
            } else if !hasRenderedFirstFrame {
                events.onFailed()           // rien montré : la source a échoué
            } else if wasCutShort {
                // VLC annonce aussi la « fin » quand le réseau lâche : la
                // position est gardée, et la lecture reprend ailleurs.
                if isPositionTrusted { events.onProgress(currentRequest.videoId, lastKnownMs, durationMs) }
                events.onFailed()
            } else {
                reportEnd(); events.onEnded()
            }
        case .stopped:
            spinner.stopAnimating()
        default:
            break
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        guard !isRejected else { return }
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
