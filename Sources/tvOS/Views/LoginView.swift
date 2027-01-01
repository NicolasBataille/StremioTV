import SwiftUI

/// Connexion au compte Stremio, ou accès sans compte. Par défaut : un code à
/// scanner, rien à taper à la télécommande.
struct LoginView: View {
    @Environment(SessionStore.self) private var session
    @State private var link = DeviceLink()
    @State private var usesPassword = false
    @State private var email = ""
    @State private var password = ""
    @FocusState private var focus: Field?

    private enum Field { case password, guest, email }
    private var canSubmit: Bool { email.contains("@") && !password.isEmpty }

    var body: some View {
        HStack(spacing: 110) {
            VStack(alignment: .leading, spacing: 34) {
                AppMark(size: 130)
                Text("StremioTV").font(.display(74))
                Text("Ta bibliothèque, tes add-ons et ta progression, sur grand écran.")
                    .font(.system(size: 32))
                    .foregroundStyle(Color.textSecondary)
                    .lineSpacing(5)
            }
            .frame(width: 620, alignment: .leading)

            Group {
                if usesPassword {
                    VStack(alignment: .leading, spacing: 26) { form }.onExitCommand(perform: closeForm)
                } else {
                    scan
                }
            }
            .frame(width: 830)
            .focusSection()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.ink.ignoresSafeArea())
        .task {
            guard let key = await link.waitForKey() else { return }
            // Hors de cette tâche : elle s'arrête avec l'écran de connexion.
            Task { await session.login(linkedKey: key) }
        }
    }

    // MARK: - Code à scanner

    private var scan: some View {
        VStack(alignment: .leading, spacing: 34) {
            HStack(alignment: .center, spacing: 48) {
                ZStack {
                    RoundedRectangle(cornerRadius: 30, style: .continuous).fill(link.code == nil ? Color.fillStrong : .white)
                    if let code = link.code {
                        QRCode(text: code.link).padding(20).transition(.opacity)
                    } else if link.isUnavailable {
                        Image(systemName: "wifi.exclamationmark").font(.system(size: 64)).foregroundStyle(Color.textSecondary)
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 372, height: 372)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 16) {
                    Text(link.isUnavailable ? "Code indisponible" : "Scanne avec ton téléphone").font(.system(size: 36, weight: .bold))
                    Text(link.isUnavailable
                         ? "Stremio ne répond pas. Nouvel essai dans un instant, ou connecte-toi avec ton mot de passe."
                         : "Connecte-toi sur le site de Stremio, la télé suit toute seule.")
                        .font(.system(size: 27))
                        .foregroundStyle(Color.textSecondary)
                        .lineSpacing(4)
                    if let code = link.code {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ou entre ce code sur link.stremio.com")
                                .font(.system(size: 23))
                                .foregroundStyle(Color.textTertiary)
                            Text(code.code)
                                .font(.system(size: 54, weight: .bold, design: .monospaced))
                                .tracking(10)
                                .accessibilityLabel(code.code.map(String.init).joined(separator: " "))
                                .accessibilityIdentifier("linkCode")
                        }
                        .padding(.top, 8)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .animation(.easeOut(duration: 0.3), value: link.code)
            error
            HStack(spacing: 24) {
                Button { usesPassword = true; focus = .email } label: {
                    Text("Mot de passe").frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle())
                .focused($focus, equals: .password)
                guest
            }
        }
    }

    // MARK: - Mot de passe

    @ViewBuilder private var form: some View {
        TextField("E-mail", text: $email)
            .textContentType(.username)
            .keyboardType(.emailAddress)
            .focused($focus, equals: .email)
        SecureField("Mot de passe", text: $password)
            .textContentType(.password)
        error
        Button { Task { await session.login(email: email, password: password) } } label: {
            Text("Se connecter").frame(maxWidth: .infinity)
        }
        .buttonStyle(PillButtonStyle(role: .primary))
        .disabled(!canSubmit)
        .opacity(canSubmit ? 1 : 0.45)
        HStack(spacing: 24) {
            Button { closeForm() } label: {
                Text("Scanner un code").frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle())
            guest
        }
        Text("Ton iPhone peut servir de clavier dès que tu choisis un champ.")
            .font(.system(size: 23))
            .foregroundStyle(Color.textTertiary)
    }

    private func closeForm() {
        usesPassword = false
        focus = .password
    }

    private var guest: some View {
        Button { session.continueAsGuest() } label: {
            Text("Explorer sans compte").frame(maxWidth: .infinity)
        }
        .buttonStyle(PillButtonStyle())
        .focused($focus, equals: .guest)
        .accessibilityIdentifier("guestButton")
    }

    @ViewBuilder private var error: some View {
        if let error = session.errorMessage {
            Label(error, systemImage: "exclamationmark.circle.fill")
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(Color.dawn)
        }
    }
}
