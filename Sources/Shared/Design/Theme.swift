import SwiftUI

/// Système visuel commun. Parti pris : une salle obscure. L'image du titre
/// remplit l'écran et porte toute la couleur ; l'interface reste en blanc sur
/// encre, et le violet de Stremio ne sert qu'à dire « en cours » et « lecture ».
extension Color {
    /// Violet Stremio.
    static let brand = Color(red: 0.545, green: 0.361, blue: 0.965)
    /// Violet éclairci, lisible en petit texte sur fond sombre.
    static let brandSoft = Color(red: 0.765, green: 0.682, blue: 1.0)
    /// Fond de l'app : presque noir, tiré vers le violet.
    static let ink = Color(red: 0.039, green: 0.035, blue: 0.059)
    /// Fond des panneaux posés sur l'encre.
    static let inkRaised = Color(red: 0.090, green: 0.082, blue: 0.125)
    /// Notes.
    static let gold = Color(red: 0.961, green: 0.773, blue: 0.318)
    /// Annonces de sortie (« À venir »).
    static let dawn = Color(red: 1.0, green: 0.686, blue: 0.482)

    static let textPrimary = Color(red: 0.965, green: 0.957, blue: 0.984)
    static let textSecondary = Color(red: 0.965, green: 0.957, blue: 0.984).opacity(0.68)
    static let textTertiary = Color(red: 0.965, green: 0.957, blue: 0.984).opacity(0.46)

    static let fill = Color.white.opacity(0.10)
    static let fillStrong = Color.white.opacity(0.18)
}

extension Font {
    /// Titres : SF Pro élargi, qui donne leur carrure aux grandes lignes.
    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight).width(.expanded)
    }

    /// Codes et chiffres d'épisodes : SF Pro resserré.
    static func numeral(_ size: CGFloat, weight: Font.Weight = .heavy) -> Font {
        .system(size: size, weight: weight).width(.compressed)
    }
}

/// Voile de lisibilité sous le texte : sombre à gauche et en bas, l'image reste
/// nette en haut à droite.
struct BackdropScrim: View {
    var body: some View {
        ZStack {
            LinearGradient(stops: [
                .init(color: .ink, location: 0), .init(color: .ink.opacity(0.92), location: 0.28),
                .init(color: .ink.opacity(0.35), location: 0.62), .init(color: .ink.opacity(0.05), location: 1),
            ], startPoint: .bottom, endPoint: .top)
            LinearGradient(stops: [
                .init(color: .ink.opacity(0.94), location: 0), .init(color: .ink.opacity(0.62), location: 0.32),
                .init(color: .ink.opacity(0), location: 0.68),
            ], startPoint: .leading, endPoint: .trailing)
        }
    }
}

/// Logo officiel du titre, ou son nom composé en grand si le logo n'existe pas.
struct TitleLogo: View {
    let name: String
    let url: URL?
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    var fontSize: CGFloat
    var alignment: Alignment = .bottomLeading

    var body: some View {
        RemoteImage(url: url, side: maxWidth, contentMode: .fit, isLogo: true) {
            Text(name)
                .font(.display(fontSize))
                .foregroundStyle(Color.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .multilineTextAlignment(alignment.horizontal == .center ? .center : .leading)
                .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: alignment)
        }
        .foregroundStyle(Color.textPrimary)
        .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: alignment)
        .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(.isHeader)
    }
}

/// « 2024 · 2 h 46 · ★ 8,5 · Science-fiction ».
struct MetaLine: View {
    let releaseInfo: String?
    let runtime: String?
    let rating: String?
    let genres: [String]?
    var genreLimit = 2

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Text("  ·  ").foregroundStyle(Color.textTertiary) }
                item
            }
        }
        .foregroundStyle(Color.textSecondary)
        .lineLimit(1)
    }

    private var items: [Text] {
        var items: [Text] = []
        if let rating, let value = Double(rating), value > 0 {
            items.append(Text("\(Image(systemName: "star.fill")) \(rating.replacingOccurrences(of: ".", with: ","))")
                .foregroundStyle(Color.gold).fontWeight(.semibold))
        }
        if let releaseInfo { items.append(Text(releaseInfo)) }
        if let runtime = DurationLabel.runtime(runtime) { items.append(Text(runtime)) }
        if let genres, !genres.isEmpty {
            items.append(Text(genres.prefix(genreLimit).map(GenreNames.display).joined(separator: ", ")))
        }
        return items
    }
}

/// Étiquette compacte : « 4K », « À venir »…
struct Tag: View {
    let text: String
    var color: Color = .textPrimary
    var size: CGFloat
    var filled = false

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(filled ? Color.ink : color)
            .padding(.horizontal, size * 0.5)
            .padding(.vertical, size * 0.2)
            .background(filled ? color : color.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.35))
            .lineLimit(1)
            .fixedSize()
    }
}

/// Barre de progression fine.
struct ProgressLine: View {
    let value: Double
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(.white.opacity(0.28))
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.brand)
                        .frame(width: max(height, geometry.size.width * min(1, max(0, value))))
                }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Fond d'une image absente : le nom du titre, jamais un carré gris muet.
struct PosterFallback: View {
    let name: String
    var size: CGFloat

    var body: some View {
        LinearGradient(colors: [Color(red: 0.17, green: 0.15, blue: 0.25), .inkRaised],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Text(name)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(Color.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(size * 0.7)
            }
    }
}
