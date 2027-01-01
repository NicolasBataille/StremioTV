import Foundation

/// Interroge **en parallèle** les add-ons capables de fournir des sources (ou des
/// sous-titres) pour un titre, au lieu de tous les add-ons l'un après l'autre.
struct StreamResolver: Sendable {
    /// Délai laissé aux add-ons lents une fois une première source lisible trouvée.
    static let graceAfterFirstResult: Duration = .milliseconds(2500)

    let addons: [InstalledAddon]

    /// Add-ons déclarant la ressource pour ce type et cet identifiant.
    static func providers(of resource: String, type: String, id: String, in addons: [InstalledAddon]) -> [InstalledAddon] {
        addons.filter { addon in
            // Manifest inconnu (ajout manuel) : on tente.
            guard let manifest = addon.manifest else { return true }
            return manifest.provides(resource, type: type, id: id)
        }
    }

    var hasStreamProvider: Bool {
        addons.contains { $0.manifest?.provides("stream") ?? ($0.source == .manual) }
    }

    /// Émet la liste cumulée à chaque réponse d'add-on, dans l'ordre des add-ons.
    func streams(type: String, id: String) -> AsyncStream<[StreamItem]> {
        let providers = Self.providers(of: "stream", type: type, id: id, in: addons)
        return AsyncStream { continuation in
            let task = Task {
                var byOrder: [Int: [StreamItem]] = [:]
                await withTaskGroup(of: (Int, [StreamItem]).self) { group in
                    for (index, addon) in providers.enumerated() {
                        group.addTask {
                            let found = (try? await AddonClient().streams(base: addon.base, type: type, id: id)) ?? []
                            return (index, found.map {
                                var stream = $0
                                stream.sourceBase = addon.base
                                stream.sourceName = addon.manifest?.name ?? addon.name
                                return stream
                            })
                        }
                    }
                    for await (index, found) in group where !found.isEmpty {
                        byOrder[index] = found
                        continuation.yield(byOrder.keys.sorted().flatMap { byOrder[$0] ?? [] })
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func subtitles(type: String, id: String) async -> [SubtitleItem] {
        let providers = addons.filter { $0.manifest?.provides("subtitles") ?? false }
        return await withTaskGroup(of: (Int, [SubtitleItem]).self) { group in
            for (index, addon) in providers.enumerated() {
                group.addTask {
                    (index, (try? await AddonClient().subtitles(base: addon.base, type: type, id: id)) ?? [])
                }
            }
            var byOrder: [Int: [SubtitleItem]] = [:]
            for await (index, found) in group { byOrder[index] = found }
            return byOrder.keys.sorted().flatMap { byOrder[$0] ?? [] }
        }
    }
}
