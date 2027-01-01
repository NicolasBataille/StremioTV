import SwiftUI

/// Mesures de l'interface tactile. Deux jeux de valeurs, choisis par la largeur
/// disponible (et non par l'appareil : un iPad en Split View est étroit).
struct Metrics: Equatable {
    var isWide = false

    var margin: CGFloat { isWide ? 32 : 16 }
    var posterWidth: CGFloat { isWide ? 150 : 112 }
    var posterHeight: CGFloat { posterWidth * 1.5 }
    var tileWidth: CGFloat { isWide ? 312 : 258 }
    var tileHeight: CGFloat { (tileWidth * 9 / 16).rounded() }
    var gap: CGFloat { isWide ? 16 : 10 }
    var shelfSpacing: CGFloat { isWide ? 36 : 30 }

    static let radius: CGFloat = 10
}

private struct MetricsKey: EnvironmentKey { static let defaultValue = Metrics() }

extension EnvironmentValues {
    var metrics: Metrics {
        get { self[MetricsKey.self] }
        set { self[MetricsKey.self] = newValue }
    }
}

/// Transmet les mesures adaptées à la classe de largeur courante.
private struct AdaptiveMetrics: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    func body(content: Content) -> some View {
        content.environment(\.metrics, Metrics(isWide: sizeClass == .regular))
    }
}

extension View {
    func adaptiveMetrics() -> some View { modifier(AdaptiveMetrics()) }
}

extension Font {
    /// Titre élargi qui suit la taille de texte choisie dans iOS.
    static func wide(_ style: Font.TextStyle, _ weight: Font.Weight = .bold) -> Font {
        .system(style, weight: weight).width(.expanded)
    }
}
