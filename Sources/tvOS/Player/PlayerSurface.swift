import SwiftUI

/// Pont SwiftUI vers le lecteur piloté à la télécommande.
struct PlayerSurface: UIViewControllerRepresentable {
    let session: PlaybackSession
    let request: PlaybackRequest
    let subtitles: [SubtitleItem]
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> TVPlayerViewController {
        TVPlayerViewController(session: session, request: request, onClose: onClose)
    }

    func updateUIViewController(_ controller: TVPlayerViewController, context: Context) {
        if controller.currentRequest.id != request.id { controller.loadAndPlay(request) }
        controller.setExternalSubtitles(subtitles)
    }

    static func dismantleUIViewController(_ controller: TVPlayerViewController, coordinator: ()) {
        controller.shutDown()
    }
}

/// Lecteur Apple TV.
///
/// Télécommande :
/// - clic ou ⏯ : pause / lecture ;
/// - ◀ ▶ : −10 s / +10 s, les appuis s'additionnent ; maintenus : déplacement rapide ;
/// - glissement horizontal, en pause ou barre affichée : déplacement précis ;
/// - ▲ ▼ : options (sous-titres, audio, épisodes, source) ;
/// - Retour : ferme ce qui est ouvert, puis quitte le lecteur.
final class TVPlayerViewController: PlayerCoreController {
    private static let skipStep = 10
    private static let nextEpisodeWindow: UInt64 = 20_000

    private let session: PlaybackSession
    private let overlay = PlayerOverlayModel()
    private let surface = FocusSurface()
    private var overlayHost: UIHostingController<PlayerOverlay>?

    private var hideWork: DispatchWorkItem?
    private var skipResetWork: DispatchWorkItem?
    private var holdTimer: Timer?
    private var holdStep = 0
    private var heldDirection = 0
    private var panOrigin: UInt64 = 0
    private var nextDismissed = false

    init(session: PlaybackSession, request: PlaybackRequest, onClose: @escaping () -> Void) {
        self.session = session
        super.init(request: request, events: PlayerEvents(
            onProgress: { session.playerDidProgress(videoId: $0, offset: $1, duration: $2) },
            onEnded: { if !session.playerDidEnd() { onClose() } },
            onFailed: { session.playerDidFail() },
            onPlaceholder: { session.playerDidGetPlaceholder() },
            onClose: onClose
        ))
        session.askPosition = { [weak self] in self?.reportProgress() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non supporté") }

    // MARK: - Installation

    override func setupControls() {
        spinner.isHidden = true     // l'attente est dessinée par l'interface
        surface.frame = view.bounds
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(surface)

        let host = UIHostingController(rootView: PlayerOverlay(
            model: overlay, session: session, tracks: trackController,
            commands: PlayerCommands(
                togglePlay: { [weak self] in self?.toggle() },
                restart: { [weak self] in self?.seek(toMs: 0); self?.show(.timeline) },
                next: { [weak self] in self?.session.playNextEpisode() },
                open: { [weak self] in self?.open($0) },
                leaveButtons: { [weak self] in self?.show(.timeline) },
                keepAlive: { [weak self] in self?.scheduleHide() },
                closePanel: { [weak self] in self?.show(.hidden) }
            )
        ))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        overlayHost = host

        // Retour est traité ici et nulle part ailleurs : un appui = un niveau.
        let menu = UITapGestureRecognizer(target: self, action: #selector(handleMenu))
        menu.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menu)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        surface.addGestureRecognizer(pan)
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        switch overlay.mode {
        case .hidden, .timeline: return [surface]
        case .controls, .panel: return overlayHost.map { [$0] } ?? [surface]
        }
    }

    // MARK: - États de l'interface

    private func show(_ mode: PlayerOverlayModel.Mode) {
        guard overlay.isReady || mode == .hidden else { return }
        let focusMoves = usesButtons(overlay.mode) != usesButtons(mode)
        overlay.mode = mode
        surface.acceptsFocus = !usesButtons(mode)
        if focusMoves || usesButtons(mode) {
            // Les boutons doivent exister à l'écran avant de recevoir le focus.
            DispatchQueue.main.async { [weak self] in
                self?.setNeedsFocusUpdate()
                self?.updateFocusIfNeeded()
            }
        }
        scheduleHide()
    }

    private func usesButtons(_ mode: PlayerOverlayModel.Mode) -> Bool {
        switch mode {
        case .hidden, .timeline: return false
        case .controls, .panel: return true
        }
    }

    /// L'interface s'efface seule pendant la lecture, jamais en pause.
    private func scheduleHide() {
        hideWork?.cancel()
        let delay: TimeInterval
        switch overlay.mode {
        case .hidden: return
        case .timeline: delay = 3.5
        case .controls: delay = 7
        case .panel: return
        }
        guard isPlaying else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.overlay.scrubMs == nil else { return }
            self.show(.hidden)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func toggle() {
        togglePlayPause()
        if overlay.mode == .hidden { show(.timeline) } else { scheduleHide() }
    }

    private func open(_ panel: PlayerOverlayModel.Panel) {
        if panel == .subtitles || panel == .audio { buildTracks() }
        show(.panel(panel))
    }

    // MARK: - Retour

    @objc private func handleMenu() {
        if overlay.scrubMs != nil {
            endHold(commit: false)
            return
        }
        if overlay.nextCountdown != nil, !usesButtons(overlay.mode) {
            nextDismissed = true
            withAnimation { overlay.nextCountdown = nil }
            return
        }
        switch overlay.mode {
        case .panel: show(.controls)
        case .controls: show(.hidden)
        case .timeline where isPlaying: show(.hidden)
        case .timeline, .hidden:
            shutDown()
            events.onClose()
        }
    }

    // MARK: - Touches

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses where !began(press.type) { unhandled.insert(press) }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            switch press.type {
            case .leftArrow where heldDirection < 0, .rightArrow where heldDirection > 0: released()
            case .menu: break
            default: unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        endHold(commit: false)
        super.pressesCancelled(presses, with: event)
    }

    private func began(_ type: UIPress.PressType) -> Bool {
        if type == .menu { return true }      // voir `handleMenu`
        guard overlay.isReady else { return true }
        if type == .playPause { toggle(); return true }
        guard !usesButtons(overlay.mode) else { return false }
        switch type {
        case .select:
            if overlay.scrubMs != nil { endHold(commit: true) }
            else if overlay.nextCountdown != nil { session.playNextEpisode() }
            else { toggle() }
        case .leftArrow: pressed(-1)
        case .rightArrow: pressed(1)
        case .upArrow, .downArrow: show(.controls)
        default: return false
        }
        return true
    }

    // MARK: - Avance et recul

    private func pressed(_ direction: Int) {
        heldDirection = direction
        holdStep = 0
        show(.timeline)
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.beginFastScrub() }
        }
    }

    private func beginFastScrub() {
        overlay.scrubMs = positionMs
        hideWork?.cancel()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advanceFastScrub() }
        }
    }

    /// Accélère tant que la touche est tenue : d'une seconde à près d'une minute par pas.
    private func advanceFastScrub() {
        holdStep += 1
        let seconds = min(50, 3 + holdStep * holdStep / 24)
        moveScrub(to: Int64(overlay.scrubMs ?? positionMs) + Int64(heldDirection * seconds * 1000))
    }

    private func released() {
        holdTimer?.invalidate()
        holdTimer = nil
        if overlay.scrubMs != nil {
            endHold(commit: true)
        } else {
            skipOnce(heldDirection)
        }
        heldDirection = 0
    }

    private func skipOnce(_ direction: Int) {
        if overlay.skipSeconds * direction < 0 { overlay.skipSeconds = 0 }
        overlay.skipSeconds += direction * Self.skipStep
        skip(direction * Self.skipStep)
        skipResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.overlay.skipSeconds = 0 }
        skipResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
        show(.timeline)
    }

    private func endHold(commit: Bool) {
        holdTimer?.invalidate()
        holdTimer = nil
        heldDirection = 0
        if commit, let target = overlay.scrubMs { seek(toMs: target) }
        overlay.scrubMs = nil
        scheduleHide()
    }

    private func moveScrub(to target: Int64) {
        let limit = durationMs > 2000 ? Int64(durationMs) - 2000 : Int64.max
        overlay.scrubMs = UInt64(min(max(0, target), limit))
    }

    /// Glissement sur la surface tactile. Ignoré vidéo seule en lecture : poser
    /// le pouce par mégarde ne déplace rien.
    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard overlay.isReady, durationMs > 0 else { return }
        let move = gesture.translation(in: view), speed = gesture.velocity(in: view)
        switch gesture.state {
        case .began:
            if abs(speed.y) > abs(speed.x) {
                gesture.state = .cancelled
                show(.controls)
            } else if overlay.mode == .hidden {
                gesture.state = .cancelled
                show(.timeline)
            } else {
                panOrigin = positionMs
                hideWork?.cancel()
            }
        case .changed:
            // Un balayage complet couvre environ six minutes ; plus vite, plus loin.
            let gain = 1 + min(3, abs(speed.x) / 3500)
            moveScrub(to: Int64(panOrigin) + Int64(move.x / view.bounds.width * gain * 360_000))
        case .ended: endHold(commit: true)
        case .cancelled, .failed:
            overlay.scrubMs = nil
            scheduleHide()
        default: break
        }
    }

    // MARK: - Évènements du cœur de lecture

    override func onLoadNewRequest(_ request: PlaybackRequest) {
        holdTimer?.invalidate()
        overlay.isReady = false
        overlay.scrubMs = nil
        overlay.nextCountdown = nil
        overlay.showsUpcomingNotice = false
        overlay.positionMs = request.resumeOffsetMs
        overlay.durationMs = 0
        nextDismissed = false
        overlay.mode = .hidden
        surface.acceptsFocus = true
        setNeedsFocusUpdate()
    }

    override func onRenderedFirstFrame() {
        overlay.isReady = true
        overlay.isPlaying = true
        show(.timeline)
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
        updateNextEpisode(remaining: durationMs > currentMs ? durationMs - currentMs : 0, durationMs: durationMs)
    }

    private func updateNextEpisode(remaining: UInt64, durationMs: UInt64) {
        let isNearEnd = durationMs > 120_000 && remaining > 0 && remaining <= Self.nextEpisodeWindow
        let countdown = isNearEnd && !nextDismissed && session.autoPlaysNext && session.nextEpisode != nil
            ? Int((remaining + 999) / 1000) : nil
        if overlay.nextCountdown != countdown { withAnimation(.easeOut(duration: 0.3)) { overlay.nextCountdown = countdown } }
        let notice = isNearEnd && session.upcomingEpisode != nil
        if overlay.showsUpcomingNotice != notice { withAnimation(.easeOut(duration: 0.3)) { overlay.showsUpcomingNotice = notice } }
    }
}

/// Vue invisible qui détient le focus pendant la vidéo : les touches arrivent
/// toujours au lecteur.
private final class FocusSurface: UIView {
    var acceptsFocus = true
    override var canBecomeFocused: Bool { acceptsFocus }
}
