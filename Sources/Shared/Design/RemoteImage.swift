import SwiftUI
import ImageIO

/// Charge, réduit et garde en mémoire les images. Décoder à la taille affichée
/// (et non à celle du fichier) est ce qui rend le défilement des rangées fluide.
final class ImagePipeline: @unchecked Sendable {
    static let shared = ImagePipeline()

    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let lock = NSLock()
    private var running: [String: Task<UIImage?, Never>] = [:]

    private init() {
        memory.totalCostLimit = 160 * 1_048_576
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1_048_576, diskCapacity: 300 * 1_048_576)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    private func key(_ url: URL, _ pixels: CGFloat, _ isLogo: Bool) -> String {
        "\(isLogo ? "logo" : "image")|\(Int(pixels))|\(url.absoluteString)"
    }

    func cached(_ url: URL, maxPixels: CGFloat, isLogo: Bool = false) -> UIImage? {
        memory.object(forKey: key(url, maxPixels, isLogo) as NSString)
    }

    func image(_ url: URL, maxPixels: CGFloat, isLogo: Bool = false) async -> UIImage? {
        if let hit = cached(url, maxPixels: maxPixels, isLogo: isLogo) { return hit }
        let key = key(url, maxPixels, isLogo)
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = running[key] { return existing }
            let task = Task.detached(priority: .userInitiated) { [session, memory] () -> UIImage? in
                guard let (data, response) = try? await session.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                      let decoded = Self.decode(data, maxPixels: maxPixels) else { return nil }
                guard let image = isLogo ? LogoTreatment.apply(to: decoded) : decoded else { return nil }
                let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
                memory.setObject(image, forKey: key as NSString, cost: cost)
                return image
            }
            running[key] = task
            return task
        }
        let image = await task.value
        lock.withLock { running[key] = nil }
        return image
    }

    private static func decode(_ data: Data, maxPixels: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// Prépare un logo pour un fond sombre : ses marges vides sont coupées (il
/// s'aligne alors sur le texte) et, s'il est dessiné en noir, il passe en blanc.
/// `nil` pour un logo sans transparence : un pavé uni sur l'affiche, auquel on
/// préfère le titre écrit.
enum LogoTreatment {
    static func apply(to image: UIImage) -> UIImage? {
        guard let source = image.cgImage, let scan = scan(source) else { return image }
        guard scan.coverage < 0.93 else { return nil }
        let scale = CGFloat(source.width) / CGFloat(scan.width)
        let box = CGRect(x: CGFloat(scan.minX) * scale, y: CGFloat(scan.minY) * scale,
                         width: CGFloat(scan.maxX - scan.minX + 1) * scale,
                         height: CGFloat(scan.maxY - scan.minY + 1) * scale)
        let cropped = source.cropping(to: box) ?? source
        return UIImage(cgImage: cropped)
            .withRenderingMode(scan.luminance < 0.24 ? .alwaysTemplate : .alwaysOriginal)
    }

    private struct Scan { let width, minX, maxX, minY, maxY: Int; let luminance, coverage: Double }

    private static func scan(_ image: CGImage) -> Scan? {
        let width = min(160, image.width)
        let height = max(1, image.height * width / max(1, image.width))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var minX = width, maxX = -1, minY = height, maxY = -1
        var light = 0.0, weight = 0.0, opaque = 0
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let alpha = Double(pixels[i + 3]) / 255
                guard alpha > 0.1 else { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                // Valeurs déjà multipliées par l'opacité : la somme est donc pondérée.
                light += (0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])) / 255
                weight += alpha
                if alpha > 0.9 { opaque += 1 }
            }
        }
        guard maxX >= minX, weight > 0 else { return nil }
        let area = (maxX - minX + 1) * (maxY - minY + 1)
        return Scan(width: width, minX: minX, maxX: maxX, minY: minY, maxY: maxY,
                    luminance: light / weight, coverage: Double(opaque) / Double(area))
    }
}

/// Image distante avec fondu à l'arrivée. `placeholder` s'affiche pendant le
/// chargement **et** si l'image n'existe pas.
struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    /// Plus grand côté, en points, auquel l'image sera affichée.
    var side: CGFloat
    var contentMode: ContentMode = .fill
    var isLogo = false
    @ViewBuilder var placeholder: () -> Placeholder

    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?
    @State private var loadedURL: URL?

    private var pixels: CGFloat { (side * scale).rounded() }

    var body: some View {
        ZStack {
            if let image = visible {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url, loadedURL != url else { return }
            if let hit = ImagePipeline.shared.cached(url, maxPixels: pixels, isLogo: isLogo) {
                image = hit; loadedURL = url
                return
            }
            let loaded = await ImagePipeline.shared.image(url, maxPixels: pixels, isLogo: isLogo)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { image = loaded; loadedURL = url }
        }
    }

    /// L'image en mémoire s'affiche dès la première passe, sans clignoter.
    private var visible: UIImage? {
        guard let url else { return nil }
        if loadedURL == url { return image }
        return ImagePipeline.shared.cached(url, maxPixels: pixels, isLogo: isLogo)
    }
}
