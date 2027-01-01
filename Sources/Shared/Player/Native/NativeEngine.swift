import AVFoundation
import UIKit
import VideoToolbox
#if os(tvOS)
import AVKit
#endif

/// Lecture par le lecteur d'Apple, pour les vidéos HDR et Dolby Vision : VLC ne
/// sait pas les afficher comme telles, et fausse les couleurs de certaines.
/// Il ne lit pas le MKV : le fichier est réemballé au vol (`MatroskaStream`).
@MainActor
final class NativeEngine: NSObject, PlayerEngine {
    /// Cette vidéo gagne-t-elle à passer par ici ?
    static func suits(_ request: PlaybackRequest) -> Bool {
        request.range != .standard && PlaybackPreferences().usesNativeHDR
    }

    /// L'appareil sait décoder le Dolby Vision (même sans écran pour l'afficher).
    nonisolated static let decodesDolbyVision = VTIsHardwareDecodeSupported(kCMVideoCodecType_DolbyVisionHEVC)
    private static var showsDolbyVision: Bool {
        decodesDolbyVision && AVPlayer.availableHDRModes.contains(.dolbyVision)
    }

    var view: UIView { surface }
    var onEvent: (PlayerEngineEvent) -> Void = { _ in }
    let startsAtResumePoint = true

    private let surface = PlayerLayerView()
    private let subtitleView = SubtitleView()
    private let player = AVPlayer()
    private var request: PlaybackRequest?
    private var work: Task<Void, Never>?
    private var observers: [Any] = []
    private var timeObserver: Any?
    private var hasStarted = false
    private var hasFailed = false
    /// La source a envoyé quelque chose.
    private var hasReachedSource = false
    /// Destination d'un saut en cours : le lecteur annonce encore l'ancienne place.
    private var seekTarget: UInt64?
    private var seekNumber = 0
    private var isStopped = false
    /// Voulu par la personne, même quand la vidéo attend le réseau.
    private var wantsPlayback = true
    /// Dolby Vision sans image de repli : VLC en fausserait les couleurs. D'après
    /// le nom de la source d'abord, puis d'après le fichier.
    private var isDolbyVisionOnly = false

    /// MKV : flux, serveur, et début du flux dans le fichier.
    private var stream: MatroskaStream?
    private var server: StreamServer?
    /// Distingue le serveur en cours de ceux qu'il a remplacés.
    private var serverNumber = 0
    private var timeline = SubtitleTimeline()
    private var audioId: Int32 = -1
    /// MP4 : pistes gérées par le lecteur lui-même.
    private var groups: (audio: AVMediaSelectionGroup?, subtitles: AVMediaSelectionGroup?) = (nil, nil)

    private(set) var currentSubtitle: SubtitleOption.Kind = .off
    var subtitleDelayMs = 0
    private var externalCues: [SubtitleCue] = []
    private var subtitleWork: Task<Void, Never>?
    #if os(tvOS)
    /// Écran mis dans le mode de la vidéo. Gardé : à la fermeture, la vue n'est
    /// souvent déjà plus dans une fenêtre.
    private weak var display: AVDisplayManager?
    #endif

    override init() {
        super.init()
        surface.backgroundColor = .black
        surface.playerLayer.player = player
        surface.playerLayer.videoGravity = .resizeAspect
        subtitleView.scale = PlaybackPreferences().subtitleScale
        subtitleView.frame = surface.bounds
        subtitleView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surface.addSubview(subtitleView)
        player.allowsExternalPlayback = false
        player.appliesMediaSelectionCriteriaAutomatically = false
        player.preventsDisplaySleepDuringVideoPlayback = true
    }

    // MARK: - Ouverture

    func load(_ request: PlaybackRequest) {
        self.request = request
        isDolbyVisionOnly = request.range == .dolbyVisionOnly
        observe()
        begin()
    }

    private func begin() {
        guard let request else { return }
        work?.cancel()
        onEvent(.buffering)
        let work = Task { [weak self] in
            do {
                try await self?.open(request)
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(isSourceDown: Self.isSourceDown(error))
            }
        }
        self.work = work
        // Un serveur qui accepte la connexion puis ne répond plus.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, self.work == work, !work.isCancelled, !self.hasStarted, self.wantsPlayback else { return }
            self.fail(isSourceDown: !self.hasReachedSource)
        }
    }

    private func open(_ request: PlaybackRequest) async throws {
        let reader = RangeReader(url: request.url)
        let start = try await reader.read(at: 0, count: 12)
        hasReachedSource = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setSupportsMultichannelContent(true)
        try? AVAudioSession.sharedInstance().setActive(true)

        if start.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) {
            try await openMatroska(reader)
        } else if start.count == 12, start[start.startIndex + 4 ..< start.startIndex + 8].elementsEqual("ftyp".utf8) {
            try await openMP4(await reader.finalURL)
        } else {
            throw MatroskaFile.Failure.notMatroska
        }
    }

    private func openMatroska(_ reader: RangeReader) async throws {
        let inbox = timeline.inbox
        let stream: MatroskaStream
        do {
            stream = try await MatroskaStream(reader: reader, canShowDolbyVision: Self.showsDolbyVision) { inbox.add($1, track: $0) }
        } catch {
            // Refusé pour une autre raison, son image ayant été examinée : elle a
            // un repli, même si le nom de la source ne parle que de Dolby Vision.
            switch error {
            case MatroskaStream.Failure.dolbyVisionOnly: isDolbyVisionOnly = true
            case MatroskaStream.Failure.unsupportedAudio, MatroskaStream.Failure.noKeyFrames, MatroskaFile.Failure.noIndex:
                isDolbyVisionOnly = false
            default: break
            }
            throw error
        }
        try Task.checkCancellation()
        isDolbyVisionOnly = stream.video.needsDolbyVision
        guard !isDolbyVisionOnly || Self.decodesDolbyVision else { throw MatroskaStream.Failure.dolbyVisionOnly }
        self.stream = stream
        timeline.tracks = stream.subtitleTracks
        let preferences = PlaybackPreferences()
        let usual = MatroskaStream.AudioChoice.first(of: stream.audioChoices, preferring: preferences.audioLanguage)
        // La bonne langue dans un format que VLC seul décode passe avant le HDR,
        // mais pas avant des couleurs justes.
        if let usual, !usual.isReadable, !isDolbyVisionOnly {
            onEvent(.needsOther(audioId: Int32(clamping: usual.number)))
            throw CancellationError()
        }
        let chosen = usual.flatMap { $0.isReadable ? $0 : nil } ?? stream.audioChoices.first(where: \.isReadable)
        if let chosen { await stream.select(audio: chosen.number) }
        audioId = chosen.map { Int32(clamping: $0.number) } ?? -1
        // Sans choix de la personne : les passages en langue étrangère seulement.
        if preferences.subtitleLanguage == nil, let language = chosen?.language,
           let forced = timeline.readable.first(where: { $0.isForced && $0.language.map(LanguageNames.display) == language }) {
            currentSubtitle = .embedded(Int32(clamping: forced.number))
        }
        await matchDisplay(stream.video.formatDescription, rate: stream.video.frameRate)
        try await serve(stream, at: request?.resumeOffsetMs ?? 0)
    }

    private func serve(_ stream: MatroskaStream, at positionMs: UInt64) async throws {
        server?.stop()
        serverNumber += 1
        let number = serverNumber
        let server = try StreamServer(stream: stream) { [weak self] _ in
            Task { @MainActor in if let self, self.serverNumber == number { self.sourceFailed() } }
        }
        self.server = server
        let url = try await server.start()
        try Task.checkCancellation()
        start(AVPlayerItem(url: url), at: positionMs)
    }

    private func openMP4(_ url: URL) async throws {
        // Les hébergeurs annoncent souvent un type générique, que le lecteur refuse.
        let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MatroskaStream.Failure.unsupportedVideo }
        let (formats, rate, decodable) = try await video.load(.formatDescriptions, .nominalFrameRate, .isPlayable)
        guard let format = formats.first else { throw MatroskaStream.Failure.unsupportedVideo }
        isDolbyVisionOnly = format.isDolbyVisionOnly
        guard decodable, try await asset.load(.isPlayable) else { throw MatroskaStream.Failure.unsupportedVideo }
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        var hasSound = sounds.isEmpty
        for sound in sounds where try await sound.load(.isPlayable) { hasSound = true }
        guard hasSound else { throw MatroskaStream.Failure.unsupportedAudio }
        groups = (try? await asset.loadMediaSelectionGroup(for: .audible), try? await asset.loadMediaSelectionGroup(for: .legible))
        let item = AVPlayerItem(asset: asset)
        if let audio = groups.audio {
            let preferred = PlaybackPreferences().audioLanguage
            let index = audio.options.firstIndex { Self.language($0) == preferred && preferred != nil }
                ?? audio.defaultOption.flatMap(audio.options.firstIndex) ?? 0
            audioId = Int32(index)
            if audio.options.indices.contains(index) { item.select(audio.options[index], in: audio) }
        } else if !sounds.isEmpty {
            audioId = 0
        }
        if let subtitles = groups.subtitles { item.select(nil, in: subtitles) }
        await matchDisplay(format, rate: rate > 0 ? rate : 23.976)
        try Task.checkCancellation()
        start(item, at: request?.resumeOffsetMs ?? 0)
    }

    private func start(_ item: AVPlayerItem, at positionMs: UInt64) {
        guard !isStopped else { return }
        // Assez d'avance pour un réseau qui hésite, sans remplir la mémoire en 4K.
        item.preferredForwardBufferDuration = 25
        player.replaceCurrentItem(with: item)
        observers.append(item.observe(\.status) { [weak self] item, _ in
            let hasFailed = item.status == .failed
            Task { @MainActor in if hasFailed, self?.player.currentItem === item { self?.fail() } }
        })
        if positionMs > 0 { seek(toMs: positionMs) }
        if wantsPlayback { player.play() }
    }

    // MARK: - Commandes

    var isPlaying: Bool { wantsPlayback }
    var currentMs: UInt64 { seekTarget ?? Self.ms(player.currentTime()) }
    var durationMs: UInt64 { stream?.durationMs ?? player.currentItem.map { Self.ms($0.duration) } ?? 0 }

    private static func ms(_ time: CMTime) -> UInt64 {
        time.isNumeric ? UInt64(max(0, time.seconds * 1000)) : 0
    }

    func play() {
        wantsPlayback = true
        player.play()
    }

    func pause() {
        wantsPlayback = false
        player.pause()
    }

    func seek(toMs target: UInt64) {
        seekTarget = target
        seekNumber += 1
        let number = seekNumber
        player.seek(to: CMTime(value: Int64(clamping: target), timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seekNumber == number else { return }
                self.seekTarget = nil
                self.tick()
            }
        }
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        onEvent = { _ in }
        work?.cancel()
        subtitleWork?.cancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observers.forEach { if !($0 is NSKeyValueObservation) { NotificationCenter.default.removeObserver($0) } }
        observers = []
        player.pause()
        player.replaceCurrentItem(with: nil)
        server?.stop()
        restoreDisplay()
    }

    /// `isSourceDown` : inutile d'envoyer l'autre moteur sur une source muette.
    private func fail(isSourceDown: Bool = false) {
        guard !isStopped, !hasFailed else { return }
        hasFailed = true
        onEvent(.failed(canTryOther: !isDolbyVisionOnly && !isSourceDown))
    }

    nonisolated static func isSourceDown(_ error: Error) -> Bool {
        switch error {
        case RangeReader.Failure.status(let status): return status >= 400 && status != 416
        case let error as URLError:
            return [.timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet, .dnsLookupFailed]
                .contains(error.code)
        default: return false
        }
    }

    /// Le fichier distant ne répond plus. Ce qui est déjà en mémoire se regarde
    /// jusqu'au bout avant d'abandonner.
    private func sourceFailed() {
        guard hasStarted else { return fail() }
        if player.timeControlStatus != .playing, wantsPlayback { fail() }
    }

    // MARK: - Suivi

    private func observe() {
        observers.append(player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.statusChanged() }
        })
        observers.append(surface.playerLayer.observe(\.isReadyForDisplay) { [weak self] _, _ in
            Task { @MainActor in self?.tick() }
        })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ action: @escaping @MainActor (NativeEngine, AVPlayerItem?) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let item = note.object as? AVPlayerItem
                MainActor.assumeIsolated { if let self, !self.isStopped { action(self, item) } }
            })
        }
        on(AVPlayerItem.didPlayToEndTimeNotification) { engine, item in
            guard item === engine.player.currentItem else { return }
            engine.onEvent(.ended)
        }
        on(AVPlayerItem.failedToPlayToEndTimeNotification) { engine, item in
            guard item === engine.player.currentItem else { return }
            engine.fail()
        }
        on(UIApplication.didEnterBackgroundNotification) { engine, _ in
            // Pas encore à l'écran : tout sera rouvert au retour (`wakeUp`).
            guard engine.hasStarted else { return engine.suspendOpening() }
            engine.pause()
            engine.statusChanged()
        }
        on(UIApplication.willEnterForegroundNotification) { engine, _ in engine.wakeUp() }
    }

    private func statusChanged() {
        guard !isStopped else { return }
        switch player.timeControlStatus {
        case .playing:
            if hasStarted { onEvent(.playing) } else { tick() }
        case .paused:
            guard hasStarted, seekTarget == nil else { break }
            // Le système met aussi en pause (appel, casque débranché). Arrivé au
            // bout, ce n'en est pas une.
            if wantsPlayback, currentMs + 1000 < durationMs { wantsPlayback = false }
            if !wantsPlayback { onEvent(.paused) }
        case .waitingToPlayAtSpecifiedRate: onEvent(.buffering)
        @unknown default: break
        }
    }

    private func tick() {
        guard !isStopped else { return }
        if !hasStarted {
            guard surface.playerLayer.isReadyForDisplay, player.timeControlStatus == .playing else { return }
            hasStarted = true
            onEvent(.playing)
        }
        timeline.collect(Int64(currentMs) + (stream?.originMs ?? 0))
        subtitleView.videoRect = surface.playerLayer.videoRect
        showSubtitles()
        if player.timeControlStatus != .waitingToPlayAtSpecifiedRate, seekTarget == nil { onEvent(.time) }
    }

    /// Plus rien de ce qui était en route ne doit compter, ni comme un échec.
    private func suspendOpening() {
        work?.cancel()
        serverNumber += 1
        server?.stop()
        server = nil
        seekTarget = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    /// Le système coupe les serveurs d'une app endormie : on en relance un.
    private func wakeUp() {
        guard hasStarted else { return hasFailed ? () : begin() }
        guard let stream, let server else { return }
        let position = currentMs
        Task { [weak self] in
            if await server.isAlive { return }
            try? await self?.serve(stream, at: position)
        }
    }

    // MARK: - Pistes

    var audioTracks: [EngineTrack] {
        if let stream {
            return stream.audioChoices.filter { $0.isReadable || !isDolbyVisionOnly }.map {
                EngineTrack(id: Int32(clamping: $0.number), language: $0.language, name: $0.name)
            }
        }
        if let options = groups.audio?.options {
            return options.enumerated().map { EngineTrack(id: Int32($0.offset), language: Self.language($0.element), name: $0.element.displayName) }
        }
        return audioId >= 0 ? [EngineTrack(id: audioId, language: nil, name: nil)] : []
    }

    private static func language(_ option: AVMediaSelectionOption) -> String? {
        option.extendedLanguageTag.flatMap { $0 == "und" ? nil : LanguageNames.display($0) }
    }

    var currentAudioId: Int32 { audioId }

    func selectAudio(_ id: Int32) {
        guard id != audioId else { return }
        if let choice = stream?.audioChoices.first(where: { Int32(clamping: $0.number) == id }), !choice.isReadable {
            return onEvent(.needsOther(audioId: id))
        }
        audioId = id
        if let stream {
            // Une seule piste part avec l'image : on reprend le flux au même endroit.
            let position = currentMs
            onEvent(.buffering)
            Task { [weak self] in
                await stream.select(audio: UInt64(clamping: id))
                guard let self, !self.isStopped else { return }
                do { try await self.serve(stream, at: position) } catch { self.fail() }
            }
        } else if let group = groups.audio, group.options.indices.contains(Int(id)) {
            player.currentItem?.select(group.options[Int(id)], in: group)
        }
    }

    var subtitleTracks: [EngineTrack] {
        if stream != nil {
            // Complets d'abord : c'est eux que l'on veut en choisissant une langue.
            return (timeline.readable.filter { !$0.isForced } + timeline.readable.filter(\.isForced)).map {
                EngineTrack(id: Int32(clamping: $0.number), language: $0.language.map(LanguageNames.display), name: $0.name,
                            isForced: $0.isForced)
            }
        }
        return (groups.subtitles?.options ?? []).enumerated().map {
            EngineTrack(id: Int32($0.offset), language: Self.language($0.element), name: $0.element.displayName)
        }
    }

    func selectSubtitle(_ kind: SubtitleOption.Kind) {
        currentSubtitle = kind
        subtitleWork?.cancel()
        externalCues = []
        subtitleView.show([])     // deux langues ont souvent les mêmes minutages
        var option: AVMediaSelectionOption?
        switch kind {
        case .off: break
        case .embedded(let id):
            if stream == nil, let options = groups.subtitles?.options, options.indices.contains(Int(id)) { option = options[Int(id)] }
        case .external(let url):
            subtitleWork = Task { [weak self] in
                guard let data = try? await Self.contents(of: url) else { return }
                let cues = await Task.detached { SubtitleText.cues(in: data) }.value
                guard !Task.isCancelled else { return }
                self?.externalCues = cues
                self?.showSubtitles()
            }
        }
        if let group = groups.subtitles { player.currentItem?.select(option, in: group) }
        showSubtitles()
    }

    private static func contents(of url: URL) async throws -> Data {
        url.isFileURL ? try Data(contentsOf: url) : try await URLSession.shared.data(from: url).0
    }

    private func showSubtitles() {
        let now = Int64(currentMs) - Int64(subtitleDelayMs)
        switch currentSubtitle {
        case .off: subtitleView.show([])
        case .external: subtitleView.show(externalCues.filter { $0.startMs <= now && now < $0.endMs })
        case .embedded(let id):
            guard let stream else { return subtitleView.show([]) }
            subtitleView.show(timeline.cues(track: UInt64(clamping: id), at: now + stream.originMs))
        }
    }

    // MARK: - Mode de l'écran

    /// Met la télé dans le mode de la vidéo (HDR, Dolby Vision, 24 images par
    /// seconde), si « Adapter au contenu » est activé dans ses réglages.
    private func matchDisplay(_ format: CMFormatDescription?, rate: Float) async {
        #if os(tvOS)
        // Un fichier déjà sur l'appareil s'ouvre avant que l'écran soit en place.
        for _ in 0 ..< 20 where surface.window == nil { try? await Task.sleep(for: .milliseconds(50)) }
        guard let format, let manager = surface.window?.avDisplayManager, manager.isDisplayCriteriaMatchingEnabled, !isStopped else { return }
        display = manager
        manager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: rate, formatDescription: format)
        // L'écran devient noir un instant : le film commence après.
        try? await Task.sleep(for: .milliseconds(300))
        for _ in 0 ..< 60 where manager.isDisplayModeSwitchInProgress { try? await Task.sleep(for: .milliseconds(100)) }
        #endif
    }

    private func restoreDisplay() {
        #if os(tvOS)
        display?.preferredDisplayCriteria = nil
        display = nil
        #endif
    }

    /// Vidéo suivante par le même moteur : l'écran garde son mode, sinon il
    /// s'éteindrait deux fois entre deux épisodes.
    func handOverDisplay(to next: NativeEngine) {
        #if os(tvOS)
        next.display = display
        display = nil
        #endif
    }
}

private final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }     // garanti par `layerClass`
}
