import UIKit

/// Ce qui décode et affiche la vidéo. L'app en a deux : VLC, qui lit presque
/// tout, et le lecteur d'Apple, le seul à afficher HDR et Dolby Vision.
@MainActor
protocol PlayerEngine: AnyObject {
    var view: UIView { get }
    var onEvent: (PlayerEngineEvent) -> Void { get set }

    var isPlaying: Bool { get }
    var currentMs: UInt64 { get }
    var durationMs: UInt64 { get }
    /// Va de lui-même à la position de reprise avant la première image.
    var startsAtResumePoint: Bool { get }

    func load(_ request: PlaybackRequest)
    func play()
    func pause()
    func seek(toMs target: UInt64)
    func stop()

    var audioTracks: [EngineTrack] { get }
    var currentAudioId: Int32 { get }
    func selectAudio(_ id: Int32)
    /// Sous-titres contenus dans la vidéo.
    var subtitleTracks: [EngineTrack] { get }
    var currentSubtitle: SubtitleOption.Kind { get }
    func selectSubtitle(_ kind: SubtitleOption.Kind)
    var subtitleDelayMs: Int { get set }
}

enum PlayerEngineEvent {
    case buffering, playing, paused, time, ended, stopped
    /// `canTryOther` : l'autre moteur a une chance d'y arriver.
    case failed(canTryOther: Bool)
    /// Piste son choisie que seul l'autre moteur décode : il reprend au même endroit.
    case needsOther(audioId: Int32)
}

struct EngineTrack {
    let id: Int32
    /// Nom affichable de la langue, si elle est connue.
    let language: String?
    /// Nom donné par le fichier, s'il apporte quelque chose.
    let name: String?
    /// Sous-titres des seuls passages en langue étrangère.
    var isForced = false
}
