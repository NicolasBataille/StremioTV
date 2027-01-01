import Foundation
import Observation

/// Bibliothèque de l'utilisateur + progression de visionnage, synchronisée avec
/// le compte Stremio via l'API datastore.
///
/// Le compte est partagé avec les autres apps Stremio, et un envoi remplace tout
/// l'élément. Règle : **on ne réécrit jamais une copie ancienne ou inventée**.
/// Chaque changement est rejoué sur la version du serveur, relue si besoin ; si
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

    /// Dernière version connue du serveur, et quand elle a été lue ou écrite.
    @ObservationIgnored private var remote: [String: (item: LibraryItem, date: Date)] = [:]
    /// Changements affichés mais pas encore confirmés, par titre.
    @ObservationIgnored private var pending: [String: Int] = [:]
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh: Date?

    /// Au-delà, la version connue est relue avant d'écrire.
    @ObservationIgnored private let freshness: TimeInterval

    init(api: StremioAPIClient = StremioAPIClient(), freshness: TimeInterval = 300,
         authKey: @escaping () -> String? = { KeychainStore().get("authKey") }) {
        self.api = api
        self.freshness = freshness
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

    func refresh() async {
        defer { hasLoaded = true }
        guard let key = authKey else { items = []; return }
        isLoading = true
        defer { isLoading = false }
        let asked = Date()
        guard let found = try? await api.libraryGet(authKey: key), authKey == key else { return }
        lastRefresh = Date()
        // Un titre modifié ici entre-temps garde sa version, plus récente.
        let keep = Set(pending.keys).union(remote.filter { $0.value.date > asked }.keys)
        items = found.filter { !keep.contains($0.id) } + items.filter { keep.contains($0.id) }
        for item in found where !keep.contains(item.id) { remote[item.id] = (item, asked) }
    }

    /// Retour dans l'app : on a pu regarder la suite sur un autre appareil.
    func refreshIfStale(after delay: TimeInterval = 60) async {
        guard authKey != nil, !isLoading else { return }
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < delay { return }
        await refresh()
    }

    func clear() {
        items = []
        remote = [:]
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
    /// pour noter celui-ci comme vu.
    func recordProgress(
        metaId: String, type: String, name: String, poster: String?,
        videoId: String?, timeOffsetMs: UInt64, durationMs: UInt64, videos: [MetaVideo] = []
    ) async {
        let new = LibraryItem(autoCreatedId: metaId, type: type, name: name, poster: poster)
        await change(metaId, orCreate: new) { item in
            item.recordProgress(videoId: videoId, offset: timeOffsetMs, duration: durationMs, videos: videos)
            return true
        }
    }

    /// Fin de lecture, selon la règle de Stremio : au-delà de 90 %, la reprise
    /// passe à l'épisode suivant déjà sorti, ou le titre quitte « Reprendre ».
    func finishPlayback(metaId: String, videoId: String, next: MetaVideo?) async {
        await change(metaId, orCreate: nil) { item in
            guard item.state.videoId == videoId, item.progress >= SeriesGuide.creditsThreshold else { return false }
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
        let known: LibraryItem?
        if let copy = remote[id], Date().timeIntervalSince(copy.date) < freshness {
            known = copy.item
        } else {
            guard let found = try? await api.libraryGet(authKey: key, ids: [id]) else { return }
            known = found.first { $0.id == id }
        }
        guard var item = known ?? new, edit(&item), authKey == key else { return }
        item.mtime = DateParsing.nowString()
        let accepted = await api.libraryPut(authKey: key, items: [item])
        guard authKey == key else { return }      // déconnecté entre-temps
        if accepted {
            remote[id] = (item, Date())
        } else {
            remote[id] = nil      // état du serveur incertain : à relire
        }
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
