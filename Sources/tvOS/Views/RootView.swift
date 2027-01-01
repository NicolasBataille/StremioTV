import SwiftUI

/// Aiguille entre connexion et app selon l'état de session, et présente le lecteur.
struct RootView: View {
    @Environment(SessionStore.self) private var session
    @Environment(PlaybackCenter.self) private var playback
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var playback = playback
        ZStack {
            Color.ink.ignoresSafeArea()
            switch session.status {
            case .working: SplashView()
            case .loggedOut: LoginView()
            case .loggedIn, .guest: MainTabView()
            }
        }
        .fullScreenCover(item: $playback.session) { current in
            PlayerScreen(session: current)
        }
        .task { await start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, session.status == .loggedIn { Task { await session.library.refreshIfStale() } }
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
        await session.restore()
    }
}

/// Marque de l'app : le triangle de lecture dans son carré violet.
struct AppMark: View {
    var size: CGFloat = 120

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
        VStack(spacing: 40) {
            AppMark(size: 150)
            ProgressView()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
