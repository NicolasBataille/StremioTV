import Foundation
import Observation

/// Bibliothèque de l'utilisateur + progression de visionnage, synchronisée avec
/// le compte Stremio via l'API datastore. Lit l'authKey dans le Keychain.
@Observable
@MainActor
final class LibraryStore {
    private(set) var items: [LibraryItem] = []
    private(set) var isLoading = false
    /// Vrai après la première réponse du compte (réussie ou non) : avant, une
    /// bibliothèque vide veut seulement dire « pas encore arrivée ».
    private(set) var hasLoaded = false

    private let api = StremioAPIClient()
    private let keychain = KeychainStore()
    private var authKey: String? { keychain.get("authKey") }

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

    // MARK: Synchronisation

    func refresh() async {
        defer { hasLoaded = true }
        guard let key = authKey else { items = []; return }
        isLoading = true
        defer { isLoading = false }
        if let library = try? await api.libraryGet(authKey: key) {
            items = library
        }
    }

    func clear() { items = []; hasLoaded = false }

    /// Ajoute / retire de la bibliothèque sauvegardée.
    func setSaved(metaId: String, type: String, name: String, poster: String?, saved: Bool) async {
        guard let key = authKey else { return }
        var item = item(for: metaId) ?? LibraryItem(autoCreatedId: metaId, type: type, name: name, poster: poster)
        item.removed = !saved
        item.temp = false
        item.mtime = DateParsing.nowString()
        upsert(item)
        await push(item, key: key)
    }

    /// Enregistre la progression de lecture (reprise + marquage vu au-delà de 70 %).
    func recordProgress(
        metaId: String, type: String, name: String, poster: String?,
        videoId: String?, timeOffsetMs: UInt64, durationMs: UInt64
    ) async {
        guard let key = authKey else { return }
        var item = item(for: metaId) ?? LibraryItem(autoCreatedId: metaId, type: type, name: name, poster: poster)

        // Changement d'épisode : on repart de zéro pour celui-ci.
        if let videoId, item.state.videoId != videoId {
            item.state.videoId = videoId
            item.state.timeWatched = 0
            item.state.flaggedWatched = 0
        } else if item.state.videoId == nil {
            item.state.videoId = videoId
        }

        item.state.timeOffset = timeOffsetMs
        if durationMs > 0 { item.state.duration = durationMs }
        item.state.lastWatched = DateParsing.nowString()
        if durationMs > 0, Double(timeOffsetMs) > Double(durationMs) * 0.7 {
            item.state.flaggedWatched = 1
        }
        item.mtime = DateParsing.nowString()

        upsert(item)
        await push(item, key: key)
    }

    /// Fin de lecture, selon la règle de Stremio : au-delà de 90 %, la reprise
    /// passe à l'épisode suivant déjà sorti, ou le titre quitte « Reprendre ».
    func finishPlayback(metaId: String, videoId: String, next: MetaVideo?) async {
        guard var item = item(for: metaId), item.state.videoId == videoId,
              item.progress >= SeriesGuide.creditsThreshold else { return }
        if let next {
            item.state.videoId = next.id
            item.state.overallTimeWatched += item.state.timeWatched
            item.state.timeWatched = 0
            item.state.flaggedWatched = 0
            item.state.timeOffset = 1
        } else {
            item.state.timeOffset = 0
        }
        await save(item)
    }

    /// Retire un titre de « Reprendre » sans toucher à la bibliothèque.
    func removeFromContinueWatching(_ metaId: String) async {
        guard var item = item(for: metaId) else { return }
        item.state.timeOffset = 0
        await save(item)
    }

    /// Envois un par un, dans l'ordre : deux écritures rapprochées (progression
    /// puis fin d'épisode) ne doivent pas se croiser sur le réseau.
    @ObservationIgnored private var lastPush: Task<Void, Never>?

    private func push(_ item: LibraryItem, key: String) async {
        let previous = lastPush, api = api
        let task = Task {
            await previous?.value
            await api.libraryPut(authKey: key, items: [item])
        }
        lastPush = task
        await task.value
    }

    private func save(_ item: LibraryItem) async {
        guard let key = authKey else { return }
        var item = item
        item.mtime = DateParsing.nowString()
        upsert(item)
        await push(item, key: key)
    }

    private func upsert(_ item: LibraryItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
    }
}
