import SwiftUI

/// Réglages : chaque ligne fait une seule chose. Valider fait défiler les choix.
struct SettingsView: View {
    @Environment(AddonRepository.self) private var repo
    @Environment(SessionStore.self) private var session

    private let preferences = PlaybackPreferences()
    @State private var quality = PlaybackPreferences().quality
    @State private var autoNext = PlaybackPreferences().autoPlayNext
    @State private var subtitleScale = PlaybackPreferences().subtitleScale
    @State private var nativeHDR = PlaybackPreferences().usesNativeHDR
    @State private var isRefreshing = false
    @State private var removing: InstalledAddon?
    @State private var confirmsLogout = false
    @State private var newURL = ""

    private static let scales = [40, 50, 65, 80, 100, 125, 150]

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            HStack(alignment: .top, spacing: 90) {
                identity.frame(width: 440, alignment: .leading)
                VStack(alignment: .leading, spacing: 46) {
                    playback
                    addons
                    account
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, Stage.margin + 40)
            .padding(.top, 190)
            .padding(.bottom, 80)
        }
        .ignoresSafeArea()
        .confirmationDialog("Retirer \(removing?.name ?? "cet add-on") de cet appareil ?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Retirer", role: .destructive) { if let removing { repo.remove(removing) }; removing = nil }
            Button("Annuler", role: .cancel) { removing = nil }
        } message: { Text("Il reviendra au prochain rafraîchissement s’il est encore sur ton compte.") }
        .confirmationDialog("Se déconnecter de Stremio ?", isPresented: $confirmsLogout, titleVisibility: .visible) {
            Button("Se déconnecter", role: .destructive) { Task { await session.logout() } }
            Button("Annuler", role: .cancel) {}
        }
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 26) {
            AppMark(size: 110)
            Text("StremioTV").font(.display(44))
            VStack(alignment: .leading, spacing: 6) {
                Text(session.status == .loggedIn ? "Connecté" : "Sans compte").foregroundStyle(Color.textPrimary)
                if let email = session.email { Text(email).foregroundStyle(Color.textSecondary).lineLimit(1).minimumScaleFactor(0.7) }
                Text("Version \(version)").foregroundStyle(Color.textTertiary).padding(.top, 12)
            }
            .font(.system(size: 25))
        }
    }

    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    private var playback: some View {
        group("Lecture") {
            row("Qualité", value: quality.label, detail: quality.explanation) {
                quality = next(after: quality, in: QualityPreference.allCases)
                preferences.quality = quality
            }
            row("HDR et Dolby Vision", value: nativeHDR ? "Activé" : "Désactivé",
                detail: "Lus par le lecteur d’Apple. Pour que la télé change de mode : Réglages de l’Apple TV, Vidéo et audio, Adapter au contenu.") {
                nativeHDR.toggle()
                preferences.usesNativeHDR = nativeHDR
            }
            row("Épisode suivant automatique", value: autoNext ? "Activé" : "Désactivé") {
                autoNext.toggle()
                preferences.autoPlayNext = autoNext
            }
            row("Taille des sous-titres", value: "\(subtitleScale) %", detail: "S’applique à la prochaine lecture.") {
                subtitleScale = next(after: subtitleScale, in: Self.scales)
                preferences.subtitleScale = subtitleScale
            }
        }
    }

    private var addons: some View {
        group("Add-ons") {
            if session.status == .loggedIn {
                row("Rafraîchir depuis le compte", value: isRefreshing ? "En cours…" : "\(repo.addons.count) installés") {
                    guard !isRefreshing else { return }
                    isRefreshing = true
                    Task { await session.refreshAddons(); isRefreshing = false }
                }
            }
            ForEach(repo.addons) { addon in
                row(addon.manifest?.name ?? addon.name, value: capabilities(addon), detail: addon.manifest?.description) {
                    if addon.source != .builtin { removing = addon }
                }
            }
            HStack(spacing: 20) {
                TextField("Adresse d’un add-on (https://…/manifest.json)", text: $newURL)
                Button("Ajouter") { repo.addManual(newURL); newURL = "" }
                    .buttonStyle(PillButtonStyle())
                    .disabled(!canAdd)
                    .opacity(canAdd ? 1 : 0.45)
            }
        }
    }

    private var canAdd: Bool { AddonClient.normalizeBase(newURL).hasPrefix("http") }

    private var account: some View {
        group("Compte") {
            if session.status == .loggedIn {
                row("Se déconnecter", value: "") { confirmsLogout = true }
            } else {
                row("Se connecter à Stremio", value: "", detail: "Pour retrouver ta bibliothèque et tes add-ons.") { session.requestLogin() }
            }
        }
    }

    /// Ce que l'add-on apporte, plutôt que son adresse (qui contient la clé debrid).
    private func capabilities(_ addon: InstalledAddon) -> String {
        guard let manifest = addon.manifest else { return "" }
        var parts: [String] = []
        if !(manifest.catalogs ?? []).isEmpty { parts.append("Catalogues") }
        if manifest.provides("stream") { parts.append("Sources") }
        if manifest.provides("subtitles") { parts.append("Sous-titres") }
        return parts.joined(separator: ", ")
    }

    private func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 27, weight: .bold)).foregroundStyle(Color.textTertiary).padding(.leading, 26)
            content()
        }
        .focusSection()
    }

    private func row(_ title: String, value: String, detail: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                    if let detail { RowDetail(text: detail, size: 22).lineLimit(2) }
                }
                Spacer(minLength: 20)
                RowDetail(text: value, size: 26).lineLimit(1)
            }
        }
        .buttonStyle(RowButtonStyle())
    }

    private func next<T: Equatable>(after value: T, in values: [T]) -> T {
        guard let index = values.firstIndex(of: value) else { return values[0] }
        return values[(index + 1) % values.count]
    }
}
