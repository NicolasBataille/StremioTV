import SwiftUI
import Observation

/// État affiché par-dessus la vidéo. Le contrôleur l'alimente, la vue le lit.
@Observable
@MainActor
final class PlayerOverlayModel {
    enum Panel: Equatable { case subtitles, audio, episodes, sources }
    enum Mode: Equatable {
        case hidden            // la vidéo seule
        case timeline          // la barre de temps, après une avance ou une pause
        case controls          // la barre et ses boutons
        case panel(Panel)      // un volet à droite
    }

    var mode: Mode = .hidden {
        didSet { if case .panel(let panel) = mode { lastPanel = panel } else if mode != .controls { lastPanel = nil } }
    }
    /// Volet que l'on vient de quitter : le focus revient sur son bouton.
    private(set) var lastPanel: Panel?
    var positionMs: UInt64 = 0
    var durationMs: UInt64 = 0
    /// Position visée pendant un déplacement, avant validation.
    var scrubMs: UInt64?
    var isPlaying = true
    var isBuffering = false
    var isReady = false
    /// Saut en cours, cumulé : « +30 s ».
    var skipSeconds = 0
    /// Secondes avant l'épisode suivant ; `nil` = carte masquée.
    var nextCountdown: Int?
    var showsUpcomingNotice = false

    var shownMs: UInt64 { scrubMs ?? positionMs }
    var isBarVisible: Bool { mode == .timeline || mode == .controls }
}

/// Commandes envoyées par les boutons de l'interface.
struct PlayerCommands {
    var togglePlay: () -> Void = {}
    var restart: () -> Void = {}
    var next: () -> Void = {}
    var open: (PlayerOverlayModel.Panel) -> Void = { _ in }
    var leaveButtons: () -> Void = {}
    var keepAlive: () -> Void = {}
    var closePanel: () -> Void = {}
}

struct PlayerOverlay: View {
    let model: PlayerOverlayModel
    let session: PlaybackSession
    let tracks: TrackController
    let commands: PlayerCommands

    private enum BarButton: Hashable { case play, panel(PlayerOverlayModel.Panel) }
    @FocusState private var button: BarButton?

    var body: some View {
        ZStack {
            if !model.isReady {
                WaitingStage(session: session, text: session.notice ?? "Ouverture de la vidéo…") { EmptyView() }
                    .transition(.opacity)
            } else {
                video
            }
        }
        .animation(.easeInOut(duration: 0.35), value: model.isReady)
        .animation(.easeOut(duration: 0.22), value: model.mode)
        .ignoresSafeArea()
    }

    private var video: some View {
        ZStack {
            if model.isBuffering, model.isPlaying { ProgressView().scaleEffect(1.4) }
            if model.skipSeconds != 0 { skipBadge }
            if model.isBarVisible { bar.transition(.opacity.combined(with: .offset(y: 24))) }
            if case .panel(let panel) = model.mode {
                PlayerPanel(panel: panel, session: session, tracks: tracks, commands: commands)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if model.mode == .hidden || model.mode == .timeline { nextCard }
        }
    }

    private var skipBadge: some View {
        let forward = model.skipSeconds > 0
        return Text("\(forward ? "+" : "−")\(abs(model.skipSeconds)) s")
            .font(.numeral(64))
            .foregroundStyle(.white)
            .contentTransition(.numericText())
            .shadow(color: .black.opacity(0.6), radius: 16)
            .frame(maxWidth: .infinity, alignment: forward ? .trailing : .leading)
            .padding(.horizontal, 260)
            .animation(.snappy(duration: 0.2), value: model.skipSeconds)
    }

    // MARK: - Barre

    private var bar: some View {
        VStack(alignment: .leading, spacing: 26) {
            Spacer()
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(session.title).font(.display(42)).lineLimit(1)
                    if let line = session.episodeLine {
                        Text(line).font(.system(size: 28, weight: .medium)).foregroundStyle(Color.textSecondary).lineLimit(1)
                    }
                }
                Spacer()
                if let end = endLabel {
                    Text(end).font(.system(size: 25, weight: .medium)).foregroundStyle(Color.textSecondary)
                }
            }
            timeline
            if model.mode == .controls { buttons } else { hint }
        }
        .foregroundStyle(Color.textPrimary)
        .padding(.horizontal, Stage.margin)
        .padding(.bottom, 54)
        .background(alignment: .bottom) {
            // Presque noir sous les boutons : un sous-titre affiché ne les brouille pas.
            LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .black.opacity(0.66), location: 0.48),
                .init(color: .black.opacity(model.mode == .controls ? 0.97 : 0.88), location: 0.8),
                .init(color: .black.opacity(model.mode == .controls ? 0.98 : 0.9), location: 1),
            ], startPoint: .top, endPoint: .bottom)
                .frame(height: 600)
        }
        .onExitCommand(perform: nil)
    }

    private var timeline: some View {
        VStack(spacing: 14) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let x = width * ratio
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.26)).frame(height: 10)
                    Capsule().fill(Color.brand).frame(width: max(10, x), height: 10)
                    Circle().fill(.white)
                        .frame(width: 26, height: 26)
                        .scaleEffect(model.scrubMs != nil ? 1.35 : 1)
                        .offset(x: min(max(0, x - 13), width - 26))
                        .shadow(color: .black.opacity(0.4), radius: 6)
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 34)
            .animation(.easeOut(duration: 0.15), value: model.scrubMs)
            HStack {
                HStack(spacing: 14) {
                    if !model.isPlaying { Image(systemName: "pause.fill").font(.system(size: 22)) }
                    Text(clock(model.shownMs))
                }
                Spacer()
                if model.durationMs > 0 { Text("−" + clock(model.durationMs - min(model.durationMs, model.shownMs))) }
            }
            .font(.system(size: 27, weight: .semibold).monospacedDigit())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("timeline")
        .accessibilityLabel("\(clock(model.shownMs)) sur \(clock(model.durationMs))")
    }

    private var hint: some View {
        Label("Sous-titres, audio et options", systemImage: "chevron.compact.down")
            .font(.system(size: 23, weight: .medium))
            .foregroundStyle(Color.textTertiary)
            .frame(maxWidth: .infinity)
            .frame(height: 70)
            .accessibilityHidden(true)
    }

    private var buttons: some View {
        HStack(spacing: 18) {
            button(model.isPlaying ? "Pause" : "Lecture", model.isPlaying ? "pause.fill" : "play.fill", commands.togglePlay)
                .focused($button, equals: .play)
            button("Sous-titres", "captions.bubble") { commands.open(.subtitles) }
                .focused($button, equals: .panel(.subtitles))
            button("Audio", "waveform") { commands.open(.audio) }
                .focused($button, equals: .panel(.audio))
            if !(session.meta.videos ?? []).isEmpty {
                button("Épisodes", "rectangle.stack") { commands.open(.episodes) }
                    .focused($button, equals: .panel(.episodes))
            }
            if session.nextEpisode != nil { button("Suivant", "forward.end.fill", commands.next) }
            button("Source", "list.bullet") { commands.open(.sources) }
                .focused($button, equals: .panel(.sources))
            button("Début", "arrow.counterclockwise", commands.restart)
        }
        .onAppear {
            guard let panel = model.lastPanel else { return }
            DispatchQueue.main.async { button = .panel(panel) }
        }
        .onMoveCommand { direction in
            commands.keepAlive()
            if direction == .up { commands.leaveButtons() }
        }
    }

    private func button(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon) }
            .buttonStyle(PillButtonStyle())
    }

    private var ratio: Double {
        model.durationMs > 0 ? min(1, Double(model.shownMs) / Double(model.durationMs)) : 0
    }

    /// « Fin à 22:41 ».
    private var endLabel: String? {
        guard model.durationMs > model.shownMs else { return nil }
        let end = Date().addingTimeInterval(Double(model.durationMs - model.shownMs) / 1000)
        return "Fin à \(end.formatted(date: .omitted, time: .shortened))"
    }

    private func clock(_ ms: UInt64) -> String {
        let total = Int(ms / 1000), h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    // MARK: - Épisode suivant

    @ViewBuilder private var nextCard: some View {
        if let seconds = model.nextCountdown, let next = session.nextEpisode {
            card(next, badge: nil) {
                Text("Épisode suivant dans \(seconds) s").foregroundStyle(Color.textSecondary)
                    .contentTransition(.numericText())
                Text("Clique pour lancer · Retour pour rester").font(.system(size: 20)).foregroundStyle(Color.textTertiary)
            }
        } else if model.showsUpcomingNotice, let next = session.upcomingEpisode, let date = next.releaseDate {
            card(next, badge: "À venir") {
                Text(ReleaseLabel.availability(date)).foregroundStyle(Color.dawn)
            }
        }
    }

    private func card<Lines: View>(_ video: MetaVideo, badge: String?, @ViewBuilder _ lines: () -> Lines) -> some View {
        HStack(spacing: 26) {
            EpisodeTile(video: video, state: .available, fallback: session.meta.backdropURL)
                .frame(width: EpisodeTile.width, height: EpisodeTile.height)
                .scaleEffect(0.6)
                .frame(width: EpisodeTile.width * 0.6, height: EpisodeTile.height * 0.6)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text(video.code ?? "").font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.textTertiary)
                Text(video.cleanTitle).font(.system(size: 29, weight: .bold)).foregroundStyle(Color.textPrimary).lineLimit(1)
                lines().font(.system(size: 24, weight: .medium))
            }
            .frame(width: 430, alignment: .leading)
        }
        .padding(22)
        .background(Color.inkRaised.opacity(0.96), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, Stage.margin)
        .padding(.bottom, model.mode == .timeline ? 330 : 170)
        .transition(.move(edge: .trailing).combined(with: .opacity))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("nextEpisodeCard")
    }
}

/// Volet de droite : sous-titres, audio, épisodes ou sources.
struct PlayerPanel: View {
    let panel: PlayerOverlayModel.Panel
    let session: PlaybackSession
    @Bindable var tracks: TrackController
    let commands: PlayerCommands

    @FocusState private var focus: String?

    var body: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .ink.opacity(0.75)], startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 24) {
                Text(title).font(.display(38)).foregroundStyle(Color.textPrimary).padding(.horizontal, 34)
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 12) { content }
                            .padding(.horizontal, 34)
                            .padding(.vertical, 14)
                    }
                    .onAppear {
                        guard let initialFocus else { return }
                        proxy.scrollTo(initialFocus, anchor: .center)
                        DispatchQueue.main.async { focus = initialFocus }
                    }
                }
            }
            .padding(.top, 80)
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .background(Color.ink.opacity(0.97))
        }
        .focusSection()
        .onChange(of: focus) { _, _ in commands.keepAlive() }
    }

    private var width: CGFloat { panel == .sources ? 860 : 720 }

    private var title: String {
        switch panel {
        case .subtitles: return "Sous-titres"
        case .audio: return "Audio"
        case .episodes: return "Épisodes"
        case .sources: return "Sources"
        }
    }

    private var initialFocus: String? {
        switch panel {
        case .subtitles: return "lang|\(currentLanguage)"
        case .audio: return "audio|\(tracks.currentAudioId)"
        case .episodes: return "episode|\(session.videoId)"
        case .sources: return session.current.map { "source|\($0.id)" }
        }
    }

    @ViewBuilder private var content: some View {
        switch panel {
        case .subtitles: subtitles
        case .audio: audio
        case .episodes: episodes
        case .sources: sources
        }
    }

    // MARK: Sous-titres

    private var currentLanguage: String {
        tracks.subtitleOptions.first { $0.id == tracks.currentSubtitleId }?.language ?? TrackController.off
    }

    @ViewBuilder private var subtitles: some View {
        ForEach(tracks.subtitleLanguages, id: \.self) { language in
            option(key: "lang|\(language)", title: language == TrackController.off ? "Désactivés" : language,
                   isOn: language == currentLanguage) {
                if let best = tracks.variants(for: language).first { select(best) }
            }
        }
        if currentLanguage != TrackController.off {
            let variants = tracks.variants(for: currentLanguage)
            Text("Réglages").font(.system(size: 24, weight: .bold)).foregroundStyle(Color.textTertiary)
                .padding(.top, 20).padding(.leading, 22)
            if variants.count > 1 {
                let index = variants.firstIndex { $0.id == tracks.currentSubtitleId } ?? 0
                option(key: "variant", title: "Version", value: "\(index + 1) sur \(variants.count)") {
                    select(variants[(index + 1) % variants.count])
                }
            }
            option(key: "earlier", title: "Afficher plus tôt", value: delayLabel) { shift(-250) }
            option(key: "later", title: "Afficher plus tard", value: delayLabel) { shift(250) }
        }
    }

    private var delayLabel: String {
        let value = Double(tracks.subtitleDelayMs) / 1000
        return value == 0 ? "Synchronisés" : value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always())) + " s"
    }

    private func select(_ option: SubtitleOption) {
        tracks.currentSubtitleId = option.id
        tracks.selectSubtitle(option)
        commands.keepAlive()
    }

    private func shift(_ milliseconds: Int) {
        tracks.subtitleDelayMs += milliseconds
        tracks.setDelay(tracks.subtitleDelayMs)
        commands.keepAlive()
    }

    // MARK: Audio, épisodes, sources

    @ViewBuilder private var audio: some View {
        if tracks.audioOptions.isEmpty {
            Text("Une seule piste audio.").font(.system(size: 26)).foregroundStyle(Color.textSecondary).padding(22)
        }
        ForEach(tracks.audioOptions.filter { $0.id >= 0 }) { track in
            option(key: "audio|\(track.id)", title: track.label, isOn: track.id == tracks.currentAudioId) {
                tracks.currentAudioId = track.id
                tracks.selectAudio(track.id)
            }
        }
    }

    @ViewBuilder private var episodes: some View {
        let guide = session.guide
        let season = session.video?.season ?? guide.initialSeason
        ForEach(guide.episodes(in: season)) { video in
            let state = guide.state(of: video)
            Button {
                if video.id == session.videoId { commands.closePanel() } else { session.play(episode: video) }
            } label: {
                HStack(spacing: 22) {
                    Text("\(video.episode ?? 0)").font(.numeral(36)).frame(width: 54, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.cleanTitle).font(.system(size: 26, weight: .semibold)).lineLimit(1)
                        if case .upcoming(let date) = state {
                            RowDetail(text: ReleaseLabel.availability(date), size: 21)
                        } else if state == .watched { RowDetail(text: "Vu", size: 21) }
                    }
                    Spacer(minLength: 0)
                    if video.id == session.videoId { Image(systemName: "play.fill") }
                }
            }
            .buttonStyle(RowButtonStyle(padding: 22))
            .focused($focus, equals: "episode|\(video.id)")
            .id("episode|\(video.id)")
        }
    }

    @ViewBuilder private var sources: some View {
        ForEach(session.candidates.prefix(40)) { item in
            Button { session.play(item); commands.closePanel() } label: {
                SourceRow(item: item, isCurrent: item.id == session.current?.id, compact: true)
            }
            .buttonStyle(RowButtonStyle(padding: 22))
            .focused($focus, equals: "source|\(item.id)")
            .id("source|\(item.id)")
        }
    }

    private func option(key: String, title: String, value: String = "", isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                Spacer()
                if isOn { Image(systemName: "checkmark").font(.system(size: 26, weight: .bold)) }
                else if !value.isEmpty { RowDetail(text: value, size: 24) }
            }
        }
        .buttonStyle(RowButtonStyle(padding: 24))
        .focused($focus, equals: key)
        .id(key)
    }
}
