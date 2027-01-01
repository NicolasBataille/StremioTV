import Foundation

/// Client de l'API web Stremio (compte utilisateur + collection d'add-ons).
/// Contrat vérifié sur Stremio/stremio-core : tous les appels sont des POST
/// JSON vers `https://api.strem.io/api/<method>`, réponse `{result}` ou `{error}`.
struct StremioAPIClient {
    private let endpoint = Self.defaultEndpoint
    private let linkEndpoint = Self.defaultLinkEndpoint
    private let session: URLSession

    /// API officielle. En debug, `STREMIO_API_BASE` permet de viser un faux
    /// compte local pour les tests (jamais pris en compte en production).
    private static var defaultEndpoint: URL {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["STREMIO_API_BASE"], let url = URL(string: raw) {
            return url
        }
        #endif
        return URL(string: "https://api.strem.io/api/")!
    }

    /// Service de connexion par code, séparé du reste (`LINK_API_URL`).
    private static var defaultLinkEndpoint: URL {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["STREMIO_API_BASE"], let url = URL(string: raw + "v2/") {
            return url
        }
        #endif
        return URL(string: "https://link.stremio.com/api/v2/")!
    }

    init(session: URLSession = .shared) {
        self.session = session
    }

    func login(email: String, password: String) async throws -> AuthResponse {
        try await post(
            "login",
            body: ["type": "Login", "email": email, "password": password, "facebook": false],
            as: AuthResponse.self
        )
    }

    /// Re-valide un authKey stocké (au lancement) sans redemander le mot de passe.
    func loginWithToken(_ token: String) async throws -> AuthResponse {
        try await post(
            "loginWithToken",
            body: ["type": "LoginWithToken", "token": token],
            as: AuthResponse.self
        )
    }

    func addonCollection(authKey: String) async throws -> [APIAddon] {
        let response = try await post(
            "addonCollectionGet",
            body: ["type": "AddonCollectionGet", "authKey": authKey, "update": true],
            as: CollectionResponse.self
        )
        return response.addons
    }

    func logout(authKey: String) async {
        _ = try? await postData("logout", body: ["type": "Logout", "authKey": authKey])
    }

    // MARK: - Connexion par code

    func createLinkCode() async throws -> LinkCode {
        try await link("create", ["type": "Create"], as: LinkCode.self)
    }

    /// Clé du compte une fois le code validé. Avant, le service répond par une
    /// erreur, la même que pour un code périmé.
    func linkedKey(for code: LinkCode) async throws -> String {
        struct Key: Decodable { let authKey: String }
        return try await link("read", ["type": "Read", "code": code.code], as: Key.self).authKey
    }

    private func link<T: Decodable>(_ path: String, _ query: KeyValuePairs<String, String>, as type: T.Type) async throws -> T {
        var components = URLComponents(url: linkEndpoint.appending(path: path), resolvingAgainstBaseURL: true)
        components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components?.url else { throw AddonError.badURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await session.data(for: request)
        let envelope = try JSONDecoder().decode(APIEnvelope<T>.self, from: data)
        if let error = envelope.error { throw error }
        guard let result = envelope.result else { throw AddonError.decoding("réponse API vide") }
        return result
    }

    // MARK: - Bibliothèque (datastore — pas de tag "type" dans le body)

    private struct LibraryQuery: Encodable {
        let authKey: String
        var collection = "libraryItem"
        let ids: [String]
        let all: Bool
    }

    /// Toute la bibliothèque. Un élément illisible n'empêche pas les autres.
    func libraryGet(authKey: String) async throws -> [LibraryItem] {
        try await postEncodable("datastoreGet", body: LibraryQuery(authKey: authKey, ids: [], all: true),
                                as: [Lossy<LibraryItem>].self).compactMap(\.value)
    }

    /// Un seul titre, `nil` s'il n'est pas sur le compte. Illisible, c'est une
    /// erreur : le croire absent ferait écrire un élément vierge par-dessus.
    func libraryItem(_ id: String, authKey: String) async throws -> LibraryItem? {
        try await postEncodable("datastoreGet", body: LibraryQuery(authKey: authKey, ids: [id], all: false),
                                as: [LibraryItem].self).first { $0.id == id }
    }

    /// `true` si le serveur a accepté l'envoi.
    func libraryPut(authKey: String, items: [LibraryItem]) async -> Bool {
        struct Body: Encodable { let authKey: String; let collection: String; let changes: [LibraryItem] }
        struct Reply: Decodable { let result: JSONValue?; let error: APIErrorBody? }
        guard let data = try? await postEncodableRaw(
            "datastorePut",
            body: Body(authKey: authKey, collection: "libraryItem", changes: items)
        ), let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return false }
        return reply.error == nil && reply.result != nil
    }

    // MARK: - Internals

    private func post<T: Decodable>(_ path: String, body: [String: Any], as type: T.Type) async throws -> T {
        let data = try await postData(path, body: body)
        let envelope = try JSONDecoder().decode(APIEnvelope<T>.self, from: data)
        if let error = envelope.error { throw error }
        guard let result = envelope.result else { throw AddonError.decoding("réponse API vide") }
        return result
    }

    private func postData(_ path: String, body: [String: Any]) async throws -> Data {
        guard let url = URL(string: path, relativeTo: endpoint) else { throw AddonError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AddonError.http(-1) }
        // L'API Stremio renvoie 200 même pour les erreurs métier (portées par le body).
        guard (200..<500).contains(http.statusCode) else { throw AddonError.http(http.statusCode) }
        return data
    }

    private func postEncodable<B: Encodable, T: Decodable>(_ path: String, body: B, as type: T.Type) async throws -> T {
        let data = try await postEncodableRaw(path, body: body)
        let envelope = try JSONDecoder().decode(APIEnvelope<T>.self, from: data)
        if let error = envelope.error { throw error }
        guard let result = envelope.result else { throw AddonError.decoding("réponse API vide") }
        return result
    }

    @discardableResult
    private func postEncodableRaw<B: Encodable>(_ path: String, body: B) async throws -> Data {
        guard let url = URL(string: path, relativeTo: endpoint) else { throw AddonError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AddonError.http(-1) }
        guard (200..<500).contains(http.statusCode) else { throw AddonError.http(http.statusCode) }
        return data
    }
}
