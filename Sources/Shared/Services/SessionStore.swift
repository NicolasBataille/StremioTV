import Foundation
import Observation

/// État d'authentification de l'utilisateur et orchestration du chargement
/// des add-ons du compte.
@Observable
@MainActor
final class SessionStore {
    enum Status: Equatable {
        case loggedOut    // écran de connexion
        case working      // login / restauration en cours
        case guest        // utilisation sans compte (Cinemeta + ajouts manuels)
        case loggedIn     // connecté au compte Stremio
    }

    private(set) var status: Status = .working
    private(set) var user: APIUser?
    private(set) var errorMessage: String?

    let repository = AddonRepository()
    let library = LibraryStore(unsent: UnsentChanges(defaults: .standard))

    private let api = StremioAPIClient()
    private let keychain = KeychainStore()
    private let authAccount = "authKey"
    private let emailKey = "stremio.account.email"

    /// Adresse du compte, retenue pour l'afficher dès l'ouverture.
    private(set) var email: String?

    init() {
        library.loadEpisodes = { [repository] id in
            let model = DetailViewModel()
            await model.loadMeta(preview: MetaPreview(id: id, type: "series", name: "", poster: nil, posterShape: nil,
                                                      background: nil, description: nil), addons: repository.addons)
            return WatchedField.order(model.meta?.videos ?? [])
        }
    }

    var isReady: Bool { status == .loggedIn || status == .guest }

    /// Renvoie vers l'écran de connexion (depuis le mode invité).
    func requestLogin() {
        status = .loggedOut
    }

    /// Connecte la session à partir d'un authKey déjà obtenu (utilisé pour les
    /// tests : injecté localement, sans que le mot de passe transite).
    func bootstrap(authKey: String) async {
        keychain.set(authKey, for: authAccount)
        await restore()
    }

    /// Au lancement : restaure la session depuis le Keychain. Si les add-ons du
    /// compte sont déjà connus, l'app s'ouvre aussitôt et se met à jour derrière ;
    /// une coupure réseau ne renvoie donc plus à l'écran de connexion.
    func restore() async {
        guard let key = keychain.get(authAccount) else {
            status = .loggedOut
            return
        }
        email = UserDefaults.standard.string(forKey: emailKey)
        let knowsAccount = repository.hasAccountAddons
        status = knowsAccount ? .loggedIn : .working

        // La bibliothèque part en même temps que les add-ons : « Reprendre » est
        // la première chose que l'on cherche en ouvrant l'app.
        library.usesAccount = true
        let libraryReady = Task { await library.refresh() }
        do {
            let addons = try await api.addonCollection(authKey: key)
            repository.setAccountAddons(addons)
            await libraryReady.value
            status = .loggedIn
        } catch let error as APIErrorBody where error.code == APIErrorBody.sessionMissing {
            // Le serveur ne connaît plus cette clé : il faut se reconnecter.
            errorMessage = knowsAccount ? "Ta session a expiré. Reconnecte-toi." : error.message
            status = .loggedOut
        } catch {
            // Réseau ou réponse illisible : la clé est conservée.
            if !knowsAccount {
                errorMessage = "Connexion à Stremio impossible. Vérifie ton réseau."
                status = .loggedOut
            }
        }
    }

    func login(email: String, password: String) async {
        status = .working
        errorMessage = nil
        do {
            let auth = try await api.login(email: email, password: password)
            await finishLogin(auth)
        } catch {
            errorMessage = error.localizedDescription
            status = .loggedOut
        }
    }

    /// Connexion par code : la clé est déjà valable, il reste à savoir à qui elle est.
    func login(linkedKey key: String) async {
        status = .working
        errorMessage = nil
        // Sans l'adresse, on ne saurait pas si c'est toujours le même compte, et
        // ce qui attend d'être envoyé serait jeté : on insiste.
        let attempts = library.hasUnsentChanges ? 3 : 1
        for attempt in 1...attempts {
            if let auth = try? await api.loginWithToken(key) { return await finishLogin(auth) }
            if attempt < attempts { try? await Task.sleep(for: .seconds(attempt)) }
        }
        await finishLogin(AuthResponse(authKey: key, user: nil))
    }

    func continueAsGuest() {
        library.usesAccount = false
        library.clear(keepingUnsent: true)
        status = .guest
    }

    func logout() async {
        let key = keychain.get(authAccount)
        if key != nil { await library.sendBeforeLeaving() }
        keychain.delete(authAccount)
        user = nil
        email = nil
        UserDefaults.standard.removeObject(forKey: emailKey)
        repository.clearAccountAddons()
        library.clear()
        status = .loggedOut
        // En dernier : un serveur muet ne retient pas l'écran.
        if let key { await api.logout(authKey: key) }
    }

    /// Recharge la collection d'add-ons depuis le compte.
    func refreshAddons() async {
        guard let key = keychain.get(authAccount) else { return }
        if let addons = try? await api.addonCollection(authKey: key) {
            repository.setAccountAddons(addons)
        }
    }

    private func finishLogin(_ auth: AuthResponse) async {
        // Rien d'un compte précédent ne doit passer dans celui-ci. Même compte
        // (session expirée) : ce qui attendait d'être envoyé l'est toujours.
        let isSameAccount = auth.user?.email != nil && auth.user?.email == UserDefaults.standard.string(forKey: emailKey)
        library.clear(keepingUnsent: isSameAccount)
        keychain.set(auth.authKey, for: authAccount)
        library.usesAccount = true
        user = auth.user
        email = auth.user?.email
        UserDefaults.standard.set(email, forKey: emailKey)
        if let addons = try? await api.addonCollection(authKey: auth.authKey) {
            repository.setAccountAddons(addons)
        }
        await library.refresh()
        status = .loggedIn
    }
}
