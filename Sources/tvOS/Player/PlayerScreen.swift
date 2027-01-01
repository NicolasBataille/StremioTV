import SwiftUI

/// Plein écran de lecture : recherche de la source, vidéo, ou explication claire
/// quand il n'y a rien à lire. Retour ramène toujours à l'écran d'origine.
struct PlayerScreen: View {
    let session: PlaybackSession
    @Environment(PlaybackCenter.self) private var playback

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch session.phase {
            case .searching:
                WaitingStage(session: session, text: "Recherche de la meilleure source…") {
                    Button("Annuler") { playback.close() }.buttonStyle(PillButtonStyle())
                }
                .onExitCommand { playback.close() }
            case .playing:
                if let request = session.request {
                    PlayerSurface(session: session, request: request, subtitles: session.subtitles) { playback.close() }
                        .ignoresSafeArea()
                }
            case .failed(let failure):
                FailureStage(session: session, failure: failure) { playback.close() }
                    .onExitCommand { playback.close() }
            }
        }
        .onAppear { session.start() }
    }
}

/// Attente : l'image du titre, son logo, une ligne. Le même décor sert jusqu'à
/// la première image de la vidéo, pour un enchaînement sans coupure.
struct WaitingStage<Actions: View>: View {
    let session: PlaybackSession
    let text: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ZStack {
            SpotlightBackdrop(url: session.meta.backdropURL)
            Color.ink.opacity(0.5).ignoresSafeArea()
            VStack(spacing: 34) {
                TitleLogo(name: session.title, url: session.meta.logoURL, maxWidth: 760, maxHeight: 230,
                          fontSize: 76, alignment: .center)
                if let line = session.episodeLine {
                    Text(line).font(.system(size: 32, weight: .semibold)).foregroundStyle(Color.textPrimary)
                }
                HStack(spacing: 20) {
                    ProgressView()
                    Text(text).font(.system(size: 27)).foregroundStyle(Color.textSecondary)
                }
                .frame(height: 70)
                actions()
            }
            .padding(.horizontal, 200)
        }
    }
}

/// Rien à lire : on dit pourquoi, et quoi faire.
struct FailureStage: View {
    let session: PlaybackSession
    let failure: PlaybackSession.Failure
    let onClose: () -> Void

    private var upcomingDate: Date? { if case .upcoming(let date) = failure { return date } else { return nil } }

    var body: some View {
        ZStack {
            SpotlightBackdrop(url: session.meta.backdropURL)
            Color.ink.opacity(0.4).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 30) {
                TitleLogo(name: session.title, url: session.meta.logoURL, maxWidth: 640, maxHeight: 180, fontSize: 64)
                if let line = session.episodeLine {
                    Text(line).font(.system(size: 31, weight: .semibold)).foregroundStyle(Color.textPrimary)
                }
                if let upcomingDate {
                    HStack(spacing: 18) {
                        Tag(text: "À venir", color: .dawn, size: 27, filled: true)
                        if let countdown = ReleaseLabel.countdown(upcomingDate) {
                            Text(countdown).font(.system(size: 29)).foregroundStyle(Color.textSecondary)
                        }
                    }
                    Text(ReleaseLabel.availability(upcomingDate)).font(.display(54)).foregroundStyle(Color.textPrimary)
                    if let overview = session.video?.overview { message(overview) }
                } else {
                    Text(failure.title).font(.display(54)).foregroundStyle(Color.textPrimary)
                    message(failure.message)
                }
                HStack(spacing: 22) {
                    if failure.isAboutSources {
                        Button("Réessayer") { session.searchAnyway() }.buttonStyle(PillButtonStyle(role: .primary))
                        Button("Retour", action: onClose).buttonStyle(PillButtonStyle())
                    } else {
                        Button(upcomingDate == nil ? "Retour" : "D’accord", action: onClose)
                            .buttonStyle(PillButtonStyle(role: .primary))
                    }
                    if failure != .noProvider, !failure.isAboutSources {
                        Button(upcomingDate == nil ? "Réessayer" : "Chercher quand même") { session.searchAnyway() }
                            .buttonStyle(PillButtonStyle())
                    }
                }
                .padding(.top, 10)
                if failure.isAboutSources, !session.candidates.isEmpty { alternatives }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Stage.margin + 40)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 29))
            .foregroundStyle(Color.textSecondary)
            .lineSpacing(5)
            .frame(maxWidth: 980, alignment: .leading)
    }

    private var alternatives: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 14) {
                ForEach(session.candidates.prefix(12)) { item in
                    Button { session.play(item) } label: { SourceRow(item: item, compact: true) }
                        .buttonStyle(RowButtonStyle(padding: 22))
                }
            }
            .padding(.horizontal, 30).padding(.vertical, 20)
        }
        .frame(width: 1100, height: 330)
        .padding(.leading, -30)
        .focusSection()
    }
}
