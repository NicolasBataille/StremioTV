import SwiftUI

/// Réglages : lecture, add-ons, compte.
struct SettingsScreen: View {
    @Environment(AddonRepository.self) private var repo
    @Environment(SessionStore.self) private var session
    @Environment(AppNavigator.self) private var navigator

    private let preferences = PlaybackPreferences()
    @State private var quality = PlaybackPreferences().quality
    @State private var autoNext = PlaybackPreferences().autoPlayNext
    @State private var nativeHDR = PlaybackPreferences().usesNativeHDR
    @State private var subtitleScale = PlaybackPreferences().subtitleScale
    @State private var isRefreshing = false
    @State private var removing: InstalledAddon?
    @State private var confirmsLogout = false
    @State private var addsAddon = false
    @State private var newURL = ""

    var body: some View {
        Form {
            account
            playback
            addons
            Section { } footer: {
                Text("StremioTV \(version)").frame(maxWidth: .infinity).foregroundStyle(Color.textTertiary)
            }
        }
        .scrollContentBackground(.hidden)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .background(Color.ink.ignoresSafeArea())
        .navigationTitle("Réglages")
        .sectionTitleDisplay()
        .confirmationDialog("Retirer \(removing?.manifest?.name ?? removing?.name ?? "cet add-on") de cet appareil ?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Retirer", role: .destructive) { if let removing { repo.remove(removing) }; removing = nil }
            Button("Annuler", role: .cancel) { removing = nil }
        } message: { Text("Il reviendra au prochain rafraîchissement s’il est encore sur ton compte.") }
        .alert("Ajouter un add-on", isPresented: $addsAddon) {
            TextField("https://…/manifest.json", text: $newURL)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            Button("Annuler", role: .cancel) { newURL = "" }
            Button("Ajouter") {
                if AddonClient.normalizeBase(newURL).hasPrefix("http") { repo.addManual(newURL) }
                newURL = ""
            }
        } message: { Text("Colle l’adresse de son manifest.") }
    }

    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    // MARK: - Compte

    private var account: some View {
        Section {
            HStack(spacing: 14) {
                AppMark(size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.status == .loggedIn ? "Compte Stremio" : "Sans compte").font(.headline)
                    Text(session.status == .loggedIn ? session.email ?? "Connecté" : "Seuls les catalogues publics sont là.")
                        .font(.subheadline).foregroundStyle(Color.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            if session.status == .loggedIn {
                Button("Se déconnecter", role: .destructive) { confirmsLogout = true }
                    .confirmationDialog("Se déconnecter de Stremio ?", isPresented: $confirmsLogout, titleVisibility: .visible) {
                        Button("Se déconnecter", role: .destructive) { Task { await session.logout(); navigator.reset() } }
                        Button("Annuler", role: .cancel) {}
                    } message: { Text("Tes téléchargements restent sur l’appareil.") }
            } else {
                Button("Se connecter à Stremio") { session.requestLogin(); navigator.reset() }
            }
        }
        .listRowBackground(Color.inkRaised)
    }

    // MARK: - Lecture

    private var playback: some View {
        Section {
            Picker("Qualité", selection: $quality) {
                ForEach(QualityPreference.allCases) { Text($0.label).tag($0) }
            }
            .onChange(of: quality) { _, value in preferences.quality = value }
            Toggle("HDR et Dolby Vision", isOn: $nativeHDR)
                .tint(.brand)
                .onChange(of: nativeHDR) { _, value in preferences.usesNativeHDR = value }
            Toggle("Enchaîner les épisodes", isOn: $autoNext)
                .tint(.brand)
                .onChange(of: autoNext) { _, value in preferences.autoPlayNext = value }
            Stepper(value: $subtitleScale, in: 20...200, step: 5) {
                HStack {
                    Text("Taille des sous-titres")
                    Spacer(minLength: 8)
                    Text("\(subtitleScale) %").monospacedDigit().foregroundStyle(Color.textSecondary)
                }
            }
            .onChange(of: subtitleScale) { _, value in preferences.subtitleScale = value }
        } header: { header("Lecture") } footer: { Text(quality.explanation).foregroundStyle(Color.textTertiary) }
            .listRowBackground(Color.inkRaised)
    }

    // MARK: - Add-ons

    private var addons: some View {
        Section {
            ForEach(repo.addons) { addon in
                VStack(alignment: .leading, spacing: 3) {
                    Text(addon.manifest?.name ?? addon.name)
                    Text(subtitle(addon)).font(.footnote).foregroundStyle(Color.textSecondary).lineLimit(2)
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
                .swipeActions(allowsFullSwipe: false) { if addon.source != .builtin { removeButton(addon) } }
                .contextMenu { if addon.source != .builtin { removeButton(addon) } }
            }
            Button("Ajouter un add-on…") { addsAddon = true }
            if session.status == .loggedIn {
                Button {
                    isRefreshing = true
                    Task { await session.refreshAddons(); isRefreshing = false }
                } label: {
                    HStack {
                        Text("Rafraîchir depuis le compte")
                        Spacer()
                        if isRefreshing { ProgressView() }
                    }
                }
                .disabled(isRefreshing)
            }
        } header: { header("Add-ons") } footer: {
            Text(session.status == .loggedIn
                 ? "Glisse un add-on vers la gauche pour le retirer de cet appareil."
                 : "Connecte ton compte pour récupérer tes add-ons, dont celui qui fournit tes sources.")
                .foregroundStyle(Color.textTertiary)
        }
        .listRowBackground(Color.inkRaised)
    }

    private func removeButton(_ addon: InstalledAddon) -> some View {
        Button(role: .destructive) { removing = addon } label: { Label("Retirer", systemImage: "trash") }
    }

    /// Ce que l'add-on apporte, plutôt que son adresse (qui contient la clé debrid).
    private func subtitle(_ addon: InstalledAddon) -> String {
        guard let manifest = addon.manifest else { return addon.source == .builtin ? "Catalogues publics" : "Ajouté à la main" }
        var parts: [String] = []
        if !(manifest.catalogs ?? []).isEmpty { parts.append("Catalogues") }
        if manifest.provides("stream") { parts.append("Sources") }
        if manifest.provides("subtitles") { parts.append("Sous-titres") }
        if parts.isEmpty, let description = manifest.description { return description }
        return parts.joined(separator: " · ")
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.textSecondary).textCase(nil)
    }
}
