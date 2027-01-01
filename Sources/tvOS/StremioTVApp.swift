import SwiftUI

/// Point d'entrée de l'app tvOS. La lecture (`PlaybackCenter`) vit à la racine :
/// elle se lance de n'importe quel écran et Retour y ramène exactement.
@main
struct StremioTVApp: App {
    @State private var session: SessionStore
    @State private var playback: PlaybackCenter

    init() {
        let session = SessionStore()
        _session = State(initialValue: session)
        _playback = State(initialValue: PlaybackCenter(addons: session.repository, library: session.library))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(session.repository)
                .environment(session.library)
                .environment(playback)
                .tint(.brand)
                .preferredColorScheme(.dark)
        }
    }
}
