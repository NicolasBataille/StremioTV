import SwiftUI

/// Volet du lecteur : à droite en paysage, en bas debout. La vidéo reste visible
/// pour juger d'un décalage de sous-titres ou d'une langue.
struct PlayerPanel: View {
    let panel: PlayerOverlayModel.Panel
    let model: PlayerOverlayModel
    let tracks: TrackController
    let commands: PlayerCommands
    let isLandscape: Bool
    let size: CGSize

    @State private var drag: CGFloat = 0
    @State private var tab = TracksPanel.Tab.subtitles

    var body: some View {
        ZStack(alignment: isLandscape ? .trailing : .bottom) {
            Color.black.opacity(0.2).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: commands.closePanel)
                .accessibilityHidden(true)
                .transition(.opacity)
            sheet
                .frame(width: isLandscape ? min(440, size.width * 0.5) : nil)
                .frame(maxWidth: isLandscape ? nil : 620, maxHeight: isLandscape ? .infinity : size.height * 0.6)
                .background {
                    UnevenRoundedRectangle(topLeadingRadius: 24, bottomLeadingRadius: isLandscape ? 24 : 0,
                                           topTrailingRadius: isLandscape ? 0 : 24, style: .continuous)
                        .fill(Color.inkRaised.opacity(0.98))
                        .ignoresSafeArea()
                }
                .offset(x: isLandscape ? drag : 0, y: isLandscape ? 0 : drag)
                .transition(.move(edge: isLandscape ? .trailing : .bottom))
        }
        .foregroundStyle(Color.textPrimary)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, commands.closePanel)
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .contentShape(Rectangle())
                .gesture(dismissDrag)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 0) { content }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 24)
                }
                .onAppear { if let anchor { proxy.scrollTo(anchor, anchor: .center) } }
            }
        }
    }

    private var header: some View {
        HStack {
            if panel == .tracks {
                Picker("Pistes", selection: $tab) {
                    ForEach(TracksPanel.Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)
            } else {
                Text(panel == .episodes ? "Épisodes" : "Sources").font(.wide(.title3)).accessibilityAddTraits(.isHeader)
            }
            Spacer()
            CloseButton(action: commands.closePanel)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private var dismissDrag: some Gesture {
        DragGesture()
            .onChanged { drag = max(0, isLandscape ? $0.translation.width : $0.translation.height) }
            .onEnded { _ in
                if drag > 80 { commands.closePanel() } else { withAnimation(.spring(response: 0.3)) { drag = 0 } }
            }
    }

    private var anchor: String? {
        switch panel {
        case .tracks: return nil
        case .episodes: return model.info.session?.videoId
        case .sources: return model.info.session?.current?.id
        }
    }

    @ViewBuilder private var content: some View {
        switch panel {
        case .tracks: TracksPanel(tab: tab, tracks: tracks)
        case .episodes: if let session = model.info.session { episodes(session) }
        case .sources: if let session = model.info.session { sources(session) }
        }
    }

    // MARK: - Épisodes

    @ViewBuilder private func episodes(_ session: PlaybackSession) -> some View {
        let guide = session.guide
        ForEach(guide.episodes(in: session.video?.season ?? guide.initialSeason)) { video in
            let state = guide.state(of: video), isCurrent = video.id == session.videoId
            Button { if isCurrent { commands.closePanel() } else { session.play(episode: video) } } label: {
                HStack(spacing: 14) {
                    EpisodeThumb(video: video, state: state, fallback: session.meta.backdropURL, width: 104)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text("\(video.episode ?? 0)").font(.numeral(20))
                                .foregroundStyle(isCurrent ? Color.brandSoft : Color.textTertiary)
                            Text(video.cleanTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        if case .upcoming(let date) = state {
                            Text("À venir · \(ReleaseLabel.date(date))").font(.caption.weight(.medium)).foregroundStyle(Color.dawn)
                        } else if isCurrent {
                            Text("En cours de lecture").font(.caption.weight(.medium)).foregroundStyle(Color.brandSoft)
                        } else if state == .watched {
                            Text("Vu").font(.caption).foregroundStyle(Color.textTertiary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 9)
            }
            .buttonStyle(RowButtonStyle())
            .id(video.id)
        }
    }

    // MARK: - Sources

    @ViewBuilder private func sources(_ session: PlaybackSession) -> some View {
        ForEach(session.candidates.prefix(40)) { item in
            Button { session.play(item); commands.closePanel() } label: {
                SourceRow(item: item, isCurrent: item.id == session.current?.id).padding(.vertical, 12)
            }
            .buttonStyle(RowButtonStyle())
            .id(item.id)
            Divider().overlay(Color.fill)
        }
    }
}

/// Audio et sous-titres : langue, version, décalage, taille.
struct TracksPanel: View {
    enum Tab: String, CaseIterable { case subtitles = "Sous-titres", audio = "Audio" }

    let tab: Tab
    @Bindable var tracks: TrackController
    @State private var scale = PlaybackPreferences().subtitleScale

    var body: some View {
        switch tab {
        case .subtitles: subtitles
        case .audio: audio
        }
    }

    private var currentLanguage: String {
        tracks.subtitleOptions.first { $0.id == tracks.currentSubtitleId }?.language ?? TrackController.off
    }

    @ViewBuilder private var subtitles: some View {
        ForEach(tracks.subtitleLanguages, id: \.self) { language in
            choice(language == TrackController.off ? "Désactivés" : language, isOn: language == currentLanguage) {
                guard language != currentLanguage, let best = tracks.variants(for: language).first else { return }
                select(best)
            }
        }
        if currentLanguage != TrackController.off {
            let variants = tracks.variants(for: currentLanguage)
            Text("Réglages").font(.footnote.weight(.semibold)).foregroundStyle(Color.textTertiary)
                .padding(.top, 20).padding(.bottom, 2)
            if variants.count > 1 {
                let index = variants.firstIndex { $0.id == tracks.currentSubtitleId } ?? 0
                adjust("Version", value: "\(index + 1) sur \(variants.count)", less: "Version précédente", more: "Version suivante") { step in
                    select(variants[(index + step + variants.count) % variants.count])
                }
            }
            adjust("Décalage", value: delayLabel, less: "Afficher plus tôt", more: "Afficher plus tard") { step in
                tracks.subtitleDelayMs += step * 250
                tracks.setDelay(tracks.subtitleDelayMs)
            }
        }
        adjust("Taille", value: "\(scale) %", less: "Réduire", more: "Agrandir") { step in
            scale = min(200, max(20, scale + step * 5))
            PlaybackPreferences().subtitleScale = scale
        }
        Text("La taille s’applique à la prochaine lecture.").font(.caption).foregroundStyle(Color.textTertiary)
    }

    @ViewBuilder private var audio: some View {
        let options = tracks.audioOptions.filter { $0.id >= 0 }
        if options.isEmpty {
            Text("Une seule piste audio.").font(.subheadline).foregroundStyle(Color.textSecondary).padding(.vertical, 12)
        }
        ForEach(options) { track in
            choice(track.label, isOn: track.id == tracks.currentAudioId) {
                tracks.currentAudioId = track.id
                tracks.selectAudio(track.id)
            }
        }
    }

    private var delayLabel: String {
        let value = Double(tracks.subtitleDelayMs) / 1000
        return value == 0 ? "0 s" : value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always())) + " s"
    }

    private func select(_ option: SubtitleOption) {
        tracks.currentSubtitleId = option.id
        tracks.selectSubtitle(option)
    }

    private func choice(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(.body.weight(isOn ? .semibold : .regular)).foregroundStyle(isOn ? Color.textPrimary : Color.textSecondary)
                Spacer()
                if isOn { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.brandSoft) }
            }
            .frame(minHeight: 48)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func adjust(_ title: String, value: String, less: String, more: String, step: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 0) {
            Text(title).font(.body)
            Spacer()
            stepButton("minus", less) { step(-1) }
            Text(value).font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(Color.textSecondary).frame(minWidth: 78)
            stepButton("plus", more) { step(1) }
        }
        .frame(minHeight: 50)
    }

    private func stepButton(_ image: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image).font(.system(size: 14, weight: .bold))
                .frame(width: 36, height: 32).background(Color.fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(label)
    }
}
