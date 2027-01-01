import SwiftUI

/// Pont SwiftUI vers le lecteur tactile.
struct PlayerSurface: UIViewControllerRepresentable {
    let info: PlayingInfo
    let request: PlaybackRequest
    let subtitles: [SubtitleItem]
    let events: PlayerEvents
    @Environment(\.metrics) private var metrics

    func makeUIViewController(context: Context) -> TouchPlayerViewController {
        TouchPlayerViewController(info: info, request: request, events: events, metrics: metrics)
    }

    func updateUIViewController(_ controller: TouchPlayerViewController, context: Context) {
        if controller.currentRequest.id != request.id { controller.load(request, info: info) }
        controller.setExternalSubtitles(subtitles)
    }

    static func dismantleUIViewController(_ controller: TouchPlayerViewController, coordinator: ()) {
        controller.shutDown()
    }
}

/// Lecteur iPhone et iPad.
///
/// - toucher : affiche ou masque les commandes ;
/// - double toucher à gauche ou à droite : −10 s / +10 s, puis chaque toucher
///   suivant du même côté s'additionne ;
/// - barre de temps : se tire de n'importe où, avec l'heure visée en grand.
final class TouchPlayerViewController: PlayerCoreController {
    private static let skipStep = 10
    private static let nextEpisodeWindow: UInt64 = 20_000

    private let overlay = PlayerOverlayModel()
    private let metrics: Metrics
    private var hideWork: DispatchWorkItem?
    private var skipResetWork: DispatchWorkItem?
    private var pendingTap: (side: Int, work: DispatchWorkItem)?
    private var scrubOrigin: UInt64 = 0
    private var nextDismissed = false

    private var session: PlaybackSession? { overlay.info.session }

    init(info: PlayingInfo, request: PlaybackRequest, events: PlayerEvents, metrics: Metrics) {
        self.metrics = metrics
        overlay.info = info
        super.init(request: request, events: events)
        info.session?.askPosition = { [weak self] in self?.reportProgress() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non supporté") }

    func load(_ request: PlaybackRequest, info: PlayingInfo) {
        overlay.info = info
        loadAndPlay(request)
    }

    // MARK: - Installation

    override func setupControls() {
        spinner.removeFromSuperview()       // l'attente est dessinée par l'interface
        let host = UIHostingController(rootView: AnyView(
            PlayerOverlay(model: overlay, tracks: trackController, commands: commands).environment(\.metrics, metrics)
                .tint(.brandSoft)
        ))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    private var commands: PlayerCommands {
        PlayerCommands(
            close: { [weak self] in self?.close() },
            togglePlay: { [weak self] in self?.toggle() },
            skip: { [weak self] in self?.skipOnce($0) },
            tap: { [weak self] in self?.tapped(side: $0) },
            scrubBegan: { [weak self] in self?.beginScrub() },
            scrubMoved: { [weak self] in self?.moveScrub(by: $0) },
            scrubEnded: { [weak self] in self?.endScrub(at: $0) },
            restart: { [weak self] in self?.seek(toMs: 0); self?.scheduleHide() },
            next: { [weak self] in self?.session?.playNextEpisode() },
            dismissNext: { [weak self] in self?.dismissNext() },
            open: { [weak self] in self?.open($0) },
            closePanel: { [weak self] in self?.closePanel() }
        )
    }

    /// Sans cela la vidéo continuerait à défiler, muette, derrière l'écran éteint.
    @objc private func didEnterBackground() {
        // Le lecteur d'Apple s'occupe lui-même d'une vidéo encore en ouverture.
        guard hasRenderedFirstFrame || !isNative else { return }
        if isPlaying { togglePlayPause() } else { reportProgress() }
    }

    private func close() {
        shutDown()
        events.onClose()
    }

    // MARK: - Commandes

    private func showControls() {
        guard overlay.isReady else { return }
        overlay.showsControls = true
        scheduleHide()
    }

    private func hideControls() {
        hideWork?.cancel()
        overlay.showsControls = false
    }

    /// Les commandes s'effacent seules pendant la lecture, jamais en pause.
    private func scheduleHide() {
        hideWork?.cancel()
        guard overlay.showsControls, overlay.panel == nil, overlay.isPlaying, !UIAccessibility.isVoiceOverRunning else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.overlay.scrubMs == nil, self.overlay.panel == nil, self.overlay.isPlaying else { return }
            self.overlay.showsControls = false
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    private func toggle() {
        togglePlayPause()
        showControls()
    }

    private func open(_ panel: PlayerOverlayModel.Panel) {
        if panel == .tracks { buildTracks() }
        hideWork?.cancel()
        overlay.panel = panel
    }

    private func closePanel() {
        overlay.panel = nil
        scheduleHide()
    }

    private func dismissNext() {
        nextDismissed = true
        overlay.nextCountdown = nil
    }

    // MARK: - Touchers

    /// `side` : −1 à gauche, 1 à droite, 0 au centre.
    private func tapped(side: Int) {
        guard overlay.isReady else { return }
        // Une série de sauts est lancée : chaque toucher en ajoute un.
        if overlay.skipSeconds != 0, side != 0 { return skipOnce(side) }
        if let pending = pendingTap {
            pending.work.cancel()
            pendingTap = nil
            if side != 0, pending.side == side { return skipOnce(side) }
        }
        guard side != 0 else { return toggleControls() }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingTap = nil
            self?.toggleControls()
        }
        pendingTap = (side, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

    private func toggleControls() {
        if overlay.showsControls { hideControls() } else { showControls() }
    }

    private func skipOnce(_ direction: Int) {
        if overlay.skipSeconds * direction < 0 { overlay.skipSeconds = 0 }
        overlay.skipSeconds += direction * Self.skipStep
        skip(direction * Self.skipStep)
        skipResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.overlay.skipSeconds = 0 }
        skipResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        scheduleHide()
    }

    // MARK: - Barre de temps

    private func beginScrub() {
        guard durationMs > 0 else { return }
        hideWork?.cancel()
        scrubOrigin = positionMs
        overlay.scrubMs = positionMs
    }

    /// `fraction` : part de la barre parcourue depuis le début du geste.
    private func moveScrub(by fraction: Double) {
        guard overlay.scrubMs != nil else { return }
        setScrub(Double(scrubOrigin) + fraction * Double(durationMs))
    }

    /// `tapRatio` : position touchée, si le doigt n'a pas glissé.
    private func endScrub(at tapRatio: Double?) {
        if let tapRatio, overlay.scrubMs != nil { setScrub(tapRatio * Double(durationMs)) }
        if let target = overlay.scrubMs { seek(toMs: target) }
        overlay.scrubMs = nil
        scheduleHide()
    }

    private func setScrub(_ value: Double) {
        let limit = Double(durationMs > 2000 ? durationMs - 2000 : durationMs)
        overlay.scrubMs = UInt64(min(max(0, value), limit))
    }

    // MARK: - Évènements du cœur de lecture

    override func onLoadNewRequest(_ request: PlaybackRequest) {
        hideWork?.cancel()
        overlay.isReady = false
        overlay.showsControls = false
        overlay.panel = nil
        overlay.scrubMs = nil
        overlay.nextCountdown = nil
        overlay.showsUpcomingNotice = false
        overlay.positionMs = request.resumeOffsetMs
        overlay.durationMs = 0
        nextDismissed = false
    }

    override func onRenderedFirstFrame() {
        overlay.isReady = true
        overlay.isPlaying = true
        showControls()
    }

    override func onPlaybackStateChanged(isPlaying: Bool) {
        overlay.isPlaying = isPlaying
        if isPlaying { scheduleHide() } else { hideWork?.cancel() }
    }

    override func onBufferingChanged(isBuffering: Bool) {
        if overlay.isBuffering != isBuffering { overlay.isBuffering = isBuffering }
    }

    override func onTimeUpdate(currentMs: UInt64, durationMs: UInt64, position: Float) {
        overlay.positionMs = currentMs
        overlay.durationMs = durationMs
        let remaining = durationMs > currentMs ? durationMs - currentMs : 0
        let isNearEnd = durationMs > 120_000 && remaining > 0 && remaining <= Self.nextEpisodeWindow
        let countdown = isNearEnd && !nextDismissed && session?.autoPlaysNext == true && session?.nextEpisode != nil
            ? Int((remaining + 999) / 1000) : nil
        if overlay.nextCountdown != countdown { overlay.nextCountdown = countdown }
        let notice = isNearEnd && session?.upcomingEpisode != nil
        if overlay.showsUpcomingNotice != notice { overlay.showsUpcomingNotice = notice }
    }
}
