import Foundation

/// Changement fait sur cet appareil, gardé jusqu'à ce que le compte l'accepte.
/// On garde l'**intention** et non l'élément obtenu : rejouée plus tard sur la
/// version du compte, elle n'efface pas ce qui a été fait ailleurs entre-temps.
struct LibraryChange: Codable, Sendable {
    enum Action: Codable, Sendable {
        /// `was` : état connu avant le changement (`nil` si le compte n'était pas lu).
        case saved(Bool, was: Bool?)
        case progress(Viewing)
        case finished(videoId: String, nextId: String?)
        case leftContinueWatching
    }

    /// Un passage de lecture sans interruption : les positions envoyées toutes
    /// les 20 s se fondent en une seule.
    struct Viewing: Codable, Sendable {
        var videoId: String?
        var startMs: UInt64
        var offsetMs: UInt64
        var durationMs: UInt64
        /// Temps regardé entre `startMs` et `offsetMs`, sauts exclus.
        var watchedMs: UInt64 = 0
        /// Position du compte inconnue au lancement (voir `LibraryItem`).
        var keepsPlace = false
        /// Épisodes de la série, dans l'ordre du champ `watched`.
        var episodes: [String] = []
        /// Où en était le titre avant cette lecture (`nil` si le compte n'était
        /// pas lu) : s'il y est encore, personne n'a regardé la suite ailleurs.
        var origin: Place?

        struct Place: Codable, Sendable, Equatable {
            var videoId: String?
            var offsetMs: UInt64 = 0
        }

        /// Deux positions plus éloignées viennent d'un saut, pas de la lecture.
        static let longestTick: UInt64 = 25_000

        static func elapsed(from start: UInt64, to end: UInt64) -> UInt64 {
            end > start && end - start <= longestTick ? end - start : 0
        }

        mutating func extend(with next: Viewing) {
            watchedMs += Self.elapsed(from: offsetMs, to: next.startMs) + next.watchedMs
            offsetMs = next.offsetMs
            if next.durationMs > 0 { durationMs = next.durationMs }
            keepsPlace = next.keepsPlace
            if !next.episodes.isEmpty { episodes = next.episodes }
        }
    }

    let id: Int
    let metaId: String
    let type: String
    let name: String
    let poster: String?
    var action: Action
    var date: Date

    var lacksEpisodes: Bool {
        if case .progress(let viewing) = action { return type == "series" && viewing.episodes.isEmpty }
        return false
    }

    mutating func fill(_ episodes: [String]) {
        guard lacksEpisodes, case .progress(var viewing) = action else { return }
        viewing.episodes = episodes
        action = .progress(viewing)
    }

    /// Élément à créer si le compte ne connaît pas le titre. Terminer ou retirer
    /// un titre absent n'a pas de sens.
    var template: LibraryItem? {
        switch action {
        case .saved, .progress: return LibraryItem(autoCreatedId: metaId, type: type, name: name, poster: poster)
        case .finished, .leftContinueWatching: return nil
        }
    }
}

extension LibraryItem {
    /// Applique un changement fait maintenant. `false` : rien à changer.
    mutating func apply(_ action: LibraryChange.Action, at date: Date = Date()) -> Bool {
        switch action {
        case .saved(let isSaved, _):
            removed = !isSaved
            temp = false
            return true
        case .progress(let viewing):
            return recordProgress(viewing, now: date)
        case .finished(let videoId, let nextId):
            // Durée prise telle quelle : le lecteur a déjà écarté les clips d'erreur.
            guard state.videoId == videoId, state.duration > 0,
                  Double(state.timeOffset) >= Double(state.duration) * SeriesGuide.creditsThreshold else { return false }
            finish(nextId: nextId)
            return true
        case .leftContinueWatching:
            state.timeOffset = 0
            return true
        }
    }

    /// Applique un changement resté en attente. Si le titre a été regardé ailleurs
    /// depuis, la position la plus récente gagne ; il ne reste du nôtre que ce qui
    /// s'y ajoute : un épisode vu, un titre ajouté ou retiré. `accountDate` : date
    /// du titre sur le compte, qui bouge aussi quand on l'ajoute ou le retire.
    mutating func replay(_ change: LibraryChange, accountDate: Date) -> Bool {
        // Les dates du compte s'arrêtent à la milliseconde. Égale : notre envoi
        // était passé, seule la réponse s'est perdue.
        let isOlder = accountDate.timeIntervalSince(change.date) > -0.002
        if !isOlder, apply(change.action, at: change.date) {
            mtime = DateParsing.nowString(change.date)
            return true
        }
        switch change.action {
        case .saved(let isSaved, let was):
            guard isInLibrary != isSaved, was.map({ $0 == isInLibrary }) ?? isSaved else { return false }
            removed = !isSaved
            temp = false
        case .progress(var viewing):
            if isUntouched(since: change.date, origin: viewing.origin), recordProgress(viewing, now: change.date) { break }
            viewing.keepsPlace = false
            var ours = self
            guard type == "series", ours.recordProgress(viewing, now: change.date),
                  ours.state.watched != state.watched else { return false }
            state.watched = ours.state.watched
        case .finished:
            // Vrai quelle que soit la date : le titre en est à ce générique.
            guard apply(change.action) else { return false }
        case .leftContinueWatching:
            guard isUntouched(since: change.date, origin: nil) else { return false }
            state.timeOffset = 0
        }
        mtime = DateParsing.nowString()
        return true
    }

    /// Personne n'a regardé ni déplacé la reprise depuis. Sans point de départ
    /// connu, zéro après avoir été regardé veut dire terminé ailleurs, ou retiré
    /// de « Reprendre ».
    private func isUntouched(since date: Date, origin: LibraryChange.Viewing.Place?) -> Bool {
        let watched = state.lastWatched.flatMap(DateParsing.date)
        if let watched, date.timeIntervalSince(watched) <= 0.002 { return false }
        if let origin { return origin == place }
        return watched == nil ? state.timeOffset == 0 : state.timeOffset > 0
    }

    var place: LibraryChange.Viewing.Place { .init(videoId: state.videoId, offsetMs: state.timeOffset) }
}

/// Journal des changements pas encore acceptés par le compte. Écrit **avant**
/// l'envoi : une app fermée en plein envoi, ou sans réseau, ne perd rien.
@MainActor
final class UnsentChanges {
    private static let key = "stremio.library.unsent"
    /// Au-delà, le titre a toutes les chances d'avoir été repris ailleurs.
    private static let lifetime: TimeInterval = 60 * 86_400

    private(set) var all: [LibraryChange]
    private var sending: Set<Int> = []
    private var nextId: Int
    /// Les préférences, et non un fichier : sur Apple TV, le système peut vider
    /// le reste à tout moment. Ni clé ni adresse de source n'y figurent.
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        let stored = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([LibraryChange].self, from: $0) } ?? []
        all = stored.filter { $0.date.timeIntervalSinceNow > -Self.lifetime }
        nextId = (stored.map(\.id).max() ?? 0) + 1
    }

    var isEmpty: Bool { all.isEmpty }
    var titles: [String] {
        var seen = Set<String>()
        return all.map(\.metaId).filter { seen.insert($0).inserted }
    }

    func changes(for metaId: String, upTo id: Int = .max) -> [LibraryChange] {
        all.filter { $0.metaId == metaId && $0.id <= id }
    }

    /// Note un changement, ou prolonge la lecture en cours. Renvoie son numéro.
    func add(metaId: String, type: String, name: String, poster: String?, _ action: LibraryChange.Action) -> Int {
        defer { save() }
        if case .progress(let next) = action,
           let index = all.lastIndex(where: { $0.metaId == metaId }), !sending.contains(all[index].id),
           case .progress(var viewing) = all[index].action, viewing.videoId == next.videoId {
            viewing.extend(with: next)
            all[index].action = .progress(viewing)
            all[index].date = Date()
            return all[index].id
        }
        let change = LibraryChange(id: nextId, metaId: metaId, type: type, name: name, poster: poster, action: action, date: Date())
        nextId += 1
        all.append(change)
        return change.id
    }

    /// Ceux-là partent : plus rien ne s'y ajoute tant que le compte n'a pas répondu.
    func beginSending(_ ids: [Int]) { sending.formUnion(ids) }

    func endSending(_ changes: [LibraryChange], accepted: Bool) {
        let ids = Set(changes.map(\.id))
        sending.subtract(ids)
        if accepted { all.removeAll { ids.contains($0.id) } } else { joinViewings() }
        save()
    }

    /// Réseau très lent : plusieurs positions du même épisode ont pu s'empiler.
    private func joinViewings() {
        var joined: [LibraryChange] = []
        for change in all {
            if case .progress(let next) = change.action, !sending.contains(change.id),
               let index = joined.lastIndex(where: { $0.metaId == change.metaId }), !sending.contains(joined[index].id),
               case .progress(var viewing) = joined[index].action, viewing.videoId == next.videoId {
                viewing.extend(with: next)
                joined[index].action = .progress(viewing)
                joined[index].date = change.date
            } else {
                joined.append(change)
            }
        }
        all = joined
    }

    func removeAll() {
        all = []
        sending = []
        save()
    }

    private func save() {
        guard let defaults else { return }
        if all.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
