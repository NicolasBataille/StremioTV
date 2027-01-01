import Foundation
import Network

/// Petit serveur web visible de cette seule app : le lecteur d'Apple ne lit un
/// flux HLS que par une adresse.
final class StreamServer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "stremiotv.flux")
    private let stream: MatroskaStream
    /// Dans l'adresse : une autre app de l'appareil ne peut pas la deviner.
    private let secret = UUID().uuidString
    private let onFailure: @Sendable (Error) -> Void

    /// `onFailure` : le fichier distant ne répond plus, même après plusieurs essais.
    init(stream: MatroskaStream, onFailure: @escaping @Sendable (Error) -> Void) throws {
        self.stream = stream
        self.onFailure = onFailure
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    deinit { listener.cancel() }

    /// Adresse du flux une fois le serveur prêt.
    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: self.queue)
            self.receive(on: connection, Data())
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { ready.resume() }
                case .failed(let error): once.run { ready.resume(throwing: error) }
                case .cancelled: once.run { ready.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        guard let port = listener.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)/\(secret)/index.m3u8") else {
            throw URLError(.cannotFindHost)
        }
        return url
    }

    func stop() { listener.cancel() }

    /// Faux après un passage de l'app en veille.
    var isAlive: Bool {
        get async {
            guard let port = listener.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)/\(secret)/index.m3u8") else { return false }
            let answer = try? await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1.5))
            return (answer?.1 as? HTTPURLResponse)?.statusCode == 200
        }
    }

    /// Écoute aussi pendant qu'une réponse se prépare (`current`) : c'est le seul
    /// moyen de savoir que le lecteur n'en veut plus (saut ailleurs, fermeture).
    private func receive(on connection: NWConnection, _ pending: Data, current: Task<Void, Never>? = nil) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 << 10) { [weak self] data, _, isComplete, error in
            guard let self, error == nil, let data, pending.count < 64 << 10 else {
                current?.cancel()
                return connection.cancel()
            }
            var request = pending + data
            guard let end = request.range(of: Data("\r\n\r\n".utf8)) else {
                return self.receive(on: connection, request, current: current)
            }
            let head = String(decoding: request[..<end.lowerBound], as: UTF8.self)
            request.removeSubrange(..<end.upperBound)
            let rest = Data(request)
            let parts = head.prefix { $0 != "\r\n" }.split(separator: " ")
            guard parts.count >= 2 else { return connection.cancel() }
            let path = String(parts[1]), isHead = parts[0] == "HEAD"

            let answer = Task {
                await withTaskCancellationHandler { await current?.value } onCancel: { current?.cancel() }
                guard !Task.isCancelled else { return }
                let (status, type, body) = await self.answer(path)
                guard !Task.isCancelled else { return }
                let header = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n\r\n"
                connection.send(content: Data(header.utf8) + (isHead ? Data() : body), completion: .contentProcessed { error in
                    if error != nil { connection.cancel() }
                })
            }
            self.receive(on: connection, rest, current: answer)
        }
    }

    private func answer(_ path: String) async -> (String, String, Data) {
        let parts = path.split(separator: "/")
        guard parts.count == 2, parts[0] == secret else { return ("404 Not Found", "text/plain", Data()) }
        switch parts[1] {
        case "index.m3u8": return ("200 OK", "application/vnd.apple.mpegurl", Data(await stream.playlist.utf8))
        case "init.mp4": return ("200 OK", "video/mp4", await stream.header)
        default:
            guard let index = Int(parts[1].prefix { $0 != "." }) else { return ("404 Not Found", "text/plain", Data()) }
            do {
                guard let data = try await stream.segment(index) else { return ("404 Not Found", "text/plain", Data()) }
                return ("200 OK", "video/iso.segment", data)
            } catch {
                if !(error is CancellationError), (error as? URLError)?.code != .cancelled { onFailure(error) }
                return ("503 Service Unavailable", "text/plain", Data())
            }
        }
    }
}

/// Exécute son contenu une seule fois. Toujours appelé depuis la même file.
private final class Once: @unchecked Sendable {
    private var isDone = false
    func run(_ body: () -> Void) {
        guard !isDone else { return }
        isDone = true
        body()
    }
}
