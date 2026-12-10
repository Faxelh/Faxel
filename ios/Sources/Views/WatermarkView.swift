import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Ouvre l'outil « Retirer un filigrane » depuis la bibliothèque (menu d'une vidéo).
final class WatermarkCenter: ObservableObject {
    static let shared = WatermarkCenter()
    @Published var track: Track?
}

struct WatermarkPresenter: ViewModifier {
    @ObservedObject private var center = WatermarkCenter.shared
    let model: AppModel

    func body(content: Content) -> some View {
        content.sheet(item: $center.track) { track in
            WatermarkView(track: track)
                .environmentObject(model)
        }
    }
}

extension View {
    func watermarkEditor(_ model: AppModel) -> some View { modifier(WatermarkPresenter(model: model)) }
}

// MARK: - Modèle

/// Comment la zone est traitée.
enum WatermarkMode: String, CaseIterable, Identifiable {
    case erase, blur, pixelate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .erase: return L("Effacer")
        case .blur: return L("Flou")
        case .pixelate: return L("Pixels")
        }
    }
}

/// Une zone à traiter, en proportions de l'image (0…1, origine en haut à gauche),
/// éventuellement limitée à une plage de temps (le logo TikTok change de coin pendant la vidéo).
struct WatermarkZone: Identifiable, Equatable {
    let id: UUID
    var rect: CGRect
    var start: Double?
    var end: Double?

    init(id: UUID = UUID(), rect: CGRect, start: Double? = nil, end: Double? = nil) {
        self.id = id
        self.rect = rect
        self.start = start
        self.end = end
    }

    /// Vrai si la zone s'applique à cet instant de la vidéo.
    func isActive(at time: Double) -> Bool {
        (start ?? -1) <= time && time <= (end ?? Double.greatestFiniteMagnitude)
    }
}

// MARK: - Zones types par plateforme

/// Endroits où chaque plateforme pose son logo ou son pseudo.
/// Ce sont des points de départ : les zones restent modifiables.
struct WatermarkPreset: Identifiable {
    let id: String
    let name: String
    let rects: [CGRect]

    static var all: [WatermarkPreset] {
        [
            WatermarkPreset(id: "tiktok", name: "TikTok", rects: [
                CGRect(x: 0.03, y: 0.04, width: 0.42, height: 0.11),
                CGRect(x: 0.55, y: 0.83, width: 0.42, height: 0.11),
            ]),
            WatermarkPreset(id: "instagram", name: "Instagram", rects: [
                CGRect(x: 0.02, y: 0.03, width: 0.46, height: 0.08),
                CGRect(x: 0.02, y: 0.80, width: 0.52, height: 0.08),
            ]),
            WatermarkPreset(id: "facebook", name: "Facebook", rects: [
                CGRect(x: 0.60, y: 0.02, width: 0.38, height: 0.09),
                CGRect(x: 0.02, y: 0.86, width: 0.48, height: 0.09),
            ]),
            WatermarkPreset(id: "shorts", name: "YouTube Shorts", rects: [
                CGRect(x: 0.02, y: 0.80, width: 0.52, height: 0.08),
            ]),
            WatermarkPreset(id: "snapchat", name: "Snapchat", rects: [
                CGRect(x: 0.72, y: 0.03, width: 0.26, height: 0.12),
            ]),
            WatermarkPreset(id: "capcut", name: "CapCut", rects: [
                CGRect(x: 0.28, y: 0.86, width: 0.44, height: 0.10),
            ]),
            WatermarkPreset(id: "kwai", name: "Kwai / Likee", rects: [
                CGRect(x: 0.58, y: 0.84, width: 0.40, height: 0.11),
                CGRect(x: 0.03, y: 0.03, width: 0.34, height: 0.10),
            ]),
            WatermarkPreset(id: "triller", name: "Triller / Zoomerang", rects: [
                CGRect(x: 0.60, y: 0.03, width: 0.37, height: 0.10),
            ]),
            WatermarkPreset(id: "pinterest", name: "Pinterest", rects: [
                CGRect(x: 0.02, y: 0.02, width: 0.36, height: 0.09),
            ]),
            WatermarkPreset(id: "news", name: L("Chaîne TV / bandeau"), rects: [
                CGRect(x: 0.72, y: 0.04, width: 0.26, height: 0.12),
                CGRect(x: 0.0, y: 0.80, width: 1.0, height: 0.20),
            ]),
            WatermarkPreset(id: "stock", name: L("Banque d'images (centre)"), rects: [
                CGRect(x: 0.18, y: 0.40, width: 0.64, height: 0.20),
            ]),
        ]
    }

    /// Positions simples, utiles quand aucune plateforme ne correspond.
    static var corners: [WatermarkPreset] {
        [
            WatermarkPreset(id: "tl", name: L("Haut gauche"), rects: [CGRect(x: 0.02, y: 0.03, width: 0.3, height: 0.12)]),
            WatermarkPreset(id: "tr", name: L("Haut droit"), rects: [CGRect(x: 0.68, y: 0.03, width: 0.3, height: 0.12)]),
            WatermarkPreset(id: "bl", name: L("Bas gauche"), rects: [CGRect(x: 0.02, y: 0.85, width: 0.3, height: 0.12)]),
            WatermarkPreset(id: "br", name: L("Bas droit"), rects: [CGRect(x: 0.68, y: 0.85, width: 0.3, height: 0.12)]),
            WatermarkPreset(id: "top", name: L("Bandeau du haut"), rects: [CGRect(x: 0.0, y: 0.0, width: 1.0, height: 0.14)]),
            WatermarkPreset(id: "bottom", name: L("Bandeau du bas"), rects: [CGRect(x: 0.0, y: 0.86, width: 1.0, height: 0.14)]),
            WatermarkPreset(id: "center", name: L("Centre"), rects: [CGRect(x: 0.2, y: 0.42, width: 0.6, height: 0.16)]),
            WatermarkPreset(id: "four", name: L("Les quatre coins"), rects: [
                CGRect(x: 0.02, y: 0.03, width: 0.3, height: 0.11),
                CGRect(x: 0.68, y: 0.03, width: 0.3, height: 0.11),
                CGRect(x: 0.02, y: 0.86, width: 0.3, height: 0.11),
                CGRect(x: 0.68, y: 0.86, width: 0.3, height: 0.11),
            ]),
        ]
    }
}

// MARK: - Traitement de l'image (aperçu et export)

/// Le même traitement sert à l'aperçu et à l'export : ce qu'on voit est ce qu'on obtient.
enum WatermarkFilter {
    static func apply(to image: CIImage, zones: [WatermarkZone], mode: WatermarkMode,
                      strength: Double, at time: Double) -> CIImage {
        let extent = image.extent
        guard extent.width > 4, extent.height > 4 else { return image }
        let side = Double(max(extent.width, extent.height))
        var output = image
        for zone in zones where zone.isActive(at: time) {
            let margin = CGFloat(side * 0.008)
            let box = pixelArea(zone.rect, extent: extent)
                .insetBy(dx: -margin, dy: -margin)
                .intersection(extent)
            guard box.width > 4, box.height > 4 else { continue }
            // Bord adouci : la zone se fond dans l'image au lieu de laisser un rectangle net.
            let feather = max(2, min(min(box.width, box.height) * 0.15, CGFloat(side * 0.02)))
            let core = box.insetBy(dx: -feather, dy: -feather)
            let outer = core.insetBy(dx: -feather * 2, dy: -feather * 2).intersection(extent)
            let patch: CIImage
            switch mode {
            case .erase: patch = erasePatch(output, box: box, extent: extent, side: side, strength: strength)
            case .blur: patch = blurPatch(output, side: side, strength: strength)
            case .pixelate: patch = pixelatePatch(output, box: box, side: side, strength: strength)
            }
            let soft = CIImage(color: .white)
                .cropped(to: core)
                .applyingGaussianBlur(sigma: Double(feather) * 0.5)
                .cropped(to: outer)
            let filter = CIFilter.blendWithMask()
            filter.inputImage = patch.cropped(to: outer)
            filter.backgroundImage = output
            filter.maskImage = soft
            output = (filter.outputImage ?? output).cropped(to: extent)
        }
        return output.cropped(to: extent)
    }

    private static func pixelArea(_ rect: CGRect, extent: CGRect) -> CGRect {
        CGRect(
            x: extent.minX + rect.minX * extent.width,
            y: extent.minY + (1 - rect.maxY) * extent.height,
            width: rect.width * extent.width,
            height: rect.height * extent.height
        )
    }

    private static let pixelContext = CIContext(options: [.cacheIntermediates: false])

    /// « Effacer » : reconstruit le fond sous le logo (voir WatermarkInpaint).
    /// On ne traite que la zone et un peu de marge autour, pas toute l'image.
    private static func erasePatch(_ image: CIImage, box: CGRect, extent: CGRect,
                                   side: Double, strength: Double) -> CIImage {
        let inner = box.integral.intersection(extent)
        guard inner.width >= 3, inner.height >= 3 else { return image }
        let pad = CGFloat(WatermarkInpaint.margin)
        let crop = inner.insetBy(dx: -pad, dy: -pad).intersection(extent).integral.intersection(extent)
        let width = Int(crop.width)
        let height = Int(crop.height)
        guard width > 0, height > 0, width * height <= 4_000_000 else { return image }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        pixelContext.render(image, toBitmap: &bytes, rowBytes: width * 4, bounds: crop,
                            format: .RGBA8, colorSpace: space)
        // L'origine d'une image Core Image est en bas ; la mémoire va de haut en bas.
        let x0 = Int(inner.minX - crop.minX)
        let y0 = Int(crop.maxY - inner.maxY)
        WatermarkInpaint.erase(&bytes, width: width, height: height,
                               x0: x0, y0: y0, x1: x0 + Int(inner.width), y1: y0 + Int(inner.height),
                               strength: strength)
        let patch = CIImage(bitmapData: Data(bytes), bytesPerRow: width * 4,
                            size: CGSize(width: width, height: height),
                            format: .RGBA8, colorSpace: space)
            .transformed(by: CGAffineTransform(translationX: crop.minX, y: crop.minY))
        return patch.composited(over: image)
    }

    private static func blurPatch(_ image: CIImage, side: Double, strength: Double) -> CIImage {
        let sigma = (6 + strength * 34) * side / 720
        return image.clampedToExtent().applyingGaussianBlur(sigma: sigma)
    }

    private static func pixelatePatch(_ image: CIImage, box: CGRect, side: Double, strength: Double) -> CIImage {
        let filter = CIFilter.pixellate()
        filter.inputImage = image.clampedToExtent()
        filter.center = CGPoint(x: box.midX, y: box.midY)
        filter.scale = Float(max(6, (4 + strength * 26) * side / 720))
        return filter.outputImage ?? image
    }
}

// MARK: - Détection automatique

struct WatermarkDetection {
    var zones: [WatermarkZone]
    var tooStatic: Bool
}

/// Cherche les logos et textes fixes : des bords nets qui ne bougent pas pendant que le reste de l'image change.
/// La vidéo est analysée par tranches de quelques secondes, ce qui permet de suivre un logo qui change de coin.
enum WatermarkDetector {
    private static let analysisWidth = 128

    static func detect(url: URL, duration: Double, sensitivity: Double = 1.0) -> WatermarkDetection {
        guard duration > 0.5 else { return WatermarkDetection(zones: [], tooStatic: false) }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let windows = max(1, min(5, Int(duration / 3)))
        let perWindow = 8
        var found: [WatermarkZone] = []
        var size: (Int, Int)?
        var previous: [(rect: CGRect, index: Int)] = []
        var staticWindows = 0
        var analysed = 0

        for w in 0..<windows {
            let t0 = duration * Double(w) / Double(windows)
            let t1 = duration * Double(w + 1) / Double(windows)
            var frames: [[UInt8]] = []
            for k in 0..<perWindow {
                let t = min(t0 + (t1 - t0) * (Double(k) + 0.5) / Double(perWindow), max(0, duration - 0.05))
                guard let image = try? generator.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) else { continue }
                if size == nil {
                    let ratio = Double(image.height) / Double(max(image.width, 1))
                    size = (analysisWidth, max(8, Int((Double(analysisWidth) * ratio).rounded())))
                }
                if let s = size, let gray = grayPixels(image, width: s.0, height: s.1) {
                    frames.append(gray)
                }
            }
            guard let s = size, frames.count >= 4 else {
                previous = []
                continue
            }
            analysed += 1
            let result = analyse(frames: frames, width: s.0, height: s.1, sensitivity: sensitivity)
            if result.tooStatic { staticWindows += 1 }
            var current: [(rect: CGRect, index: Int)] = []
            for rect in result.rects {
                if let match = previous.first(where: { overlap($0.rect, rect) > 0.5 }) {
                    // Même logo qu'à la tranche précédente : on prolonge la zone.
                    found[match.index].end = t1
                    current.append((rect: rect, index: match.index))
                } else {
                    found.append(WatermarkZone(rect: rect, start: t0, end: t1))
                    current.append((rect: rect, index: found.count - 1))
                }
            }
            previous = current
        }

        let margin = 0.3
        let zones: [WatermarkZone] = found.prefix(8).map { zone in
            var result = zone
            let s = zone.start ?? 0
            let e = zone.end ?? duration
            if s <= 0.01 && e >= duration - 0.01 {
                result.start = nil
                result.end = nil
            } else {
                result.start = max(0, s - margin)
                result.end = min(duration, e + margin)
            }
            return result
        }
        return WatermarkDetection(zones: zones, tooStatic: analysed > 0 && staticWindows == analysed && zones.isEmpty)
    }

    private static func grayPixels(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = data.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? data : nil
    }

    /// Écart-type de chaque pixel dans le temps (0 = ne bouge jamais).
    private static func temporalDeviation(_ frames: [[UInt8]], pixels n: Int) -> (mean: [Float], deviation: [Float]) {
        let count = Float(frames.count)
        var mean = [Float](repeating: 0, count: n)
        for frame in frames {
            for i in 0..<n { mean[i] += Float(frame[i]) }
        }
        for i in 0..<n { mean[i] /= count }
        var deviation = [Float](repeating: 0, count: n)
        for frame in frames {
            for i in 0..<n {
                let d = Float(frame[i]) - mean[i]
                deviation[i] += d * d
            }
        }
        for i in 0..<n { deviation[i] = (deviation[i] / count).squareRoot() }
        return (mean, deviation)
    }

    /// Zones candidates d'une tranche de vidéo (en proportions de l'image).
    /// Sur toute l'image (pas seulement les bords) : un logo n'est retenu que si ce qui l'entoure bouge.
    private static func analyse(frames: [[UInt8]], width w: Int, height h: Int,
                                sensitivity: Double) -> (rects: [CGRect], tooStatic: Bool) {
        let n = w * h
        let sens = Float(max(0.4, sensitivity))
        let (mean, deviation) = temporalDeviation(frames, pixels: n)

        // Si presque rien ne bouge (plan fixe, écran statique), un logo ne se distingue pas du reste.
        let sorted = deviation.sorted()
        let p75 = sorted[min(n - 1, n * 3 / 4)]
        if p75 < 6 / sens { return ([], true) }

        // « Fixe » est relatif au mouvement général de la vidéo : une vidéo très animée tolère plus de bruit.
        let steady = min(9, max(3, 0.2 * p75))
        let edge = 9 / sens
        var candidate = [Bool](repeating: false, count: n)
        if w > 3, h > 3 {
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let i = y * w + x
                    guard deviation[i] < steady else { continue }
                    let gradient = abs(mean[i + 1] - mean[i - 1]) + abs(mean[i + w] - mean[i - w])
                    if gradient > edge { candidate[i] = true }
                }
            }
        }

        // On épaissit pour relier les lettres d'un même texte, puis on isole les groupes.
        var grown = candidate
        for _ in 0..<max(2, Int((Double(w) / 40).rounded())) { grown = dilate(grown, width: w, height: h) }

        var seen = [Bool](repeating: false, count: n)
        var boxes: [(rect: CGRect, weight: Int)] = []
        let neighbours = [(1, 0), (-1, 0), (0, 1), (0, -1)]
        let ringWidth = max(3, Int((Double(w) / 20).rounded()))
        for start in 0..<n where grown[start] && !seen[start] {
            var stack = [start]
            seen[start] = true
            var minX = w, maxX = 0, minY = h, maxY = 0, weight = 0
            while let i = stack.popLast() {
                let x = i % w
                let y = i / w
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
                if candidate[i] { weight += 1 }
                for (dx, dy) in neighbours {
                    let nx = x + dx
                    let ny = y + dy
                    guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                    let j = ny * w + nx
                    if grown[j] && !seen[j] {
                        seen[j] = true
                        stack.append(j)
                    }
                }
            }
            let boxWidth = Double(maxX - minX + 1) / Double(w)
            let boxHeight = Double(maxY - minY + 1) / Double(h)
            // Trop petit : bruit. Trop grand : c'est du contenu (ou une bande noire), pas un logo.
            guard weight >= max(8, n / 1500), boxWidth <= 0.6, boxHeight <= 0.35 else { continue }

            // Test de l'entourage : autour d'un vrai logo, l'image bouge.
            let rx0 = max(0, minX - ringWidth), rx1 = min(w - 1, maxX + ringWidth)
            let ry0 = max(0, minY - ringWidth), ry1 = min(h - 1, maxY + ringWidth)
            var ringCount = 0
            var moving = 0
            for y in ry0...ry1 {
                for x in rx0...rx1 {
                    if x >= minX && x <= maxX && y >= minY && y <= maxY { continue }
                    ringCount += 1
                    if deviation[y * w + x] > 2 * steady { moving += 1 }
                }
            }
            if ringCount > 0, Double(moving) / Double(ringCount) < 0.5 { continue }

            let rect = CGRect(
                x: Double(minX) / Double(w),
                y: Double(minY) / Double(h),
                width: boxWidth,
                height: boxHeight
            ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            boxes.append((rect: rect, weight: weight))
        }
        boxes.sort { $0.weight > $1.weight }
        return (boxes.prefix(3).map { $0.rect }, false)
    }

    // MARK: Toucher le logo

    /// Retrouve le logo touché : on cherche, autour du doigt, les détails fins qui ne bougent pas
    /// pendant quelques secondes (ce qui retrouve aussi les logos translucides ou au centre).
    /// Renvoie nil si rien de net n'est trouvé près du doigt.
    static func select(url: URL, duration: Double, time: Double, tap: CGPoint) -> CGRect? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let last = max(0, duration - 0.05)
        let from = min(last, max(0, time - 1.2))
        let to = min(last, max(from, time + 1.2))
        var frames: [[UInt8]] = []
        var nearest: [UInt8]?
        var nearestGap = Double.greatestFiniteMagnitude
        var size: (Int, Int)?
        let samples = 8
        for k in 0..<samples {
            let t = samples > 1 ? from + (to - from) * Double(k) / Double(samples - 1) : from
            guard let image = try? generator.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) else { continue }
            if size == nil {
                let ratio = Double(image.height) / Double(max(image.width, 1))
                size = (analysisWidth, max(8, Int((Double(analysisWidth) * ratio).rounded())))
            }
            guard let s = size, let gray = grayPixels(image, width: s.0, height: s.1) else { continue }
            frames.append(gray)
            if abs(t - time) < nearestGap {
                nearestGap = abs(t - time)
                nearest = gray
            }
        }
        guard let s = size, let frame = nearest, !frames.isEmpty else { return nil }
        let (_, deviation) = temporalDeviation(frames, pixels: s.0 * s.1)
        return pick(frame: frame, deviation: deviation, width: s.0, height: s.1, tap: tap)
    }

    private static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        return values.sorted()[values.count / 2]
    }

    private static func pick(frame: [UInt8], deviation: [Float], width w: Int, height h: Int, tap: CGPoint) -> CGRect? {
        let n = w * h
        let cx = Double(tap.x) * Double(w)
        let cy = Double(tap.y) * Double(h)

        // Détail fin : écart de chaque pixel à la moyenne de son voisinage 5 × 5.
        var detail = [Float](repeating: 0, count: n)
        for y in 0..<h {
            for x in 0..<w {
                var sum: Float = 0
                for dy in -2...2 {
                    for dx in -2...2 {
                        sum += Float(frame[min(max(y + dy, 0), h - 1) * w + min(max(x + dx, 0), w - 1)])
                    }
                }
                detail[y * w + x] = abs(Float(frame[y * w + x]) - sum / 25)
            }
        }
        let reach = 0.22 * Double(w)
        var near = [Bool](repeating: false, count: n)
        var nearDetail: [Float] = []
        var nearDeviation: [Float] = []
        for y in 0..<h {
            for x in 0..<w {
                let dx = Double(x) - cx
                let dy = Double(y) - cy
                if dx * dx + dy * dy < reach * reach {
                    near[y * w + x] = true
                    nearDetail.append(detail[y * w + x])
                    nearDeviation.append(deviation[y * w + x])
                }
            }
        }
        guard !nearDetail.isEmpty else { return nil }
        let threshold = max(6, 2.5 * median(nearDetail))
        let local = median(nearDeviation)
        let useMotion = local > 6
        var candidate = [Bool](repeating: false, count: n)
        for i in 0..<n where near[i] && detail[i] > threshold {
            if useMotion && deviation[i] >= 0.75 * local { continue }
            candidate[i] = true
        }
        var grown = candidate
        for _ in 0..<max(2, Int((Double(w) / 45).rounded())) { grown = dilate(grown, width: w, height: h) }

        // Groupes de pixels : on garde ceux qui touchent le doigt, ou à défaut le plus proche.
        var seen = [Bool](repeating: false, count: n)
        var groups: [(minX: Int, maxX: Int, minY: Int, maxY: Int, distance: Double)] = []
        let neighbours = [(1, 0), (-1, 0), (0, 1), (0, -1)]
        for start in 0..<n where grown[start] && !seen[start] {
            var stack = [start]
            seen[start] = true
            var minX = w, maxX = 0, minY = h, maxY = 0
            var best = Double.greatestFiniteMagnitude
            while let i = stack.popLast() {
                let x = i % w
                let y = i / w
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
                let dx = Double(x) - cx
                let dy = Double(y) - cy
                best = min(best, (dx * dx + dy * dy).squareRoot())
                for (ox, oy) in neighbours {
                    let nx = x + ox
                    let ny = y + oy
                    guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                    let j = ny * w + nx
                    if grown[j] && !seen[j] {
                        seen[j] = true
                        stack.append(j)
                    }
                }
            }
            groups.append((minX, maxX, minY, maxY, best))
        }
        guard !groups.isEmpty else { return nil }
        var chosen = groups.filter { $0.distance < 0.05 * Double(w) }
        if chosen.isEmpty, let closest = groups.min(by: { $0.distance < $1.distance }),
           closest.distance <= 0.12 * Double(w) {
            chosen = [closest]
        }
        guard !chosen.isEmpty else { return nil }
        let minX = chosen.map { $0.minX }.min() ?? 0
        let maxX = chosen.map { $0.maxX }.max() ?? 0
        let minY = chosen.map { $0.minY }.min() ?? 0
        let maxY = chosen.map { $0.maxY }.max() ?? 0
        let width = Double(maxX - minX + 1) / Double(w)
        let height = Double(maxY - minY + 1) / Double(h)
        guard width <= 0.7, height <= 0.4 else { return nil }
        return CGRect(x: Double(minX) / Double(w), y: Double(minY) / Double(h), width: width, height: height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private static func dilate(_ mask: [Bool], width w: Int, height h: Int) -> [Bool] {
        var out = mask
        for y in 0..<h {
            for x in 0..<w where mask[y * w + x] {
                for dy in -1...1 {
                    for dx in -1...1 {
                        let nx = x + dx
                        let ny = y + dy
                        if nx >= 0, nx < w, ny >= 0, ny < h { out[ny * w + nx] = true }
                    }
                }
            }
        }
        return out
    }

    /// Part de recouvrement entre deux zones (0 = séparées, 1 = identiques).
    private static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let common = a.intersection(b)
        guard !common.isNull, common.width > 0, common.height > 0 else { return 0 }
        let inter = Double(common.width * common.height)
        let union = Double(a.width * a.height) + Double(b.width * b.height) - inter
        return union > 0 ? inter / union : 0
    }
}

// MARK: - Export

/// Crée une copie de la vidéo où les zones choisies (logo, filigrane, texte) sont effacées,
/// floutées ou pixellisées. L'original n'est pas modifié.
final class WatermarkExporter: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var result: URL?
    @Published private(set) var failed: String?

    private var session: AVAssetExportSession?
    private var timer: Timer?

    func export(source: URL, zones: [WatermarkZone], mode: WatermarkMode, strength: Double) {
        guard !running, !zones.isEmpty else { return }
        running = true
        progress = 0
        result = nil
        failed = nil
        let asset = AVURLAsset(url: source)
        let composition = AVMutableVideoComposition(asset: asset) { request in
            let image = request.sourceImage
            let output = WatermarkFilter.apply(
                to: image,
                zones: zones,
                mode: mode,
                strength: strength,
                at: request.compositionTime.seconds
            )
            request.finish(with: output.cropped(to: image.extent), context: nil)
        }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            running = false
            failed = L("Export impossible pour cette vidéo.")
            return
        }
        let target = WatermarkExporter.targetURL(for: source)
        export.outputURL = target
        export.outputFileType = export.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
        export.videoComposition = composition
        export.shouldOptimizeForNetworkUse = true
        session = export
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self = self, let session = self.session else { return }
            self.progress = Double(session.progress)
        }
        export.exportAsynchronously { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.timer?.invalidate()
                self.timer = nil
                self.running = false
                switch export.status {
                case .completed:
                    self.progress = 1
                    self.result = target
                case .cancelled:
                    try? FileManager.default.removeItem(at: target)
                default:
                    try? FileManager.default.removeItem(at: target)
                    self.failed = export.error?.localizedDescription ?? L("Export impossible pour cette vidéo.")
                }
                self.session = nil
            }
        }
    }

    func cancel() {
        session?.cancelExport()
    }

    /// « Ma vidéo (sans filigrane).mp4 » à côté de l'original (sans écraser un fichier existant).
    static func targetURL(for source: URL) -> URL {
        let folder = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + " (" + L("sans filigrane") + ")"
        var candidate = folder.appendingPathComponent(base + ".mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(base + " \(n).mp4")
            n += 1
        }
        return candidate
    }
}

// MARK: - Écran

struct WatermarkView: View {
    let track: Track
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var exporter = WatermarkExporter()

    private static let context = CIContext()
    private static let maxZones = 8

    @State private var original: CGImage?
    @State private var originalImage: UIImage?
    @State private var preview: UIImage?
    @State private var renderToken = UUID()
    @State private var duration: Double = 0
    @State private var time: Double = 0
    @State private var frameTime: Double = 0
    @State private var zones: [WatermarkZone] = []
    @State private var selectedID: UUID?
    @State private var drawing: CGRect?
    @State private var dragOrigin: CGRect?
    @State private var mode: WatermarkMode = .erase
    @State private var strength: Double = 0.5
    @State private var showOriginal = false
    @State private var detecting = false
    @State private var sensitivity: Double = 1.0
    @State private var pickMode = false
    @State private var picking = false
    @State private var note: String?

    private var selectedZone: WatermarkZone? {
        zones.first { $0.id == selectedID }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L("Touchez la vidéo et glissez pour entourer le logo ou le texte. Touchez une zone pour la déplacer, tirez ses coins pour la redimensionner."))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    previewArea
                    if duration > 1 { timeline }
                    tools
                    if let note = note {
                        Text(note)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    if let zone = selectedZone { zoneEditor(zone) }
                    modeSection
                    exportSection
                }
                .padding()
            }
            .navigationTitle(L("Retirer un filigrane"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Fermer")) {
                        exporter.cancel()
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: exporter.result) { result in
            if result != nil { model.rescan(force: true) }
        }
        .onChange(of: zones) { _ in renderPreview() }
        .onChange(of: mode) { _ in renderPreview() }
        .onChange(of: strength) { _ in renderPreview() }
        .onAppear {
            let asset = AVURLAsset(url: track.fileURL)
            duration = max(0, asset.duration.seconds.isFinite ? asset.duration.seconds : (track.duration ?? 0))
            time = min(1, duration)
            loadFrame()
        }
    }

    // MARK: - Aperçu et zones

    private var previewArea: some View {
        let image = showOriginal ? originalImage : (preview ?? originalImage)
        let ratio = image.map { $0.size.width / max($0.size.height, 1) } ?? 16 / 9
        return GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                if let image = image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                } else {
                    Color.black
                    ProgressView().frame(width: size.width, height: size.height)
                }
                Color.clear
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .gesture(drawGesture(size: size))
                    .onTapGesture { selectedID = nil }
                    .simultaneousGesture(
                        SpatialTapGesture().onEnded { value in
                            if pickMode { pickLogo(at: value.location, size: size) }
                        }
                    )
                ForEach(zones) { zone in
                    zoneOverlay(zone, size: size)
                }
                if let drawing = drawing {
                    outline(drawing, size: size, color: .yellow)
                        .allowsHitTesting(false)
                }
                if let selected = selectedZone {
                    handles(selected, size: size)
                }
            }
        }
        .aspectRatio(ratio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if !zones.isEmpty { compareButton }
        }
    }

    private var compareButton: some View {
        Text(L("Maintenir pour voir l'original"))
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(8)
            .onLongPressGesture(minimumDuration: 0.01, maximumDistance: 60, pressing: { pressing in
                showOriginal = pressing
            }, perform: {})
    }

    private func outline(_ rect: CGRect, size: CGSize, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .stroke(color, lineWidth: 2)
            .frame(width: rect.width * size.width, height: rect.height * size.height)
            .offset(x: rect.minX * size.width, y: rect.minY * size.height)
    }

    private func zoneOverlay(_ zone: WatermarkZone, size: CGSize) -> some View {
        let selected = zone.id == selectedID
        let active = zone.isActive(at: frameTime)
        let rect = zone.rect
        return RoundedRectangle(cornerRadius: 4, style: .continuous)
            .stroke(selected ? Color.brand : Color.white,
                    style: StrokeStyle(lineWidth: selected ? 2 : 1.2, dash: selected ? [] : [5, 3]))
            .background(Color.white.opacity(0.001))
            .frame(width: max(rect.width * size.width, 8), height: max(rect.height * size.height, 8))
            .opacity(active ? 1 : 0.4)
            .contentShape(Rectangle())
            .offset(x: rect.minX * size.width, y: rect.minY * size.height)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragOrigin == nil {
                            dragOrigin = zone.rect
                            selectedID = zone.id
                        }
                        guard let origin = dragOrigin else { return }
                        let dx = value.translation.width / max(size.width, 1)
                        let dy = value.translation.height / max(size.height, 1)
                        let x = min(max(origin.minX + dx, 0), 1 - origin.width)
                        let y = min(max(origin.minY + dy, 0), 1 - origin.height)
                        update(zone.id) { $0.rect = CGRect(x: x, y: y, width: origin.width, height: origin.height) }
                    }
                    .onEnded { _ in dragOrigin = nil }
            )
    }

    private func handles(_ zone: WatermarkZone, size: CGSize) -> some View {
        let r = zone.rect
        let corners: [(Int, CGPoint)] = [
            (0, CGPoint(x: r.minX, y: r.minY)),
            (1, CGPoint(x: r.maxX, y: r.minY)),
            (2, CGPoint(x: r.minX, y: r.maxY)),
            (3, CGPoint(x: r.maxX, y: r.maxY))
        ]
        return ForEach(corners, id: \.0) { corner in
            Circle()
                .fill(Color.white)
                .overlay(Circle().stroke(Color.brand, lineWidth: 2))
                .frame(width: 20, height: 20)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .position(x: corner.1.x * size.width, y: corner.1.y * size.height)
                .gesture(resizeGesture(zone: zone, corner: corner.0, size: size))
        }
    }

    private func resizeGesture(zone: WatermarkZone, corner: Int, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragOrigin == nil { dragOrigin = zone.rect }
                guard let o = dragOrigin else { return }
                let dx = value.translation.width / max(size.width, 1)
                let dy = value.translation.height / max(size.height, 1)
                var minX = o.minX
                var maxX = o.maxX
                var minY = o.minY
                var maxY = o.maxY
                if corner == 0 || corner == 2 {
                    minX = min(max(o.minX + dx, 0), maxX - 0.03)
                } else {
                    maxX = max(min(o.maxX + dx, 1), minX + 0.03)
                }
                if corner == 0 || corner == 1 {
                    minY = min(max(o.minY + dy, 0), maxY - 0.03)
                } else {
                    maxY = max(min(o.maxY + dy, 1), minY + 0.03)
                }
                update(zone.id) { $0.rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY) }
            }
            .onEnded { _ in dragOrigin = nil }
    }

    private func drawGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                drawing = normalized(value.startLocation, value.location, size: size)
            }
            .onEnded { value in
                let rect = normalized(value.startLocation, value.location, size: size)
                drawing = nil
                guard rect.width > 0.02, rect.height > 0.02 else { return }
                add([WatermarkZone(rect: rect)])
            }
    }

    private func normalized(_ a: CGPoint, _ b: CGPoint, size: CGSize) -> CGRect {
        let x0 = min(max(0, min(a.x, b.x) / max(size.width, 1)), 1)
        let y0 = min(max(0, min(a.y, b.y) / max(size.height, 1)), 1)
        let x1 = min(max(0, max(a.x, b.x) / max(size.width, 1)), 1)
        let y1 = min(max(0, max(a.y, b.y) / max(size.height, 1)), 1)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private func update(_ id: UUID, _ change: (inout WatermarkZone) -> Void) {
        guard let index = zones.firstIndex(where: { $0.id == id }) else { return }
        change(&zones[index])
    }

    private func add(_ new: [WatermarkZone]) {
        let room = WatermarkView.maxZones - zones.count
        guard room > 0 else {
            note = L("Maximum 8 zones.")
            return
        }
        let added = Array(new.prefix(room))
        zones.append(contentsOf: added)
        selectedID = added.last?.id
    }

    // MARK: - Temps

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 4) {
            Slider(value: $time, in: 0...duration, onEditingChanged: { editing in
                if !editing { loadFrame() }
            })
            if !zones.isEmpty { rangesBar }
            Text(L("Image à {time} (déplacez pour voir où est le logo)", ["time": Fmt.clock(time)]))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    /// Montre sur la durée de la vidéo quand chaque zone s'applique.
    private var rangesBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                ForEach(zones) { zone in
                    let total = max(duration, 0.1)
                    let from = (zone.start ?? 0) / total
                    let to = (zone.end ?? duration) / total
                    Capsule()
                        .fill(zone.id == selectedID ? Color.brand : Color.white.opacity(0.45))
                        .frame(width: max(4, proxy.size.width * CGFloat(to - from)))
                        .offset(x: proxy.size.width * CGFloat(from))
                }
            }
        }
        .frame(height: 6)
    }

    // MARK: - Outils

    private var tools: some View {
        VStack(spacing: 10) {
            Button {
                runDetection()
            } label: {
                HStack(spacing: 8) {
                    if detecting {
                        ProgressView()
                    } else {
                        Image(systemName: "sparkles")
                    }
                    Text(detecting ? L("Analyse de la vidéo…") : L("Détecter automatiquement"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(detecting || duration <= 0)

            VStack(alignment: .leading, spacing: 2) {
                Text(L("Sensibilité de la détection"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Slider(value: $sensitivity, in: 0.6...1.6)
                HStack {
                    Text(L("Prudent"))
                    Spacer()
                    Text(L("Sensible"))
                }
                .font(.caption2)
                .foregroundColor(.secondary)
            }

            Button {
                pickMode.toggle()
            } label: {
                HStack(spacing: 8) {
                    if picking {
                        ProgressView()
                        Text(L("Recherche du logo…"))
                    } else {
                        Image(systemName: "hand.tap")
                        Text(pickMode ? L("Touchez le logo sur la vidéo…") : L("Toucher le logo"))
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(pickMode ? Color.yellow : Color.accentColor)
            .disabled(picking || duration <= 0)

            HStack(spacing: 10) {
                Menu {
                    Menu(L("Plateformes")) {
                        ForEach(WatermarkPreset.all) { preset in
                            Button(preset.name) { add(preset.rects.map { WatermarkZone(rect: $0) }) }
                        }
                    }
                    Menu(L("Positions")) {
                        ForEach(WatermarkPreset.corners) { preset in
                            Button(preset.name) { add(preset.rects.map { WatermarkZone(rect: $0) }) }
                        }
                    }
                } label: {
                    Label(L("Zones rapides"), systemImage: "square.dashed")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                if !zones.isEmpty {
                    Button(role: .destructive) {
                        zones.removeAll()
                        selectedID = nil
                        note = nil
                    } label: {
                        Label(L("Tout effacer"), systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func runDetection() {
        guard !detecting else { return }
        detecting = true
        note = nil
        let url = track.fileURL
        let length = duration
        let level = sensitivity
        DispatchQueue.global(qos: .userInitiated).async {
            let result = WatermarkDetector.detect(url: url, duration: length, sensitivity: level)
            DispatchQueue.main.async {
                detecting = false
                if result.zones.isEmpty {
                    note = result.tooStatic
                        ? L("Vidéo trop statique pour détecter un logo automatiquement. Dessinez la zone à la main.")
                        : L("Aucun logo fixe trouvé. Dessinez la zone à la main.")
                    return
                }
                let room = max(0, WatermarkView.maxZones - zones.count)
                let added = Array(result.zones.prefix(room))
                zones.append(contentsOf: added)
                selectedID = added.first?.id
                note = L("{count} zone(s) proposée(s). Vérifiez-les et ajustez-les si besoin.", ["count": "\(added.count)"])
                if let first = added.first, let start = first.start, duration > 0 {
                    time = min(duration, start + 0.2)
                    loadFrame()
                }
            }
        }
    }

    /// Cherche le logo sous le doigt ; à défaut, place une zone à cet endroit pour que l'utilisateur l'ajuste.
    private func pickLogo(at point: CGPoint, size: CGSize) {
        guard !picking, size.width > 1, size.height > 1 else { return }
        let tap = CGPoint(x: min(max(point.x / size.width, 0), 1), y: min(max(point.y / size.height, 0), 1))
        picking = true
        note = nil
        let url = track.fileURL
        let length = duration
        let at = frameTime
        DispatchQueue.global(qos: .userInitiated).async {
            let found = WatermarkDetector.select(url: url, duration: length, time: at, tap: tap)
            DispatchQueue.main.async {
                picking = false
                pickMode = false
                if let rect = found {
                    add([WatermarkZone(rect: rect)])
                    note = L("Zone placée sur le logo touché. Vérifiez-la et ajustez-la si besoin.")
                } else {
                    let w = 0.28
                    let h = 0.07
                    let rect = CGRect(
                        x: min(max(tap.x - w / 2, 0), 1 - w),
                        y: min(max(tap.y - h / 2, 0), 1 - h),
                        width: w,
                        height: h
                    )
                    add([WatermarkZone(rect: rect)])
                    note = L("Logo non reconnu ici : une zone est placée à cet endroit, ajustez-la.")
                }
            }
        }
    }

    // MARK: - Réglage de la zone choisie

    private func zoneEditor(_ zone: WatermarkZone) -> some View {
        let number = (zones.firstIndex(where: { $0.id == zone.id }) ?? 0) + 1
        let whole = zone.start == nil && zone.end == nil
        let total = max(duration, 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Zone {n}", ["n": "\(number)"]))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(L("Dupliquer")) { duplicate(zone) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button(role: .destructive) {
                    zones.removeAll { $0.id == zone.id }
                    selectedID = nil
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if duration > 1 {
                Toggle(L("Toute la vidéo"), isOn: Binding(
                    get: { whole },
                    set: { on in
                        update(zone.id) { item in
                            if on {
                                item.start = nil
                                item.end = nil
                            } else {
                                item.start = max(0, min(time, duration - 0.5))
                                item.end = min(duration, (item.start ?? 0) + max(1, duration * 0.25))
                            }
                        }
                    }
                ))
                if !whole {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Début : {time}", ["time": Fmt.clock(zone.start ?? 0)]))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Slider(value: Binding(
                            get: { zone.start ?? 0 },
                            set: { value in
                                update(zone.id) { $0.start = min(value, ($0.end ?? total) - 0.1) }
                            }
                        ), in: 0...total)
                        Text(L("Fin : {time}", ["time": Fmt.clock(zone.end ?? total)]))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Slider(value: Binding(
                            get: { zone.end ?? total },
                            set: { value in
                                update(zone.id) { $0.end = max(value, ($0.start ?? 0) + 0.1) }
                            }
                        ), in: 0...total)
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
    }

    private func duplicate(_ zone: WatermarkZone) {
        var copy = WatermarkZone(rect: zone.rect, start: zone.start, end: zone.end)
        copy.rect.origin.x = min(max(0, zone.rect.minX + 0.04), 1 - zone.rect.width)
        copy.rect.origin.y = min(max(0, zone.rect.minY + 0.04), 1 - zone.rect.height)
        add([copy])
    }

    // MARK: - Mode

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $mode) {
                ForEach(WatermarkMode.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Intensité")).font(.subheadline.weight(.semibold))
                Slider(value: $strength, in: 0...1)
            }
            Text(L("Effacer recopie les pixels voisins pour faire disparaître le logo. Flou et Pixels le masquent."))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Export

    @ViewBuilder
    private var exportSection: some View {
        if exporter.running {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Création de la copie… {percent} %", ["percent": "\(Int(exporter.progress * 100))"]))
                ProgressView(value: exporter.progress)
                Button(L("Annuler"), role: .destructive) { exporter.cancel() }
            }
        } else if let result = exporter.result {
            VStack(alignment: .leading, spacing: 10) {
                Label(L("Copie créée : {name}", ["name": result.lastPathComponent]), systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
                HStack(spacing: 10) {
                    ShareLink(item: result) {
                        Label(L("Partager"), systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button {
                        PhotoSaver.save(video: result, images: []) { ok, reason in
                            if ok {
                                model.show(L("Ajouté à l'app Photos."), .ok)
                            } else {
                                model.show(reason ?? L("Impossible d'ajouter à l'app Photos."), .warn)
                            }
                        }
                    } label: {
                        Label(L("Ajouter à l'app Photos"), systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button(L("Terminé")) { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let failed = exporter.failed {
                    Label(failed, systemImage: "exclamationmark.triangle").foregroundColor(.orange)
                }
                Button {
                    exporter.export(source: track.fileURL, zones: zones, mode: mode, strength: strength)
                } label: {
                    Label(L("Créer la copie sans filigrane"), systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(zones.isEmpty)
                Text(L("L'original est conservé. La copie apparaît dans la bibliothèque, à côté de la vidéo."))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - Image

    private func loadFrame() {
        let url = track.fileURL
        let at = time
        DispatchQueue.global(qos: .userInitiated).async {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1280, height: 1280)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.3, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.3, preferredTimescale: 600)
            guard let image = try? generator.copyCGImage(at: CMTime(seconds: at, preferredTimescale: 600), actualTime: nil) else { return }
            DispatchQueue.main.async {
                original = image
                originalImage = UIImage(cgImage: image)
                frameTime = at
                renderPreview()
            }
        }
    }

    /// Calcule l'aperçu du résultat avec le même traitement que l'export.
    private func renderPreview() {
        guard let source = original else { return }
        let current = zones
        let chosen = mode
        let level = strength
        let at = frameTime
        let token = UUID()
        renderToken = token
        guard !current.isEmpty else {
            preview = nil
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let input = CIImage(cgImage: source)
            let output = WatermarkFilter.apply(to: input, zones: current, mode: chosen, strength: level, at: at)
            guard let rendered = WatermarkView.context.createCGImage(output, from: input.extent) else { return }
            DispatchQueue.main.async {
                // Un calcul plus récent a pris la place de celui-ci : on l'ignore.
                guard renderToken == token else { return }
                preview = UIImage(cgImage: rendered)
            }
        }
    }
}
