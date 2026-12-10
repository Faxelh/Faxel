import AVFoundation
import Combine
import Foundation
import UIKit

/// Images d'aperçu d'une vidéo, préparées à la demande pendant qu'on déplace la barre.
/// Un seul générateur par vidéo, des images gardées en mémoire : le défilement reste fluide.
final class FramePreview: ObservableObject {
    @Published private(set) var image: UIImage?

    private var url: URL?
    private var generator: AVAssetImageGenerator?
    private let cache = NSCache<NSNumber, UIImage>()
    private let queue = DispatchQueue(label: "faxel.preview", qos: .userInitiated)
    private var inFlight = false
    private var wanted: Double?
    /// Une image par tranche de 2 secondes : assez précis, et peu d'images à préparer.
    private let step: Double = 2

    init() {
        cache.countLimit = 120
        cache.totalCostLimit = 24 * 1024 * 1024
    }

    func prepare(_ url: URL) {
        guard self.url != url else { return }
        self.url = url
        cache.removeAllObjects()
        image = nil
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        // Une image proche suffit : c'est beaucoup plus rapide qu'une image exacte.
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        self.generator = generator
    }

    func clear() {
        wanted = nil
        image = nil
    }

    /// Demande l'image de ce moment ; la dernière demande gagne.
    func request(_ time: Double) {
        let slot = max(0, (time / step).rounded(.down))
        let key = NSNumber(value: slot)
        if let found = cache.object(forKey: key) {
            image = found
            return
        }
        wanted = slot * step
        guard !inFlight else { return }
        pull()
    }

    private func pull() {
        guard let generator = generator, let seconds = wanted else { return }
        wanted = nil
        inFlight = true
        let key = NSNumber(value: (seconds / step).rounded(.down))
        queue.async { [weak self] in
            let made = try? generator.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: nil)
            let picture = made.map { UIImage(cgImage: $0) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.inFlight = false
                if let picture = picture {
                    let cost = picture.cgImage.map { $0.bytesPerRow * $0.height } ?? 1
                    self.cache.setObject(picture, forKey: key, cost: max(1, cost))
                    self.image = picture
                }
                // Une demande est arrivée pendant le calcul : on enchaîne.
                if self.wanted != nil { self.pull() }
            }
        }
    }
}

/// Un chapitre : un passage de la vidéo entre deux changements de scène.
struct VideoChapter: Codable, Identifiable, Equatable {
    var start: Double
    var end: Double
    var id: Double { start }
    var length: Double { max(0, end - start) }
}

/// Découpe une vidéo en chapitres en repérant les changements de scène,
/// directement sur l'iPhone. Le résultat est gardé pour ne le calculer qu'une fois.
final class SceneScan: ObservableObject {
    static let shared = SceneScan()

    @Published private(set) var chapters: [VideoChapter] = []
    @Published private(set) var scanning = false
    @Published private(set) var progress: Double = 0

    private var url: URL?
    private var cancelled = false
    private let queue = DispatchQueue(label: "faxel.scenes", qos: .utility)

    private static var folder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Faxel/scenes", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func cacheURL(_ url: URL) -> URL {
        var hash: UInt64 = 1469598103934665603
        for byte in Array(url.path.utf8) {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return folder.appendingPathComponent("\(hash).json")
    }

    /// Charge les chapitres déjà calculés pour cette vidéo (sans rien recalculer).
    func load(_ url: URL) {
        guard self.url != url else { return }
        cancel()
        self.url = url
        chapters = []
        progress = 0
        if let data = try? Data(contentsOf: SceneScan.cacheURL(url)),
           let saved = try? JSONDecoder().decode([VideoChapter].self, from: data) {
            chapters = saved
        }
    }

    func cancel() {
        cancelled = true
        scanning = false
    }

    func forget(_ url: URL) {
        try? FileManager.default.removeItem(at: SceneScan.cacheURL(url))
        if self.url == url { chapters = [] }
    }

    /// Repère les changements de scène, puis en fait des chapitres d'au moins 25 secondes.
    func scan(_ url: URL, duration: Double) {
        guard !scanning, duration > 60 else { return }
        load(url)
        guard chapters.isEmpty else { return }
        scanning = true
        cancelled = false
        progress = 0
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 96, height: 96)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        queue.async { [weak self] in
            guard let self = self else { return }
            let step: Double = max(2, duration / 900)   // au plus 900 images examinées
            var previous: [Float]?
            var cuts: [Double] = []
            var seconds: Double = 0
            while seconds < duration - 1 {
                if self.cancelled { break }
                if let signature = SceneScan.signature(generator, at: seconds) {
                    if let before = previous {
                        var difference: Float = 0
                        for i in 0..<min(before.count, signature.count) {
                            difference += abs(before[i] - signature[i])
                        }
                        difference /= Float(max(1, signature.count))
                        // Grand écart entre deux images voisines : la scène a changé.
                        if difference > 28 { cuts.append(seconds) }
                    }
                    previous = signature
                }
                seconds += step
                let value = min(1, seconds / duration)
                DispatchQueue.main.async { self.progress = value }
            }
            let built = SceneScan.chapters(from: cuts, duration: duration)
            DispatchQueue.main.async {
                self.scanning = false
                self.progress = 1
                guard !self.cancelled, self.url == url else { return }
                self.chapters = built
                if let data = try? JSONEncoder().encode(built) {
                    try? data.write(to: SceneScan.cacheURL(url), options: .atomic)
                }
            }
        }
    }

    /// Une petite empreinte de l'image : sa luminosité sur une grille de 8 × 8.
    private static func signature(_ generator: AVAssetImageGenerator, at seconds: Double) -> [Float]? {
        guard let image = try? generator.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: nil) else { return nil }
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? pixels.map { Float($0) } : nil
    }

    private static func chapters(from cuts: [Double], duration: Double) -> [VideoChapter] {
        var marks: [Double] = [0]
        for cut in cuts where cut - (marks.last ?? 0) >= 25 {
            marks.append(cut)
        }
        guard marks.count > 1 else { return [] }
        var built: [VideoChapter] = []
        for (offset, start) in marks.enumerated() {
            let end = offset + 1 < marks.count ? marks[offset + 1] : duration
            built.append(VideoChapter(start: start, end: end))
        }
        // Dernier chapitre trop court : on le fond dans le précédent.
        if let last = built.last, last.length < 15, built.count > 1 {
            built.removeLast()
            built[built.count - 1].end = duration
        }
        return built
    }
}
