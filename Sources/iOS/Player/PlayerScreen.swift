import SwiftUI

/// Plein écran de lecture : recherche de la source, vidéo, ou explication claire
/// quand il n'y a rien à lire. Fermer ramène toujours à l'écran d'origine.
struct PlayerScreen: View {
    let playing: Playing
    @Environment(PlaybackCenter.self) private var playback
    @Environment(LocalPlayer.self) private var localPlayer

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch playing {
            case .session(let session): stage(session)
            case .local(let local) where local.hasFailed:
                StageMessage(icon: "exclamationmark.triangle", title: "Ce fichier ne se lit pas",
                             detail: "Il est peut-être abîmé. Supprime-le depuis « Téléchargements », puis télécharge-le à nouveau.",
                             actionTitle: "Retour", action: close)
            case .local(let local):
                PlayerSurface(info: PlayingInfo(local), request: local.request, subtitles: local.request.subtitles,
                              events: PlayerEvents(
                                onProgress: { _, offset, duration in localPlayer.record(local, offset: offset, duration: duration) },
                                onEnded: close, onFailed: { localPlayer.fail(local) }, onClose: close
                              ))
                .ignoresSafeArea()
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onDisappear(perform: ScreenOrientation.restore)
    }

    @ViewBuilder private func stage(_ session: PlaybackSession) -> some View {
        Group {
            switch session.phase {
            case .searching:
                WaitingStage(info: PlayingInfo(session), text: "Recherche de la meilleure source…", onCancel: close)
            case .playing:
                if let request = session.request {
                    PlayerSurface(info: PlayingInfo(session), request: request, subtitles: session.subtitles,
                                  events: PlayerEvents(
                                    onProgress: { session.playerDidProgress(videoId: $0, offset: $1, duration: $2) },
                                    onEnded: { if !session.playerDidEnd() { close() } },
                                    onFailed: { session.playerDidFail() },
                                    onPlaceholder: { session.playerDidGetPlaceholder() },
                                    onClose: close
                                  ))
                    .ignoresSafeArea()
                }
            case .failed(let failure):
                FailureStage(session: session, failure: failure, onClose: close)
            }
        }
        .onAppear { session.start() }
    }

    private func close() {
        playback.close()
        localPlayer.close()
    }
}

/// Attente : l'image du titre, son logo, une ligne. Le même décor sert jusqu'à
/// la première image de la vidéo, pour un enchaînement sans coupure.
struct WaitingStage: View {
    let info: PlayingInfo
    let text: String
    let onCancel: () -> Void
    @Environment(\.metrics) private var metrics

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            TitleLogo(name: info.title, url: info.logoURL, maxWidth: metrics.isWide ? 480 : 280,
                      maxHeight: metrics.isWide ? 170 : 110, fontSize: metrics.isWide ? 48 : 32, alignment: .center)
            if let line = info.episodeLine {
                Text(line).font(.headline).foregroundStyle(Color.textPrimary).lineLimit(1)
            }
            HStack(spacing: 10) {
                ProgressView().tint(.white)
                Text(text).font(.subheadline).foregroundStyle(Color.textSecondary)
            }
            .frame(height: 40)
            Spacer()
            Button("Annuler", action: onCancel).buttonStyle(PillButtonStyle()).padding(.bottom, 20)
        }
        .padding(.horizontal, metrics.margin)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                Backdrop(url: info.backdropURL, side: 1100)
                Color.ink.opacity(0.7)
            }
            .ignoresSafeArea()
        }
    }
}

/// Rien à lire : on dit pourquoi, et quoi faire.
struct FailureStage: View {
    let session: PlaybackSession
    let failure: PlaybackSession.Failure
    let onClose: () -> Void
    @Environment(\.metrics) private var metrics

    private var upcomingDate: Date? { if case .upcoming(let date) = failure { return date } else { return nil } }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    TitleLogo(name: session.title, url: session.meta.logoURL, maxWidth: metrics.isWide ? 400 : 240,
                              maxHeight: metrics.isWide ? 130 : 84, fontSize: metrics.isWide ? 44 : 28)
                        .padding(.bottom, 6)
                    if let line = session.episodeLine {
                        Text(line).font(.headline).foregroundStyle(Color.textPrimary)
                    }
                    if let upcomingDate { upcoming(upcomingDate) } else {
                        Text(failure.title).font(.wide(metrics.isWide ? .largeTitle : .title)).foregroundStyle(Color.textPrimary)
                        message(failure.message)
                    }
                    buttons.padding(.top, 12)
                    if failure.isAboutSources, !session.candidates.isEmpty { alternatives }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: metrics.isWide ? .leading : .bottomLeading)
                .padding(.horizontal, metrics.isWide ? 64 : metrics.margin)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .overlay(alignment: .topTrailing) { CloseButton(action: onClose).padding(20) }
        .background {
            ZStack {
                Backdrop(url: session.meta.backdropURL, side: 1100)
                if metrics.isWide { BackdropScrim() } else { PortraitScrim() }
                // Avec la liste des sources, le texte monte sur toute l'image.
                Color.ink.opacity(failure.isAboutSources ? 0.72 : 0.25)
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder private func upcoming(_ date: Date) -> some View {
        HStack(spacing: 10) {
            Tag(text: "À venir", color: .dawn, size: 14, filled: true)
            if let countdown = ReleaseLabel.countdown(date) {
                Text(countdown).font(.subheadline.weight(.medium)).foregroundStyle(Color.dawn)
            }
        }
        Text(ReleaseLabel.availability(date))
            .font(.wide(metrics.isWide ? .largeTitle : .title))
            .foregroundStyle(Color.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
        if let overview = session.video?.overview { message(overview) }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.body).foregroundStyle(Color.textSecondary).lineSpacing(3)
    }

    private var buttons: some View {
        let layout = metrics.isWide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 10))
        return layout { buttonItems }
    }

    /// Le bouton clair est l'issue la plus utile : réessayer après une panne,
    /// revenir quand il n'y a rien à lire.
    @ViewBuilder private var buttonItems: some View {
        if failure.isAboutSources {
            button("Réessayer", .primary) { session.searchAnyway() }
            button("Retour", .plain, onClose)
        } else {
            button(upcomingDate == nil ? "Retour" : "D’accord", .primary, onClose)
            if failure != .noProvider {
                button(upcomingDate == nil ? "Réessayer" : "Chercher quand même", .plain) { session.searchAnyway() }
            }
        }
    }

    private func button(_ title: String, _ role: PillButtonStyle.Role, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(PillButtonStyle(role: role, fillsWidth: !metrics.isWide))
    }

    private var alternatives: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Autres sources").font(.headline).foregroundStyle(Color.textPrimary).padding(.top, 14)
            ForEach(session.candidates.prefix(12)) { item in
                Button { session.play(item) } label: {
                    SourceRow(item: item).padding(.horizontal, 16).padding(.vertical, 13)
                        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }
}

/// Passage en paysage à la demande, utile quand la rotation est verrouillée.
@MainActor
enum ScreenOrientation {
    private static var wasForced = false

    static func toggle() {
        guard let scene else { return }
        wasForced = true
        request(scene, scene.interfaceOrientation.isLandscape ? .portrait : .landscapeRight)
    }

    /// Le reste de l'app revient debout si c'est le lecteur qui l'avait couché.
    static func restore() {
        guard wasForced, let scene else { return }
        wasForced = false
        request(scene, .portrait)
    }

    private static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    private static func request(_ scene: UIWindowScene, _ orientation: UIInterfaceOrientationMask) {
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation)) { _ in }
    }
}
