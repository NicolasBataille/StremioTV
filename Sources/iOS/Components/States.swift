import SwiftUI

/// Écran vide, en attente ou en erreur : ce qui se passe, et quoi faire.
struct StageMessage: View {
    let icon: String
    let title: String
    let detail: String
    var actionTitle: String?
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Color.textTertiary)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            Text(title)
                .font(.wide(.title3))
                .foregroundStyle(Color.textPrimary)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(Color.textSecondary)
                .lineSpacing(2)
            if let actionTitle {
                Button(actionTitle, action: action).buttonStyle(PillButtonStyle(role: .primary)).padding(.top, 10)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 400)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
    }
}

/// Place réservée pendant un chargement. Respiration lente, ou fixe si l'on a
/// demandé moins d'animations.
struct Skeleton: View {
    var radius: CGFloat = Metrics.radius
    @State private var isBright = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(.white.opacity(isBright ? 0.11 : 0.06))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { isBright = true }
            }
            .accessibilityHidden(true)
    }
}

/// Image d'ambiance d'un titre, cadrée pour remplir l'espace.
struct Backdrop: View {
    let url: URL?
    var side: CGFloat = 640

    var body: some View {
        Color.ink
            .overlay { RemoteImage(url: url, side: side) { Color.ink } }
            .clipped()
            // `clipped` coupe l'image, pas sa zone tactile : elle prendrait les
            // touchers de la page voisine.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Voile d'une image plus haute que large : net en haut, encre en bas, avec un
/// peu d'ombre sous la barre d'état.
struct PortraitScrim: View {
    var body: some View {
        ZStack {
            LinearGradient(stops: [
                .init(color: .ink, location: 0), .init(color: .ink.opacity(0.92), location: 0.22),
                .init(color: .ink.opacity(0.55), location: 0.42), .init(color: .ink.opacity(0), location: 0.68),
            ], startPoint: .bottom, endPoint: .top)
            LinearGradient(stops: [
                .init(color: .ink.opacity(0.55), location: 0), .init(color: .ink.opacity(0), location: 0.22),
            ], startPoint: .top, endPoint: .bottom)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// Grand titre sur iPhone. Sur iPad, la barre latérale dit déjà où l'on est :
    /// le titre reste dans la barre, au centre du contenu.
    func sectionTitleDisplay() -> some View {
        navigationBarTitleDisplayMode(UIDevice.current.userInterfaceIdiom == .pad ? .inline : .large)
    }

    /// Une image qui monte jusqu'en haut de l'écran n'a pas besoin du voile que
    /// le système pose sous la barre de navigation.
    @ViewBuilder func clearTopEdge(_ isClear: Bool = true) -> some View {
        if #available(iOS 26.0, *) { scrollEdgeEffectHidden(isClear, for: .top) } else { self }
    }
}
