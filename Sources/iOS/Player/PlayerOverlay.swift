import SwiftUI
import Observation

/// État affiché par-dessus la vidéo. Le contrôleur l'alimente, la vue le lit.
@Observable
@MainActor
final class PlayerOverlayModel {
    enum Panel: Equatable { case tracks, episodes, sources }

    var info: PlayingInfo!
    var showsControls = false
    var panel: Panel?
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
}

/// Commandes envoyées par l'interface au contrôleur.
struct PlayerCommands {
    var close: () -> Void = {}
    var togglePlay: () -> Void = {}
    var skip: (Int) -> Void = { _ in }
    var tap: (_ side: Int) -> Void = { _ in }
    var scrubBegan: () -> Void = {}
    var scrubMoved: (Double) -> Void = { _ in }
    var scrubEnded: (Double?) -> Void = { _ in }
    var restart: () -> Void = {}
    var next: () -> Void = {}
    var dismissNext: () -> Void = {}
    var open: (PlayerOverlayModel.Panel) -> Void = { _ in }
    var closePanel: () -> Void = {}
}

struct PlayerOverlay: View {
    let model: PlayerOverlayModel
    let tracks: TrackController
    let commands: PlayerCommands
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.isReady {
                video
            } else {
                WaitingStage(info: model.info, text: model.info.session?.notice ?? "Ouverture de la vidéo…", onCancel: commands.close)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: model.isReady)
        .animation(.easeOut(duration: 0.2), value: model.showsControls)
        .animation(.easeOut(duration: 0.3), value: model.nextCountdown == nil)
        .animation(.easeOut(duration: 0.3), value: model.showsUpcomingNotice)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.36, dampingFraction: 0.9), value: model.panel)
    }

    private var video: some View {
        GeometryReader { geometry in
            let isLandscape = geometry.size.width > geometry.size.height
            ZStack {
                tapLayer
                if model.skipSeconds != 0 { SkipBadge(seconds: model.skipSeconds).allowsHitTesting(false) }
                if model.showsControls, model.panel == nil {
                    PlayerControls(model: model, commands: commands, isLandscape: isLandscape).transition(.opacity)
                } else if model.isBuffering, model.isPlaying {
                    ProgressView().controlSize(.large).tint(.white)
                }
                if model.panel == nil { NextEpisodeCard(model: model, commands: commands, isRaised: model.showsControls) }
                if let panel = model.panel {
                    PlayerPanel(panel: panel, model: model, tracks: tracks, commands: commands, isLandscape: isLandscape,
                                size: geometry.size)
                }
            }
        }
    }

    private var tapLayer: some View {
        GeometryReader { geometry in
            Color.clear.contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { point in
                    let ratio = point.x / max(1, geometry.size.width)
                    commands.tap(ratio < 0.36 ? -1 : (ratio > 0.64 ? 1 : 0))
                }
        }
        .ignoresSafeArea()
        .accessibilityElement()
        .accessibilityLabel("Vidéo")
        .accessibilityHint("Touche deux fois pour afficher les commandes")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { commands.tap(0) }
        .accessibilityIdentifier("videoSurface")
    }
}

/// « +30 s » du côté touché.
private struct SkipBadge: View {
    let seconds: Int

    var body: some View {
        let isForward = seconds > 0
        VStack(spacing: 6) {
            Image(systemName: isForward ? "forward.fill" : "backward.fill").font(.system(size: 22))
            Text("\(isForward ? "+" : "−")\(abs(seconds)) s").font(.numeral(34)).contentTransition(.numericText())
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.6), radius: 10)
        .frame(width: 130)
        .frame(maxWidth: .infinity, alignment: isForward ? .trailing : .leading)
        .animation(.snappy(duration: 0.2), value: seconds)
        .accessibilityHidden(true)
    }
}

// MARK: - Commandes

private struct PlayerControls: View {
    let model: PlayerOverlayModel
    let commands: PlayerCommands
    let isLandscape: Bool
    @Environment(\.metrics) private var metrics

    private var session: PlaybackSession? { model.info.session }

    var body: some View {
        ZStack {
            // Le voile s'arrête aux bords utiles : l'image reste lisible au milieu.
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).frame(height: 150)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.78), .black.opacity(0.96)], startPoint: .top, endPoint: .bottom)
                    .frame(height: isLandscape ? 210 : 280)
            }
            .background(.black.opacity(0.28))
            .ignoresSafeArea()
            .allowsHitTesting(false)

            transport
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                VStack(spacing: isLandscape ? 4 : 14) {
                    Timeline(model: model, commands: commands)
                    options
                }
            }
            .padding(.horizontal, metrics.isWide ? 32 : 20)
            .padding(.top, 8)
            .padding(.bottom, isLandscape ? 4 : 12)
        }
        .foregroundStyle(.white)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            icon("xmark", "Fermer le lecteur", commands.close).padding(.leading, -10)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.info.title).font(.headline)
                if let line = model.info.episodeLine { Text(line).font(.subheadline).foregroundStyle(Color.textSecondary) }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if UIDevice.current.userInterfaceIdiom == .phone {
                icon(isLandscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                     isLandscape ? "Revenir debout" : "Plein écran", ScreenOrientation.toggle)
                    .padding(.trailing, -10)
            }
        }
        .opacity(model.scrubMs == nil ? 1 : 0)
    }

    private var transport: some View {
        HStack(spacing: metrics.isWide ? 72 : 48) {
            skipButton("gobackward.10", "Reculer de 10 secondes", -1)
            Button(action: commands.togglePlay) {
                ZStack {
                    if model.isBuffering, model.isPlaying {
                        ProgressView().controlSize(.large).tint(.white)
                    } else {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: metrics.isWide ? 54 : 44))
                            .contentTransition(.symbolEffect(.replace.downUp))
                            .offset(x: model.isPlaying ? 0 : 3)
                    }
                }
                .frame(width: 88, height: 88)
                .contentShape(Circle())
            }
            .accessibilityLabel(model.isPlaying ? "Pause" : "Lecture")
            .accessibilityIdentifier("playPauseButton")
            skipButton("goforward.10", "Avancer de 10 secondes", 1)
        }
        .buttonStyle(RowButtonStyle())
        .shadow(color: .black.opacity(0.35), radius: 10)
        .opacity(model.scrubMs == nil ? 1 : 0)
    }

    private func skipButton(_ image: String, _ label: String, _ direction: Int) -> some View {
        Button { commands.skip(direction) } label: {
            Image(systemName: image).font(.system(size: metrics.isWide ? 34 : 30, weight: .medium))
                .frame(width: 64, height: 64).contentShape(Circle())
        }
        .accessibilityLabel(label)
    }

    private var options: some View {
        HStack(spacing: isLandscape ? 26 : 0) {
            option("Audio et sous-titres", short: "Langues", "captions.bubble") { commands.open(.tracks) }
            if let session {
                if !(session.meta.videos ?? []).isEmpty {
                    option("Épisodes", "rectangle.stack") { commands.open(.episodes) }
                }
                option("Source", "list.bullet") { commands.open(.sources) }
                if session.nextEpisode != nil { option("Suivant", "forward.end") { commands.next() } }
            }
            option("Début", "arrow.counterclockwise", action: commands.restart)
            if isLandscape { Spacer(minLength: 0) }
        }
        .opacity(model.scrubMs == nil ? 1 : 0)
    }

    private func option(_ title: String, short: String? = nil, _ image: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if isLandscape {
                    Label(title, systemImage: image).font(.subheadline.weight(.semibold)).fixedSize()
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: image).font(.system(size: 20, weight: .medium)).frame(height: 24)
                        Text(short ?? title).font(.caption2.weight(.medium)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(minHeight: isLandscape ? 44 : 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(title)
    }

    private func icon(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(label)
    }
}

/// Barre de temps que l'on tire de n'importe où.
private struct Timeline: View {
    let model: PlayerOverlayModel
    let commands: PlayerCommands
    @State private var isDragging = false
    @State private var moved = false

    private var ratio: Double {
        model.durationMs > 0 ? min(1, Double(model.shownMs) / Double(model.durationMs)) : 0
    }

    var body: some View {
        VStack(spacing: 2) {
            GeometryReader { geometry in
                let width = geometry.size.width, x = width * ratio
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.28)).frame(height: isDragging ? 8 : 5)
                    Capsule().fill(Color.brand).frame(width: max(5, x), height: isDragging ? 8 : 5)
                    Circle().fill(.white).frame(width: 16, height: 16)
                        .scaleEffect(isDragging ? 1.5 : 1)
                        .offset(x: min(max(0, x - 8), width - 16))
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    if isDragging {
                        Text(Self.clock(model.shownMs))
                            .font(.wide(.title)).monospacedDigit()
                            .shadow(color: .black.opacity(0.6), radius: 8)
                            .fixedSize()
                            .frame(width: 140)
                            .offset(x: min(max(-10, x - 70), width - 130), y: -46)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .gesture(drag(width))
                .animation(.easeOut(duration: 0.15), value: isDragging)
            }
            .frame(height: 40)
            HStack {
                Text(Self.clock(model.shownMs))
                Spacer()
                if model.durationMs > 0 { Text("−" + Self.clock(model.durationMs - min(model.durationMs, model.shownMs))) }
            }
            .font(.footnote.weight(.semibold).monospacedDigit())
            .padding(.top, -6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("timeline")
        .accessibilityLabel("Position")
        .accessibilityValue("\(Self.clock(model.shownMs)) sur \(Self.clock(model.durationMs))")
        .accessibilityAdjustableAction { commands.skip($0 == .increment ? 1 : -1) }
    }

    private func drag(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                    moved = false
                    commands.scrubBegan()
                }
                if abs(value.translation.width) > 3 { moved = true }
                if moved { commands.scrubMoved(value.translation.width / max(1, width)) }
            }
            .onEnded { value in
                commands.scrubEnded(moved ? nil : min(1, max(0, value.location.x / max(1, width))))
                isDragging = false
            }
    }

    static func clock(_ ms: UInt64) -> String {
        let total = Int(ms / 1000), h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

// MARK: - Épisode suivant

/// Carte de fin : lance la suite, ou annonce quand elle arrivera.
private struct NextEpisodeCard: View {
    let model: PlayerOverlayModel
    let commands: PlayerCommands
    let isRaised: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Group {
            if let seconds = model.nextCountdown, let next = model.info.session?.nextEpisode {
                card(next) {
                    Text("Dans \(seconds) s").foregroundStyle(Color.textSecondary).monospacedDigit().contentTransition(.numericText())
                } trailing: {
                    HStack(spacing: 4) {
                        Button(action: commands.next) {
                            Image(systemName: "play.fill").font(.system(size: 18))
                                .frame(width: 46, height: 46).background(Color.brand, in: Circle())
                        }
                        .accessibilityLabel("Lancer l’épisode suivant")
                        Button(action: commands.dismissNext) {
                            Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.textSecondary)
                                .frame(width: 40, height: 46).contentShape(Rectangle())
                        }
                        .accessibilityLabel("Rester sur cet épisode")
                    }
                    .buttonStyle(RowButtonStyle())
                }
            } else if model.showsUpcomingNotice, let next = model.info.session?.upcomingEpisode, let date = next.releaseDate {
                card(next) { Text(ReleaseLabel.availability(date)).foregroundStyle(Color.dawn) } trailing: { EmptyView() }
            }
        }
        .foregroundStyle(.white)
    }

    private func card<Line: View, Trailing: View>(_ video: MetaVideo, @ViewBuilder _ line: () -> Line,
                                                  @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 14) {
            EpisodeThumb(video: video, state: .available, fallback: model.info.backdropURL, width: 108)
            VStack(alignment: .leading, spacing: 2) {
                Text(video.code ?? "").font(.caption.weight(.semibold)).foregroundStyle(Color.textTertiary)
                Text(video.cleanTitle).font(.subheadline.weight(.semibold))
                line().font(.caption.weight(.medium))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(10)
        .frame(maxWidth: 400)
        .background(Color.inkRaised.opacity(0.97), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.horizontal, 20)
        .padding(.bottom, isRaised ? (verticalSizeClass == .compact ? 112 : 158) : 20)
        .transition(.opacity.combined(with: .offset(y: 16)))
        .accessibilityIdentifier("nextEpisodeCard")
    }
}
