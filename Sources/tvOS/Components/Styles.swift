import SwiftUI

/// Mesures communes de l'interface TV (canevas 1920 × 1080).
enum Stage {
    static let margin: CGFloat = 80
    static let posterWidth: CGFloat = 220
    static let posterHeight: CGFloat = 330
    static let wideWidth: CGFloat = 410
    static let wideHeight: CGFloat = 231
    static let radius: CGFloat = 14
}

/// Vignette : l'élément visé grandit et s'entoure de blanc. Même signal partout.
struct TileButtonStyle: ButtonStyle {
    var radius: CGFloat = Stage.radius
    var scale: CGFloat = 1.07

    func makeBody(configuration: Configuration) -> some View {
        TileBody(configuration: configuration, radius: radius, scale: scale)
    }

    private struct TileBody: View {
        let configuration: Configuration
        let radius: CGFloat
        let scale: CGFloat
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: radius + 5, style: .continuous)
                        .strokeBorder(.white, lineWidth: 4)
                        .padding(-7)
                        .opacity(isFocused ? 1 : 0)
                }
                .scaleEffect(configuration.isPressed ? 1.01 : (isFocused ? scale : 1))
                .shadow(color: .black.opacity(isFocused ? 0.55 : 0), radius: 24, y: 16)
                .zIndex(isFocused ? 1 : 0)
                .animation(.spring(response: 0.3, dampingFraction: 0.78), value: isFocused)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

/// Bouton-pilule : blanc plein quand il est visé.
struct PillButtonStyle: ButtonStyle {
    enum Role { case primary, secondary }
    var role: Role = .secondary

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, role: role)
    }

    private struct PillBody: View {
        let configuration: Configuration
        let role: Role
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .font(.system(size: 29, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(isFocused ? Color.ink : Color.textPrimary)
                .padding(.horizontal, 34)
                .frame(height: 70)
                .background(isFocused ? Color.white : (role == .primary ? Color.brand : Color.fillStrong), in: Capsule())
                .scaleEffect(configuration.isPressed ? 0.98 : (isFocused ? 1.06 : 1))
                .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 18, y: 10)
                .animation(.spring(response: 0.28, dampingFraction: 0.8), value: isFocused)
        }
    }
}

/// Filtre ou onglet secondaire : sélectionné = blanc cassé, visé = blanc plein.
struct ChipButtonStyle: ButtonStyle {
    var isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(configuration: configuration, isSelected: isSelected)
    }

    private struct ChipBody: View {
        let configuration: Configuration
        let isSelected: Bool
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .font(.system(size: 26, weight: isSelected ? .semibold : .medium))
                .lineLimit(1)
                .foregroundStyle(isFocused ? Color.ink : (isSelected ? Color.textPrimary : Color.textSecondary))
                .padding(.horizontal, 26)
                .frame(height: 56)
                .background(isFocused ? Color.white : (isSelected ? Color.fillStrong : .clear), in: Capsule())
                .scaleEffect(isFocused ? 1.05 : 1)
                .animation(.spring(response: 0.26, dampingFraction: 0.82), value: isFocused)
        }
    }
}

/// Ligne de liste : panneau discret, blanc quand il est visé.
struct RowButtonStyle: ButtonStyle {
    var padding: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, padding: padding)
    }

    private struct RowBody: View {
        let configuration: Configuration
        let padding: CGFloat
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .environment(\.rowIsFocused, isFocused)
                .foregroundStyle(isFocused ? Color.ink : Color.textPrimary)
                .padding(.horizontal, padding)
                .padding(.vertical, padding * 0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isFocused ? Color.white : Color.fill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .scaleEffect(isFocused ? 1.02 : 1)
                .animation(.spring(response: 0.26, dampingFraction: 0.85), value: isFocused)
        }
    }
}

private struct RowIsFocusedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Vrai dans une ligne visée : les textes secondaires s'adaptent au fond blanc.
    var rowIsFocused: Bool {
        get { self[RowIsFocusedKey.self] }
        set { self[RowIsFocusedKey.self] = newValue }
    }
}

/// Texte secondaire lisible sur fond sombre comme sur ligne visée.
struct RowDetail: View {
    let text: String
    var size: CGFloat = 23
    @Environment(\.rowIsFocused) private var isFocused

    var body: some View {
        Text(text)
            .font(.system(size: size))
            .foregroundStyle(isFocused ? Color.ink.opacity(0.66) : Color.textSecondary)
    }
}

/// Titre de page.
struct PageTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.display(52))
            .foregroundStyle(Color.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Message plein écran (vide, erreur) avec, si besoin, une action.
struct StageMessage: View {
    let icon: String
    let title: String
    let detail: String
    var actionTitle: String?
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: icon)
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(Color.brandSoft)
            Text(title).font(.display(38)).foregroundStyle(Color.textPrimary)
            Text(detail)
                .font(.system(size: 28))
                .foregroundStyle(Color.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 860)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(PillButtonStyle(role: .primary))
                    .padding(.top, 14)
            }
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }
}
