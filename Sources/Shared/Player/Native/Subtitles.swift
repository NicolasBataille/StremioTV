import UIKit

/// Un sous-titre à l'écran pendant un moment.
/// `@unchecked` : texte et image ne changent plus une fois créés.
struct SubtitleCue: @unchecked Sendable {
    enum Content {
        case text(NSAttributedString, isTop: Bool)
        /// Image et sa place, de 0 à 1, dans la vidéo.
        case image(CGImage, CGRect)
    }
    let startMs: Int64
    var endMs: Int64
    let content: Content
}

enum SubtitleText {
    /// Fichier SRT ou VTT.
    static func cues(in data: Data) -> [SubtitleCue] {
        // Beaucoup de vieux sous-titres français ne sont pas en UTF-8. L'UTF-16 ne
        // se reconnaît qu'à sa marque : sans elle, n'importe quel texte y passe.
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let text = String(data: data, encoding: isUTF16 ? .utf16 : .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? ""
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        var found: [SubtitleCue] = []
        var index = 0
        while index < lines.count {
            let parts = lines[index].components(separatedBy: "-->")
            index += 1
            guard parts.count == 2, let start = time(parts[0]),
                  let end = time(parts[1].trimmingCharacters(in: .whitespaces).prefix { $0 != " " }) else { continue }
            var body: [Substring] = []
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                body.append(lines[index])
                index += 1
            }
            if let content = content(body.joined(separator: "\n")) {
                found.append(SubtitleCue(startMs: start, endMs: end, content: content))
            }
        }
        return found.sorted { $0.startMs < $1.startMs }
    }

    /// `01:02:03,456`, `02:03.456`.
    private static func time(_ text: some StringProtocol) -> Int64? {
        let parts = text.trimmingCharacters(in: CharacterSet.whitespaces.union(["\u{FEFF}"]))
            .replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(parts.count), let seconds = Double(parts[parts.count - 1]), (0..<60).contains(seconds) else { return nil }
        var minutes = 0
        for part in parts.dropLast() {
            guard let value = Int(part), (0..<1000).contains(value) else { return nil }
            minutes = minutes * 60 + value
        }
        return Int64(minutes) * 60_000 + Int64((seconds * 1000).rounded())
    }

    /// Texte d'un bloc Matroska.
    static func content(_ data: Data, codec: String) -> SubtitleCue.Content? {
        var text = String(decoding: data, as: UTF8.self)
        if codec == "S_TEXT/ASS" || codec == "S_TEXT/SSA" {
            // Ordre, couche, style, nom, marges (3), effet, texte.
            let fields = text.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count == 9 else { return nil }
            text = fields[8].replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
            // Dessins vectoriels : pas du texte.
            if text.range(of: #"\{[^}]*\\p[1-9]"#, options: .regularExpression) != nil { return nil }
        }
        return content(text)
    }

    /// Garde l'italique, le gras et la place en haut ; le reste de la mise en
    /// forme nuirait à la lecture.
    static func content(_ raw: String) -> SubtitleCue.Content? {
        let isTop = raw.range(of: #"\{[^}]*\\an?[789][^}]*\}"#, options: .regularExpression) != nil
        let text = raw
            .replacingOccurrences(of: #"\{[^}]*\\i1[^}]*\}"#, with: "<i>", options: .regularExpression)
            .replacingOccurrences(of: #"\{[^}]*\\i0[^}]*\}"#, with: "</i>", options: .regularExpression)
            .replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let result = NSMutableAttributedString()
        var traits: UIFontDescriptor.SymbolicTraits = []
        var rest = text[...]
        func append(_ part: some StringProtocol) {
            let plain = part.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: "\u{A0}").replacingOccurrences(of: "&amp;", with: "&")
            result.append(NSAttributedString(string: plain, attributes: [Self.traits: traits.rawValue]))
        }
        while let open = rest.firstIndex(of: "<") {
            append(rest[..<open])
            guard let close = rest[open...].firstIndex(of: ">") else { append(rest[open...]); rest = ""; break }
            switch rest[rest.index(after: open)..<close].lowercased() {
            case "i": traits.insert(.traitItalic)
            case "/i": traits.remove(.traitItalic)
            case "b": traits.insert(.traitBold)
            case "/b": traits.remove(.traitBold)
            case let tag where tag.first.map { $0.isLetter || $0 == "/" } != true: append(rest[open...close])
            default: break
            }
            rest = rest[rest.index(after: close)...]
        }
        append(rest)
        guard !result.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .text(result, isTop: isTop)
    }

    static let traits = NSAttributedString.Key("stremiotv.traits")
}

/// Dessine les sous-titres par-dessus la vidéo : blanc, cerné de noir, comme VLC.
@MainActor
final class SubtitleView: UIView {
    /// Taille des réglages, en pour cent.
    var scale = PlaybackPreferences.defaultSubtitleScale
    /// Cadre de la vidéo elle-même, sans les bandes noires.
    var videoRect = CGRect.zero { didSet { if videoRect != oldValue { setNeedsLayout() } } }

    private let bottom = OutlinedText()
    private let top = OutlinedText()
    private var pictures: [(view: UIImageView, place: CGRect)] = []
    private var shown: [Int64] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        addSubview(bottom)
        addSubview(top)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non supporté") }

    func show(_ cues: [SubtitleCue]) {
        let key = cues.flatMap { [$0.startMs, $0.endMs] }
        guard key != shown else { return }
        shown = key
        pictures.forEach { $0.view.removeFromSuperview() }
        pictures = []
        var texts: (top: [NSAttributedString], bottom: [NSAttributedString]) = ([], [])
        for cue in cues {
            switch cue.content {
            case .text(let text, let isTop): if isTop { texts.top.append(text) } else { texts.bottom.append(text) }
            case .image(let image, let place):
                let view = UIImageView(image: UIImage(cgImage: image))
                addSubview(view)
                pictures.append((view, place))
            }
        }
        source = texts
        setNeedsLayout()
    }

    private var source: (top: [NSAttributedString], bottom: [NSAttributedString]) = ([], [])

    override func layoutSubviews() {
        super.layoutSubviews()
        // Téléphone debout : l'image n'occupe qu'une bande, le texte y reste.
        let picture = videoRect.intersection(bounds)
        let area = !picture.isEmpty && picture.height < bounds.height * 0.6 ? picture : bounds
        // Même taille à l'écran que les sous-titres de VLC pour le même réglage.
        let size = max(14, area.height * 0.094 * CGFloat(scale) / 100)
        let margin = area.height * 0.04, width = area.width * 0.84
        let floor = min(area.maxY, bounds.height - safeBottom) - margin
        for (label, texts, isTop) in [(top, source.top, true), (bottom, source.bottom, false)] {
            label.isHidden = texts.isEmpty
            guard !texts.isEmpty else { continue }
            label.outline = size * 0.07
            label.text = Self.styled(texts, size: size)
            let fitted = label.sizeThatFits(CGSize(width: width, height: bounds.height))
            label.frame = CGRect(x: area.midX - fitted.width / 2, y: isTop ? area.minY + margin : floor - fitted.height,
                                 width: fitted.width, height: fitted.height).integral
        }
        for picture in pictures {
            picture.view.frame = CGRect(x: videoRect.minX + picture.place.minX * videoRect.width,
                                        y: videoRect.minY + picture.place.minY * videoRect.height,
                                        width: picture.place.width * videoRect.width,
                                        height: picture.place.height * videoRect.height)
        }
    }

    /// Sur iPhone, la barre du bas ; sur la télé, la marge suffit.
    private var safeBottom: CGFloat {
        #if os(tvOS)
        return 0
        #else
        return safeAreaInsets.bottom
        #endif
    }

    private static func styled(_ texts: [NSAttributedString], size: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for text in texts {
            if result.length > 0 { result.append(NSAttributedString(string: "\n")) }
            result.append(text)
        }
        let whole = NSRange(location: 0, length: result.length)
        let base = UIFont.systemFont(ofSize: size, weight: .medium)
        result.addAttribute(.font, value: base, range: whole)
        result.enumerateAttribute(SubtitleText.traits, in: whole) { value, range, _ in
            guard let raw = value as? UInt32, raw != 0 else { return }
            let traits = base.fontDescriptor.symbolicTraits.union(.init(rawValue: raw))
            if let descriptor = base.fontDescriptor.withSymbolicTraits(traits) {
                result.addAttribute(.font, value: UIFont(descriptor: descriptor, size: size), range: range)
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        result.addAttribute(.paragraphStyle, value: paragraph, range: whole)
        return result
    }
}

/// Texte blanc cerné de noir, lisible sur n'importe quelle image.
private final class OutlinedText: UIView {
    var text = NSAttributedString() { didSet { setNeedsDisplay() } }
    var outline: CGFloat = 4

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non supporté") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fitted = text.boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return CGSize(width: fitted.width.rounded(.up) + outline * 2, height: fitted.height.rounded(.up) + outline * 2)
    }

    override func draw(_ rect: CGRect) {
        let whole = NSRange(location: 0, length: text.length)
        let border = NSMutableAttributedString(attributedString: text)
        let size = (text.length > 0 ? text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont : nil)?.pointSize ?? 1
        // En pour cent du corps ; la moitié seulement dépasse de la lettre.
        border.addAttributes([.strokeWidth: outline * 2 / size * 100, .strokeColor: UIColor.black, .foregroundColor: UIColor.black], range: whole)
        let fill = NSMutableAttributedString(attributedString: text)
        fill.addAttribute(.foregroundColor, value: UIColor.white, range: whole)
        UIGraphicsGetCurrentContext()?.setLineJoin(.round)
        for layer in [border, fill] {
            layer.draw(with: bounds.insetBy(dx: outline, dy: outline), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
    }
}
