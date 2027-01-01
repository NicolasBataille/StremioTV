import SwiftUI

/// Connexion au compte Stremio, ou accès sans compte.
struct LoginView: View {
    @Environment(SessionStore.self) private var session
    @State private var email = ""
    @State private var password = ""

    private var canSubmit: Bool { email.contains("@") && !password.isEmpty }

    var body: some View {
        HStack(spacing: 130) {
            VStack(alignment: .leading, spacing: 34) {
                AppMark(size: 130)
                Text("StremioTV").font(.display(74))
                Text("Ta bibliothèque, tes add-ons et ta progression, sur grand écran.")
                    .font(.system(size: 32))
                    .foregroundStyle(Color.textSecondary)
                    .lineSpacing(5)
            }
            .frame(width: 680, alignment: .leading)

            VStack(alignment: .leading, spacing: 26) {
                TextField("E-mail", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                SecureField("Mot de passe", text: $password)
                    .textContentType(.password)
                if let error = session.errorMessage {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(Color.dawn)
                }
                Button { Task { await session.login(email: email, password: password) } } label: {
                    Text("Se connecter").frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(role: .primary))
                .disabled(!canSubmit)
                .opacity(canSubmit ? 1 : 0.45)
                Button { session.continueAsGuest() } label: {
                    Text("Explorer sans compte").frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle())
                .accessibilityIdentifier("guestButton")
                Text("Ton iPhone peut servir de clavier dès que tu choisis un champ.")
                    .font(.system(size: 23))
                    .foregroundStyle(Color.textTertiary)
            }
            .frame(width: 680)
            .focusSection()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.ink.ignoresSafeArea())
    }
}
