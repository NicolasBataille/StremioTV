import Foundation
import Observation

/// Bibliothèque de l'utilisateur + progression de visionnage, synchronisée avec
/// le compte Stremio via l'API datastore.
///
/// Le compte est partagé avec les autres apps Stremio, et un envoi remplace tout
/// l'élément. Règle : **on ne réécrit jamais une copie ancienne ou inventée**.
/// Chaque changement est rejoué sur la version du serveur, relue juste avant ; si
/// elle est illisible, rien n'est envoyé. Ce qui n'a pas pu partir attend dans
/// `UnsentChanges` et repart dès que le compte répond.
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
    /// Épisodes d'une série, dans l'ordre du champ `watched`. Regardée depuis
    /// « Téléchargements » sans réseau, on ne les connaissait pas.
    @ObservationIgnored var loadEpisodes: ((_ metaId: String) async -> [String])?
    @ObservationIgnored private var knownEpisodes: [String: [String]] = [:]
    @ObservationIgnored private var episodeFailures: [String: Int] = [:]

    @ObservationIgnored private let api: StremioAPIClient
    @ObservationIgnored private let readAuthKey: () -> String?
    @ObservationIgnored private let unsent: UnsentChanges
    private var authKey: String? { usesAccount ? readAuthKey() : nil }
    var hasUnsentChanges: Bool { !unsent.isEmpty }

    /// Dernières versions acceptées par le compte : une réponse plus ancienne
    /// (partie avant, ou servie par une copie en retard) ne les remplace pas.
    @ObservationIgnored private var confirmed: [String: LibraryItem] = [:]
    /// Quand le compte a accepté nos envois.
    @ObservationIgnored private var acceptedAt: [String: Date] = [:]
    /// Changements affichés mais pas encore confirmés, par titre.
    @ObservationIgnored private var pending: [String: Int] = [:]
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh: Date?
    @ObservationIgnored private var retry: Task<Void, Never>?

    init(api: StremioAPIClient = StremioAPIClient(),
         authKey: @escaping () -> String? = { KeychainStore().get("authKey") },
         unsent: UnsentChanges? = nil) {
        self.api = api
        self.unsent = unsent ?? UnsentChanges()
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
        guard await load() else {
            showUnsent()
            retryLater()
            return
        }
        await sendUnsent()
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
        let created = confirmed.values.filter { !received.contains($0.id) && acceptedAt[$0.id] ?? .distantPast > asked }
        let latest = (found.map(newest) + created).filter { pending[$0.id] == nil }
        for item in latest { confirmed[item.id] = item }
        items = latest.map { merged($0, unsent.changes(for: $0.id)) ?? $0 } + items.filter { pending[$0.id] != nil }
        showUnsent()
        return true
    }

    // MARK: Changements en attente

    /// Ce qui a été regardé sans réseau reste visible, même après un redémarrage.
    private func showUnsent() {
        guard authKey != nil else { return }
        for id in unsent.titles where item(for: id) == nil {
            if let item = merged(nil, unsent.changes(for: id)) { upsert(item) }
        }
    }

    private func sendUnsent() async {
        guard authKey != nil else { return }
        for id in unsent.titles where pending[id] == nil && !Task.isCancelled {
            guard let last = unsent.changes(for: id).last else { continue }
            await send(id, upTo: last.id, isLive: false)
        }
        if !unsent.isEmpty { retryLater() }
    }

    /// Avant une déconnexion, qui efface le journal. Un compte muet ne retient
    /// personne : au-delà du délai, on part sans attendre l'envoi en cours.
    func sendBeforeLeaving(within delay: Duration = .seconds(5)) async {
        guard !unsent.isEmpty else { return }
        let (ended, signal) = AsyncStream<Void>.makeStream()
        let sending = Task { await sendUnsent(); signal.finish() }
        let limit = Task { try? await Task.sleep(for: delay); signal.finish() }
        for await _ in ended {}
        sending.cancel()
        limit.cancel()
    }

    /// Le réseau revient souvent quelques secondes après l'app (sortie de veille),
    /// ou bien plus tard (avion) : on insiste d'abord, puis une fois par minute
    /// tant qu'il reste quelque chose à envoyer.
    private func retryLater() {
        guard retry == nil, authKey != nil else { return }
        retry = Task { [weak self] in
            var delays = [3, 10, 30]
            while true {
                let delay = delays.isEmpty ? 60 : delays.removeFirst()
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                let hasRead = await self.lastRefresh == nil ? self.load() : true
                if hasRead { await self.sendUnsent() }
                guard !Task.isCancelled else { return }
                if self.unsent.isEmpty, hasRead || delays.isEmpty { self.retry = nil; return }
            }
        }
    }

    /// Le titre avec les changements en attente, `nil` s'il n'y a rien à changer.
    /// Le dernier, s'il vient d'être fait (`isLive`), s'applique tel quel.
    private func merged(_ found: LibraryItem?, _ changes: [LibraryChange], isLive: Bool = false) -> LibraryItem? {
        guard var item = found ?? changes.lazy.compactMap(\.template).first else { return nil }
        let accountDate = found?.mtimeDate ?? .distantPast
        var hasChanged = false
        for (index, change) in changes.enumerated() {
            if isLive, index == changes.count - 1 {
                // À la date du changement, pas de l'envoi : ceux qui suivent, s'ils
                // restent en attente, doivent rester plus récents que lui.
                guard item.apply(change.action, at: change.date) else { continue }
                item.mtime = DateParsing.nowString(max(change.date, accountDate.addingTimeInterval(0.001)))
                hasChanged = true
            } else if item.replay(change, accountDate: accountDate) {
                hasChanged = true
            }
        }
        return hasChanged ? item : nil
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
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < delay {
            await sendUnsent()
        } else {
            await refresh()
        }
    }

    /// `keepingUnsent` : on reste sur le même compte (session expirée, passage
    /// par le mode invité).
    func clear(keepingUnsent: Bool = false) {
        retry?.cancel()
        retry = nil
        if !keepingUnsent { unsent.removeAll() }
        items = []
        confirmed = [:]
        acceptedAt = [:]
        lastRefresh = nil
        hasLoaded = false
    }

    // MARK: Changements

    /// Ajoute / retire de la bibliothèque sauvegardée.
    func setSaved(metaId: String, type: String, name: String, poster: String?, saved: Bool) async {
        await change(metaId, type: type, name: name, poster: poster,
                     .saved(saved, was: isRead(metaId) ? isSaved(metaId) : nil))
    }

    /// Enregistre la progression, selon les règles de Stremio (`TimeChanged` de
    /// `stremio-core`). `videos` : tous les épisodes de la série, nécessaires
    /// pour noter celui-ci comme vu. `keepingPlace` : voir `LibraryItem`.
    func recordProgress(
        metaId: String, type: String, name: String, poster: String?,
        videoId: String?, timeOffsetMs: UInt64, durationMs: UInt64, videos: [MetaVideo] = [],
        keepingPlace: Bool = false
    ) async {
        if !videos.isEmpty { knownEpisodes[metaId] = WatchedField.order(videos) }
        await change(metaId, type: type, name: name, poster: poster, .progress(.init(
            videoId: videoId, startMs: timeOffsetMs, offsetMs: timeOffsetMs, durationMs: durationMs,
            keepsPlace: keepingPlace, episodes: type == "series" ? WatchedField.order(videos) : [],
            origin: isRead(metaId) ? item(for: metaId)?.place ?? .init() : nil
        )))
    }

    /// Fin de lecture, selon la règle de Stremio : au-delà de 90 %, la reprise
    /// passe à l'épisode suivant déjà sorti, ou le titre quitte « Reprendre ».
    func finishPlayback(metaId: String, videoId: String, next: MetaVideo?) async {
        await change(metaId, .finished(videoId: videoId, nextId: next?.id))
    }

    /// Retire un titre de « Reprendre » sans toucher à la bibliothèque.
    func removeFromContinueWatching(_ metaId: String) async {
        await change(metaId, .leftContinueWatching)
    }

    /// Applique le changement tout de suite à l'écran, le note, puis l'envoie.
    private func change(_ id: String, type: String = "", name: String = "", poster: String? = nil,
                        _ action: LibraryChange.Action) async {
        guard authKey != nil else { return }
        let number = unsent.add(metaId: id, type: type, name: name, poster: poster, action)
        unsent.beginSending([number])
        if var shown = item(for: id) ?? unsent.changes(for: id).last?.template, shown.apply(action) {
            shown.mtime = DateParsing.nowString()
            upsert(shown)
        }
        await send(id, upTo: number, isLive: true)
    }

    /// Les envois se suivent un par un : progression et fin d'épisode ne se
    /// croisent pas.
    private func send(_ id: String, upTo number: Int, isLive: Bool) async {
        guard let key = authKey else { return }
        pending[id, default: 0] += 1
        let previous = lastWrite
        let task = Task {
            await previous?.value
            await write(id, upTo: number, isLive: isLive, key: key)
        }
        lastWrite = task
        await task.value
    }

    private func write(_ id: String, upTo number: Int, isLive: Bool, key: String) async {
        var changes = unsent.changes(for: id, upTo: number)
        unsent.beginSending(changes.map(\.id))
        var isSettled = false
        defer {
            unsent.endSending(changes, accepted: isSettled)
            let left = (pending[id] ?? 1) - 1
            pending[id] = left > 0 ? left : nil
            if !isSettled { retryLater() }
        }
        guard authKey == key, !changes.isEmpty else { isSettled = authKey == key; return }
        var found: LibraryItem?
        do {
            found = try await api.libraryItem(id, authKey: key)
            if changes.contains(where: \.lacksEpisodes), loadEpisodes != nil {
                guard await findEpisodes(id) else { return }
                for index in changes.indices { changes[index].fill(knownEpisodes[id] ?? []) }
                // Il a pu se passer du temps : on repart de la dernière version.
                found = try await api.libraryItem(id, authKey: key)
            }
        } catch { return }
        guard authKey == key else { return }
        let known = found.map(newest) ?? confirmed[id]
        // Illisible en partie : le réécrire effacerait ce qu'on n'a pas su lire.
        guard known?.isIntact ?? true, let item = merged(known, changes, isLive: isLive) else {
            isSettled = true
            if let known, known.isIntact, pending[id] == 1 { upsert(known) }
            return
        }
        let accepted = await api.libraryPut(authKey: key, items: [item])
        guard authKey == key else { return }      // déconnecté entre-temps
        isSettled = accepted
        if accepted { confirmed[id] = item; acceptedAt[id] = Date() }
        if pending[id] == 1 { upsert(item) }
    }

    /// Sans eux, l'épisode ne serait jamais coché. Faux : à retenter plus tard ;
    /// après trois échecs, la position part quand même.
    private func findEpisodes(_ id: String) async -> Bool {
        if knownEpisodes[id] != nil || episodeFailures[id, default: 0] >= 3 { return true }
        let found = await loadEpisodes?(id) ?? []
        if !found.isEmpty { knownEpisodes[id] = found; return true }
        episodeFailures[id, default: 0] += 1
        return false
    }

    private func upsert(_ item: LibraryItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
    }
}
