import SwiftUI

/// Point d'entrée de l'app **iOS** (iPhone + iPad). La lecture (`PlaybackCenter`
/// en ligne, `LocalPlayer` hors ligne) vit à la racine : elle se lance de
/// n'importe quel écran, et la fermer y ramène exactement.
@main
struct StremioApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var session: SessionStore
    @State private var playback: PlaybackCenter
    @State private var localPlayer: LocalPlayer
    @State private var downloads = DownloadStore.shared
    @State private var network = NetworkMonitor()

    init() {
        // `DownloadStore.shared` crée la session d'arrière-plan dès le lancement :
        // le système peut ainsi re-livrer les transferts terminés entre-temps.
        let session = SessionStore()
        _session = State(initialValue: session)
        _playback = State(initialValue: PlaybackCenter(addons: session.repository, library: session.library))
        _localPlayer = State(initialValue: LocalPlayer(downloads: .shared, library: session.library,
                                                         repository: session.repository))
        styleNavigationBar()
    }

    /// Grands titres de page dans la même police élargie que le reste.
    private func styleNavigationBar() {
        let base = UIFont.preferredFont(forTextStyle: .largeTitle)
        let traits: [UIFontDescriptor.TraitKey: Any] = [.width: UIFont.Width.expanded, .weight: UIFont.Weight.bold]
        let descriptor = base.fontDescriptor.addingAttributes([.traits: traits])
        UINavigationBar.appearance().largeTitleTextAttributes = [
            .font: UIFont(descriptor: descriptor, size: base.pointSize * 0.9), .foregroundColor: UIColor(Color.textPrimary),
        ]
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(session.repository)
                .environment(session.library)
                .environment(playback)
                .environment(localPlayer)
                .environment(downloads)
                .environment(network)
                .tint(.brandSoft)
                .preferredColorScheme(.dark)
        }
    }
}
