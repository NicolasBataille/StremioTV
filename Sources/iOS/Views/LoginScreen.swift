import SwiftUI

/// Connexion au compte Stremio, ou accès sans compte.
struct LoginScreen: View {
    private enum Field { case email, password }

    @Environment(SessionStore.self) private var session
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var email = ""
    @State private var password = ""
    @State private var posters: [URL] = []
    @FocusState private var focus: Field?

    private var isWide: Bool { sizeClass == .regular }
    private var canSubmit: Bool { email.contains("@") && !password.isEmpty }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
                    if !isWide { Spacer(minLength: 0) }
                    heading
                    form
                }
                .frame(maxWidth: 420)
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: isWide ? .center : .bottom)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .background { wall.ignoresSafeArea() }
        .task { await loadPosters() }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 12) {
            AppMark(size: 60).padding(.bottom, 4)
            Text("StremioTV").font(.wide(.largeTitle)).foregroundStyle(Color.textPrimary)
            Text("Ta bibliothèque, tes add-ons et ta progression, partout avec toi.")
                .font(.body).foregroundStyle(Color.textSecondary).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("", text: $email, prompt: prompt("E-mail"))
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focus, equals: .email)
                .onSubmit { focus = .password }
                .modifier(FieldStyle(isFocused: focus == .email))
                .accessibilityLabel("E-mail")
            SecureField("", text: $password, prompt: prompt("Mot de passe"))
                .textContentType(.password)
                .submitLabel(.go)
                .focused($focus, equals: .password)
                .onSubmit(submit)
                .modifier(FieldStyle(isFocused: focus == .password))
                .accessibilityLabel("Mot de passe")
            if let error = session.errorMessage {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Color.dawn)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Se connecter", action: submit)
                .buttonStyle(PillButtonStyle(role: .play, fillsWidth: true))
                .disabled(!canSubmit)
                .opacity(canSubmit ? 1 : 0.5)
                .background(Color.ink, in: Capsule())
                .padding(.top, 6)
            Button("Explorer sans compte") { session.continueAsGuest() }
                .buttonStyle(PillButtonStyle(fillsWidth: true))
                .background(Color.ink, in: Capsule())
                .accessibilityIdentifier("guestButton")
        }
    }

    private func prompt(_ text: String) -> Text { Text(text).foregroundStyle(Color.textTertiary) }

    private func submit() {
        guard canSubmit else { return }
        focus = nil
        Task { await session.login(email: email, password: password) }
    }

    // MARK: - Mur d'affiches

    /// Les affiches du moment, penchées et fondues dans l'encre.
    private var wall: some View {
        GeometryReader { geometry in
            let width: CGFloat = isWide ? 190 : 124
            let columns = Int(geometry.size.width / width) + 3
            HStack(spacing: 12) {
                ForEach(0..<columns, id: \.self) { column in
                    VStack(spacing: 12) {
                        ForEach(0..<7, id: \.self) { row in
                            let index = column * 7 + row
                            RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.03))
                                .overlay { if !posters.isEmpty { RemoteImage(url: posters[index % posters.count], side: width * 1.5) { Color.clear } } }
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .frame(width: width, height: width * 1.5)
                        }
                    }
                    .offset(y: column.isMultiple(of: 2) ? 0 : -width * 0.7)
                }
            }
            .rotationEffect(.degrees(-9))
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .offset(y: -width)
            .overlay {
                if isWide {
                    RadialGradient(colors: [.ink, .ink.opacity(0.93), .ink.opacity(0.62)], center: .center, startRadius: 180, endRadius: 720)
                } else {
                    LinearGradient(stops: [
                        .init(color: .ink, location: 0), .init(color: .ink.opacity(0.97), location: 0.5),
                        .init(color: .ink.opacity(0.35), location: 0.8), .init(color: .ink.opacity(0.5), location: 1),
                    ], startPoint: .bottom, endPoint: .top)
                }
            }
            // Clavier ouvert, le texte remonte sur les affiches : elles s'effacent.
            .overlay { Color.ink.opacity(focus != nil && !isWide ? 0.72 : 0).animation(.easeOut(duration: 0.25), value: focus) }
            .clipped()
        }
        .background(Color.ink)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func loadPosters() async {
        guard posters.isEmpty else { return }
        let base = AddonRepository.cinemeta.base
        let found = (try? await AddonClient().catalog(base: base, type: "movie", id: "top")) ?? []
        withAnimation(.easeOut(duration: 0.6)) { posters = found.compactMap(\.posterURL) }
    }
}

private struct FieldStyle: ViewModifier {
    let isFocused: Bool
    func body(content: Content) -> some View {
        content
            .font(.body)
            .foregroundStyle(Color.textPrimary)
            .padding(.horizontal, 18)
            .frame(minHeight: 52)
            .background(Color.inkRaised.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isFocused ? Color.textPrimary.opacity(0.7) : .white.opacity(0.12), lineWidth: isFocused ? 1.5 : 1)
            }
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}
