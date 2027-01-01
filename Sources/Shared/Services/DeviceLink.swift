import CoreImage.CIFilterBuiltins
import Observation
import SwiftUI

/// Connexion sans rien taper : l'app affiche un code, la personne le scanne et
/// se connecte sur le site de Stremio, l'app reçoit sa clé. Le mot de passe ne
/// passe jamais par ici (`models/link.rs` de `stremio-core`).
@Observable
@MainActor
final class DeviceLink {
    private(set) var code: LinkCode?
    /// Le service de codes ne répond pas : il reste l'adresse et le mot de passe.
    private(set) var isUnavailable = false

    /// Aucune durée de vie n'est annoncée : on change de code avant qu'il vieillisse.
    private static let lifetime: TimeInterval = 600
    private let pollInterval: Duration
    private let api: StremioAPIClient

    init(api: StremioAPIClient = StremioAPIClient(), pollInterval: Duration = .seconds(3)) {
        self.api = api
        self.pollInterval = pollInterval
    }

    /// Attend la validation et renvoie la clé. `nil` : l'écran a été quitté.
    func waitForKey() async -> String? {
        var previous: LinkCode?
        while !Task.isCancelled {
            guard let fresh = try? await api.createLinkCode() else {
                if Task.isCancelled { return nil }
                isUnavailable = code == nil
                try? await Task.sleep(for: .seconds(5))
                continue
            }
            isUnavailable = false
            code = fresh
            let expiry = Date().addingTimeInterval(Self.lifetime)
            while !Task.isCancelled, Date() < expiry {
                try? await Task.sleep(for: pollInterval)
                // Le code précédent compte encore : la personne est peut-être en
                // train de se connecter avec.
                for candidate in [fresh, previous].compactMap({ $0 }) where !Task.isCancelled {
                    if let key = try? await api.linkedKey(for: candidate) { return key }
                }
            }
            previous = fresh
        }
        return nil
    }
}

/// Code affiché et adresse à ouvrir (`https://link.stremio.com/5VR8`).
struct LinkCode: Decodable, Equatable, Sendable {
    let code: String
    let link: String
}

/// QR code net à toute taille : un carré par module, jamais flou.
struct QRCode: View {
    let text: String

    var body: some View {
        if let image = Self.image(text) {
            Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
        }
    }

    static func image(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
