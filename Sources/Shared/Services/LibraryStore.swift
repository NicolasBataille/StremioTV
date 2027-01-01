import Foundation
import Observation

/// Bibliothèque de l'utilisateur + progression de visionnage, synchronisée avec
/// le compte Stremio via l'API datastore.
///
/// Le compte est partagé avec les autres apps Stremio, et un envoi remplace tout
/// l'élément. Règle : **on ne réécrit jamais une copie ancienne ou inventée**.
/// Chaque changement est rejoué sur la version du serveur, relue juste avant ; si
/// elle est illisible, rien n'est envoyé.
@Observable
@MainActor
final class LibraryStore {
    private(set) var items: [LibraryItem] = []
    private(set) var isLoading = false
    /// Vrai après la première réponse du compte (réussie ou non) : avant, une
    /// bibliothèque vide veut seulement dire « pas encore arrivée ».
    private(set) var hasLoaded = false

    /// Faux sans compte : une clé peut rester dans le Trousseau (session non
    /// restaurée), l'invité ne doit pas écrire avec.
    @ObservationIgnored var usesAccount = true

    @ObservationIgnored private let api: StremioAPIClient
    @ObservationIgnored private let readAuthKey: () -> String?
    private var authKey: String? { usesAccount ? readAuthKey() : nil }

    /// Dernières versions acceptées par le compte : une réponse plus ancienne
    /// (partie avant, ou servie par une copie en retard) ne les remplace pas.
    @ObservationIgnored private var confirmed: [String: LibraryItem] = [:]
    /// Changements affichés mais pas encore confirmés, par titre.
    @ObservationIgnored private var pending: [String: Int] = [:]
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh: Date?
    @ObservationIgnored private var retry: Task<Void, Never>?

    init(api: StremioAPIClient = StremioAPIClient(),
         authKey: @escaping () -> String? = { KeychainStore().get("authKey") }) {
        self.api = api
        self.readAuthKey = authKey
    }

    // MARK: Vues dérivées

    /// « Continuer à regarder » : tout item avec une position de reprise
    /// (`timeOffset > 0`), plus récent d'abord — conforme à Stremio (on n'exclut
    /// PAS les épisodes marqués « vus », sinon une série en cours disparaît).
    var continueWatching: [LibraryItem] {
        items
            .filter(\.isInContinueWatching)
            .sorted { $0.mtimeDate > $1.mtimeDate }
    }

    /// Bibliothèque sauvegardée (favoris).
    var library: [LibraryItem] {
        items.filter(\.isInLibrary).sorted { $0.mtimeDate > $1.mtimeDate }
    }

    func item(for metaId: String) -> LibraryItem? { items.first { $0.id == metaId } }
    func isSaved(_ metaId: String) -> Bool { item(for: metaId)?.isInLibrary ?? false }

    // MARK: Lecture

    /// Vrai si la position affichée vient bien du compte.
    func isRead(_ metaId: String) -> Bool { lastRefresh != nil || confirmed[metaId] != nil }

    func refresh() async {
        if await !load() { retryLater() }
    }

    private func load() async -> Bool {
        defer { hasLoaded = true }
        guard let key = authKey else { items = []; return true }
        isLoading = true
        defer { isLoading = false }
        let asked = Date()
        guard let found = try? await api.libraryGet(authKey: key) else { return false }
        guard authKey == key else { return true }
        lastRefresh = Date()
        let received = Set(found.map(\.id))
        // Créés ici pendant la demande : la réponse ne les connaît pas encore.
        let created = confirmed.values.filter { !received.contains($0.id) && $0.mtimeDate > asked }
        let latest = (found.map(newest) + created).filter { pending[$0.id] == nil }
        items = latest + items.filter { pending[$0.id] != nil }
        for item in latest { confirmed[item.id] = item }
        return true
    }

    /// Sortie de veille : le réseau arrive souvent quelques secondes après l'app.
    private func retryLater() {
        retry?.cancel()
        retry = Task { [weak self] in
            for delay in [3, 10, 30] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, self.lastRefresh == nil else { return }
                if await self.load() { return }
            }
        }
    }

    /// Relit un titre si la bibliothèque n'a pas pu l'être (ouverture d'une fiche).
    func ensureRead(_ metaId: String) async {
        guard let key = authKey, !isRead(metaId), pending[metaId] == nil,
              let found = try? await api.libraryItem(metaId, authKey: key),
              authKey == key, pending[metaId] == nil else { return }
        let item = newest(found)
        confirmed[metaId] = item
        upsert(item)
    }

    private func newest(_ item: LibraryItem) -> LibraryItem {
        guard let ours = confirmed[item.id], ours.mtimeDate > item.mtimeDate else { return item }
        return ours
    }

    /// Retour dans l'app : on a pu regarder la suite sur un autre appareil.
    func refreshIfStale(after delay: TimeInterval = 60) async {
        guard authKey != nil, !isLoading else { return }
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < delay { return }
        await refresh()
    }

    func clear() {
        retry?.cancel()
        items = []
        confirmed = [:]
        lastRefresh = nil
        hasLoaded = false
    }

    // MARK: Changements

    /// Ajoute / retire de la bibliothèque sauvegardée.
    func setSaved(metaId: String, type: String, name: String, poster: String?, saved: Bool) async {
        let new = LibraryItem(autoCreatedId: metaId, type: type, name: name, poster: poster)
        await change(metaId, orCreate: new) { item in
            item.removed = !saved
            item.temp = false
            return true
        }
    }

    /// Enregistre la progression, selon les règles de Stremio (`TimeChanged` de
    /// `stremio-core`). `videos` : tous les épisodes de la série, nécessaires
    /// pour noter celui-ci comme vu. `keepingPlace` : voir `LibraryItem`.
    func recordProgress(
        metaId: String, type: String, name: String, poster: String?,
        videoId: String?, timeOffsetMs: UInt64, durationMs: UInt64, videos: [MetaVideo] = [],
        keepingPlace: Bool = false
    ) async {
        let new = LibraryItem(autoCreatedId: metaId, type: type, name: name, poster: poster)
        await change(metaId, orCreate: new) { item in
            item.recordProgress(videoId: videoId, offset: timeOffsetMs, duration: durationMs, videos: videos,
                                keepingPlace: keepingPlace)
        }
    }

    /// Fin de lecture, selon la règle de Stremio : au-delà de 90 %, la reprise
    /// passe à l'épisode suivant déjà sorti, ou le titre quitte « Reprendre ».
    func finishPlayback(metaId: String, videoId: String, next: MetaVideo?) async {
        await change(metaId, orCreate: nil) { item in
            // Durée prise telle quelle : le lecteur a déjà écarté les clips d'erreur.
            guard item.state.videoId == videoId, item.state.duration > 0,
                  Double(item.state.timeOffset) >= Double(item.state.duration) * SeriesGuide.creditsThreshold
            else { return false }
            item.finish(next: next)
            return true
        }
    }

    /// Retire un titre de « Reprendre » sans toucher à la bibliothèque.
    func removeFromContinueWatching(_ metaId: String) async {
        await change(metaId, orCreate: nil) { item in
            item.state.timeOffset = 0
            return true
        }
    }

    /// Applique `edit` tout de suite à l'écran, puis au compte. Les envois se
    /// suivent un par un : progression et fin d'épisode ne se croisent pas.
    /// `edit` renvoie `false` s'il n'y a finalement rien à changer.
    private func change(_ id: String, orCreate new: LibraryItem?, _ edit: @escaping (inout LibraryItem) -> Bool) async {
        guard let key = authKey else { return }
        if var shown = item(for: id) ?? new, edit(&shown) {
            shown.mtime = DateParsing.nowString()
            upsert(shown)
        }
        pending[id, default: 0] += 1
        let previous = lastWrite
        let task = Task {
            await previous?.value
            await write(id, orCreate: new, key: key, edit)
        }
        lastWrite = task
        await task.value
    }

    private func write(_ id: String, orCreate new: LibraryItem?, key: String, _ edit: (inout LibraryItem) -> Bool) async {
        defer {
            let left = (pending[id] ?? 1) - 1
            pending[id] = left > 0 ? left : nil
        }
        let found: LibraryItem?
        do { found = try await api.libraryItem(id, authKey: key) } catch { return }
        let known = found.map(newest) ?? confirmed[id]
        guard authKey == key, var item = known ?? new, item.isIntact else { return }
        guard edit(&item) else {
            if let known, pending[id] == 1 { upsert(known) }
            return
        }
        item.mtime = DateParsing.nowString()
        let accepted = await api.libraryPut(authKey: key, items: [item])
        guard authKey == key else { return }      // déconnecté entre-temps
        if accepted { confirmed[id] = item }
        if pending[id] == 1 { upsert(item) }
    }

    private func upsert(_ item: LibraryItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
    }
}
