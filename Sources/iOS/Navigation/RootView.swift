import SwiftUI

/// Aiguille entre connexion et app selon l'état de session, et présente le
/// lecteur par-dessus tout le reste.
struct RootView: View {
    @Environment(SessionStore.self) private var session
    @Environment(NetworkMonitor.self) private var network
    @Environment(PlaybackCenter.self) private var playback
    @Environment(LocalPlayer.self) private var localPlayer
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.ink.ignoresSafeArea()
            switch session.status {
            case .working: SplashView()
            case .loggedOut: LoginScreen().transition(.opacity)
            case .loggedIn, .guest: MainShell().transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: session.isReady)
        .fullScreenCover(item: playing) { item in
            PlayerScreen(playing: item).adaptiveMetrics()
        }
        .task { await start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, session.status == .loggedIn { Task { await session.library.refreshIfStale() } }
        }
    }

    private var playing: Binding<Playing?> {
        Binding {
            playback.session.map(Playing.session) ?? localPlayer.current.map(Playing.local)
        } set: { value in
            guard value == nil else { return }
            playback.close()
            localPlayer.close()
        }
    }

    private func start() async {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-uitestAuthKey"), index + 1 < arguments.count {
            await session.bootstrap(authKey: arguments[index + 1])
            return
        }
        if arguments.contains("-uitestGuest") {
            session.continueAsGuest()
            return
        }
        #endif
        // Le premier état réseau connu évite une course au lancement.
        await network.firstUpdate()
        if network.isOffline, !session.repository.hasAccountAddons {
            // Jamais connecté et sans réseau : on entre quand même, pour que les
            // téléchargements restent lisibles.
            session.continueAsGuest()
        } else {
            await session.restore()
        }
    }
}

/// Marque de l'app : le triangle de lecture dans son carré violet.
struct AppMark: View {
    var size: CGFloat = 64

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.64, green: 0.45, blue: 1), Color(red: 0.38, green: 0.20, blue: 0.80)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: size * 0.44, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: size * 0.03)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct SplashView: View {
    var body: some View {
        VStack(spacing: 28) {
            AppMark(size: 84)
            ProgressView().tint(.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ouverture de StremioTV")
    }
}
