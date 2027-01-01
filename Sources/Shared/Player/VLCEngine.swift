import UIKit
#if os(tvOS)
import TVVLCKit
#else
import MobileVLCKit
#endif

/// Lecture par VLC. L'import est conditionnel : `TVVLCKit` sur Apple TV,
/// `MobileVLCKit` ailleurs, avec la même interface.
@MainActor
final class VLCEngine: NSObject, PlayerEngine, VLCMediaPlayerDelegate {
    // - taille des sous-titres depuis les réglages ;
    // - `--no-mouse-events` : sinon VLC installe sur iOS son propre détecteur de
    //   toucher par-dessus le nôtre, et avale tous les gestes.
    private lazy var player: VLCMediaPlayer = {
        let player = VLCMediaPlayer(options: [
            "--sub-text-scale=\(PlaybackPreferences().subtitleScale)",
            "--no-mouse-events",
        ])
        player.drawable = view
        player.delegate = self
        isCreated = true
        return player
    }()
    /// VLC met un moment à s'initialiser : seulement s'il sert.
    private var isCreated = false
    let view = UIView()
    var onEvent: (PlayerEngineEvent) -> Void = { _ in }
    let startsAtResumePoint = false

    /// Piste VLC créée pour chaque sous-titre externe déjà chargé.
    private var externalTracks: [URL: Int32] = [:]
    private var loadingExternal: (url: URL, known: Set<Int32>)?

    override init() {
        super.init()
        view.backgroundColor = .black
    }

    // MARK: Lecture

    var isPlaying: Bool { player.isPlaying }
    var currentMs: UInt64 { UInt64(max(0, player.time.intValue)) }
    var durationMs: UInt64 { UInt64(max(0, player.media?.length.intValue ?? 0)) }

    func load(_ request: PlaybackRequest) {
        externalTracks = [:]
        loadingExternal = nil
        let media = VLCMedia(url: request.url)
        media.addOption(":network-caching=1500")
        player.media = media
        player.play()
    }

    func play() { player.play() }
    func pause() { player.pause() }
    func seek(toMs target: UInt64) { player.time = VLCTime(int: Int32(clamping: target)) }

    func stop() {
        onEvent = { _ in }
        guard isCreated else { return }
        player.delegate = nil
        player.stop()
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        switch player.state {
        case .buffering, .opening: onEvent(.buffering)
        case .playing: onEvent(.playing)
        case .paused: onEvent(.paused)
        case .error: onEvent(.failed(canTryOther: false))
        case .ended: onEvent(.ended)
        case .stopped: onEvent(.stopped)
        default: break
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) { onEvent(.time) }

    // MARK: Audio

    var audioTracks: [EngineTrack] {
        tracks(player.audioTrackNames, player.audioTrackIndexes)
    }
    var currentAudioId: Int32 { player.currentAudioTrackIndex }
    func selectAudio(_ id: Int32) { player.currentAudioTrackIndex = id }

    // MARK: Sous-titres

    var subtitleTracks: [EngineTrack] {
        settleExternalTrack()
        let external = Set(externalTracks.values)
        return tracks(player.videoSubTitlesNames, player.videoSubTitlesIndexes).filter { $0.id >= 0 && !external.contains($0.id) }
    }

    var currentSubtitle: SubtitleOption.Kind {
        settleExternalTrack()
        let current = player.currentVideoSubTitleIndex
        if current == -1 { return .off }
        return externalTracks.first { $0.value == current }.map { .external($0.key) } ?? .embedded(current)
    }

    func selectSubtitle(_ kind: SubtitleOption.Kind) {
        switch kind {
        case .off: player.currentVideoSubTitleIndex = -1
        case .embedded(let id): player.currentVideoSubTitleIndex = id
        case .external(let url):
            settleExternalTrack()
            if let track = externalTracks[url] {
                player.currentVideoSubTitleIndex = track
                return
            }
            loadingExternal = (url, subtitleIndexes)
            player.addPlaybackSlave(url, type: .subtitle, enforce: true)
        }
    }

    var subtitleDelayMs: Int {
        get { Int(player.currentVideoSubTitleDelay / 1000) }
        set { player.currentVideoSubTitleDelay = newValue * 1000 }
    }

    /// Associe la piste apparue depuis le dernier ajout au sous-titre demandé.
    private func settleExternalTrack() {
        guard let loadingExternal else { return }
        if let added = subtitleIndexes.subtracting(loadingExternal.known).max() {
            externalTracks[loadingExternal.url] = added
            self.loadingExternal = nil
        }
    }

    private var subtitleIndexes: Set<Int32> {
        Set(((player.videoSubTitlesIndexes as? [NSNumber]) ?? []).map(\.int32Value).filter { $0 >= 0 })
    }

    private func tracks(_ names: [Any]?, _ indexes: [Any]?) -> [EngineTrack] {
        // Langue réelle de chaque piste, lue dans les informations du média.
        var languages: [Int32: String] = [:]
        for info in (player.media?.tracksInformation as? [[String: Any]]) ?? [] {
            guard let id = (info[VLCMediaTracksInformationId] as? NSNumber)?.int32Value,
                  let language = info[VLCMediaTracksInformationLanguage] as? String, !language.isEmpty else { continue }
            languages[id] = language
        }
        return zip((names as? [String]) ?? [], (indexes as? [NSNumber]) ?? []).map { name, index in
            EngineTrack(id: index.int32Value, language: languages[index.int32Value].map(LanguageNames.display), name: name)
        }
    }
}
