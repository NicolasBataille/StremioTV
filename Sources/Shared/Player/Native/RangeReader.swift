import Foundation

/// Lecture d'un fichier distant (ou local) à n'importe quel endroit, par blocs,
/// avec un peu d'avance sur la suite.
actor RangeReader {
    enum Failure: Error {
        /// Le serveur ne sait pas envoyer un morceau du fichier.
        case notSeekable
        case status(Int)
        case outOfBounds
    }

    private static let blockSize: Int64 = 2 << 20
    /// Blocs demandés d'avance, et gardés en mémoire (32 Mo).
    private static let readAhead = 3
    private static let kept = 16

    private let url: URL
    private let session: URLSession
    /// Adresse finale : les add-ons debrid redirigent, inutile de leur
    /// redemander le lien à chaque morceau.
    private var resolved: URL?
    private var size: Int64?
    private var blocks: [Int64: Task<Data, Error>] = [:]
    private var recent: [Int64] = []
    /// Blocs encore en route, et qui attend chacun.
    private var loading: Set<Int64> = []
    private var waiting: [Int64: Set<Int>] = [:]
    private var lastReader = 0

    init(url: URL, session: URLSession? = nil) {
        self.url = url
        self.session = session ?? {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            configuration.httpMaximumConnectionsPerHost = 4
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.urlCache = nil
            return URLSession(configuration: configuration)
        }()
    }

    deinit {
        for block in blocks.values { block.cancel() }
        session.invalidateAndCancel()
    }

    /// Taille du fichier, connue après la première lecture.
    var length: Int64 {
        get async throws {
            if size == nil, url.isFileURL { _ = try await block(0) } else if size == nil { try await resolve() }
            guard let size else { throw Failure.notSeekable }
            return size
        }
    }
    var finalURL: URL { resolved ?? url }

    /// Moins d'octets que demandé à la fin du fichier, jamais au milieu.
    func read(at offset: Int64, count: Int) async throws -> Data {
        guard offset >= 0, count >= 0 else { throw Failure.outOfBounds }
        let end = min(offset + Int64(count), try await length)
        guard offset < end else { return Data() }
        var result = Data(capacity: Int(end - offset))
        var position = offset
        while position < end {
            try Task.checkCancellation()
            let index = position / Self.blockSize
            let data = try await block(index)
            let start = Int(position - index * Self.blockSize)
            let stop = min(data.count, Int(end - index * Self.blockSize))
            guard start < stop else { throw Failure.outOfBounds }
            result.append(data[data.startIndex + start ..< data.startIndex + stop])
            position += Int64(stop - start)
        }
        return result
    }

    /// Seul le bloc attendu est redemandé, avec une pause qui s'allonge : un
    /// serveur en peine ne reçoit pas une rafale pour les blocs pris d'avance.
    private func block(_ index: Int64) async throws -> Data {
        lastReader += 1
        let reader = lastReader
        waiting[index, default: []].insert(reader)
        defer { leave(index, reader) }
        var attempt = 0
        while true {
            let wasAhead = blocks[index] != nil
            let task = load(index)
            // En avance seulement quand on lit à la suite, et que le serveur répond.
            if let size, attempt == 0, blocks[index - 1] != nil {
                let last = (size - 1) / Self.blockSize
                for next in index + 1 ... index + Int64(Self.readAhead) where next <= last { _ = load(next) }
            }
            do {
                return try await withTaskCancellationHandler { try await task.value } onCancel: {
                    Task { await self.abandon(index, by: reader) }
                }
            } catch {
                if blocks[index] == task { blocks[index] = nil }
                try Task.checkCancellation()
                if case Failure.notSeekable = error { throw error }
                // Lien périmé : on repart de l'adresse de l'add-on.
                if case Failure.status = error { resolved = nil }
                // Raté pendant la lecture d'avance : c'est peut-être déjà réparé.
                if wasAhead { continue }
                attempt += 1
                guard attempt < 4, !url.isFileURL else { throw error }
                try await Task.sleep(for: .milliseconds(400 << attempt))
            }
        }
    }

    private func leave(_ index: Int64, _ reader: Int) {
        waiting[index]?.remove(reader)
        if waiting[index]?.isEmpty == true { waiting[index] = nil }
    }

    /// Ce lecteur est parti ailleurs dans le film : ce que personne d'autre
    /// n'attend ne doit pas ralentir la suite.
    private func abandon(_ index: Int64, by reader: Int) {
        guard waiting[index]?.contains(reader) == true else { return }
        leave(index, reader)
        for block in index ... index + Int64(Self.readAhead) where loading.contains(block) && waiting[block] == nil {
            blocks.removeValue(forKey: block)?.cancel()
            recent.removeAll { $0 == block }
        }
    }

    private func load(_ index: Int64) -> Task<Data, Error> {
        recent.removeAll { $0 == index }
        recent.append(index)
        if let known = blocks[index] { return known }
        while recent.count > Self.kept { blocks.removeValue(forKey: recent.removeFirst())?.cancel() }
        loading.insert(index)
        let task = Task {
            defer { self.loading.remove(index) }
            return try await self.fetch(index)
        }
        blocks[index] = task
        return task
    }

    private func fetch(_ index: Int64) async throws -> Data {
        let start = index * Self.blockSize
        if url.isFileURL {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            if size == nil { size = Int64(try handle.seekToEnd()) }
            try handle.seek(toOffset: UInt64(start))
            return try handle.read(upToCount: Int(Self.blockSize)) ?? Data()
        }
        if resolved == nil { try await resolve() }
        guard let size, let resolved else { throw Failure.notSeekable }
        let (data, response) = try await session.data(for: Self.request(resolved, start, min(start + Self.blockSize, size) - 1))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 206 else { throw Failure.status(status) }
        guard data.count == Int(min(Self.blockSize, size - start)) else { throw URLError(.networkConnectionLost) }
        return data
    }

    /// Un octet, pour suivre les redirections, connaître la taille et s'assurer
    /// que le serveur sait découper. Seul l'en-tête est lu : sinon, ce serait
    /// tout le film.
    private func resolve() async throws {
        let (bytes, response) = try await session.bytes(for: Self.request(url, 0, 0))
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse else { throw Failure.notSeekable }
        guard http.statusCode == 206 else {
            throw http.statusCode == 200 ? Failure.notSeekable : Failure.status(http.statusCode)
        }
        guard let total = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int64($0) }),
              total > 0, size == nil || size == total else { throw Failure.notSeekable }
        size = total
        resolved = http.url ?? url
    }

    private static func request(_ url: URL, _ first: Int64, _ last: Int64) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("bytes=\(first)-\(last)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }
}
