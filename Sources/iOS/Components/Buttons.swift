import SwiftUI

/// Grand bouton-pilule. Violet = lecture, et rien d'autre.
struct PillButtonStyle: ButtonStyle {
    /// `play` : violet, lancer une lecture. `primary` : l'action attendue quand il n'y a rien à lire.
    enum Role { case play, primary, plain }
    var role: Role = .plain
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(role == .primary ? Color.ink : .white)
            .padding(.horizontal, 24)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 50)
            .background(background, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var background: Color {
        switch role {
        case .play: return .brand
        case .primary: return .textPrimary
        case .plain: return .fillStrong
        }
    }
}

/// Vignette : léger retrait sous le doigt.
struct TileButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Ligne de liste : s'éclaire sous le doigt.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Action secondaire : pictogramme et mot, l'un sous l'autre.
struct ActionLabel<Icon: View>: View {
    let title: String
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        VStack(spacing: 7) {
            icon().font(.system(size: 21, weight: .medium)).frame(height: 26)
            Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(Color.textPrimary)
        .frame(maxWidth: .infinity, minHeight: 56)
        .contentShape(Rectangle())
    }
}

extension ActionLabel where Icon == Image {
    init(_ title: String, systemImage: String) {
        self.init(title: title) { Image(systemName: systemImage) }
    }
}

/// Filtre en pilule.
struct Chip: View {
    let title: String
    let isSelected: Bool
    var count: Int?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if let count { Text("\(count)").monospacedDigit().opacity(0.6) }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isSelected ? Color.ink : Color.textPrimary)
            .padding(.horizontal, 15)
            .frame(minHeight: 36)
            .background(isSelected ? Color.textPrimary : Color.fill, in: Capsule())
            // Cible tactile de 44 pt autour d'une pilule de 36.
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Rangée de filtres qui défile, calée sur la marge de l'écran.
struct ChipBar<Content: View>: View {
    var leadingInset: CGFloat?
    @ViewBuilder var content: () -> Content
    @Environment(\.metrics) private var metrics

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content() }
        }
        .contentMargins(.horizontal, leadingInset ?? metrics.margin, for: .scrollContent)
    }
}
