import AVFoundation
import Foundation
import UIKit

/// Un repère posé dans une vidéo, pour y revenir plus tard.
struct VideoMark: Codable, Identifiable, Equatable {
    var time: Double
    var name: String
    var id: Double { time }
}

/// Les repères de toutes les vidéos, gardés sur l'iPhone.
final class Bookmarks: ObservableObject {
    static let shared = Bookmarks()

    @Published private(set) var all: [String: [VideoMark]] = [:]

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("faxel-marks.json")
    }

    init() {
        if let data = try? Data(contentsOf: Bookmarks.fileURL),
           let saved = try? JSONDecoder().decode([String: [VideoMark]].self, from: data) {
            all = saved
        }
    }

    func marks(for path: String) -> [VideoMark] {
        (all[path] ?? []).sorted { $0.time < $1.time }
    }

    func add(_ mark: VideoMark, for path: String) {
        var list = all[path] ?? []
        // Deux repères au même endroit : on garde le nouveau nom.
        list.removeAll { abs($0.time - mark.time) < 1 }
        list.append(mark)
        all[path] = list.sorted { $0.time < $1.time }
        save()
    }

    func remove(_ mark: VideoMark, for path: String) {
        var list = all[path] ?? []
        list.removeAll { $0.id == mark.id }
        if list.isEmpty { all.removeValue(forKey: path) } else { all[path] = list }
        save()
    }

    func rename(_ mark: VideoMark, to name: String, for path: String) {
        guard var list = all[path], let index = list.firstIndex(where: { $0.id == mark.id }) else { return }
        list[index].name = name
        all[path] = list
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: Bookmarks.fileURL, options: .atomic)
    }
}

/// Enregistre l'image affichée d'une vidéo dans l'app Photos.
enum FrameCapture {
    static func save(url: URL, at seconds: Double, completion: @escaping (Bool, String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
            guard let made = try? generator.copyCGImage(at: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
                                                        actualTime: nil) else {
                DispatchQueue.main.async { completion(false, L("Image impossible à enregistrer.")) }
                return
            }
            let picture = UIImage(cgImage: made)
            guard let data = picture.jpegData(compressionQuality: 0.95) else {
                DispatchQueue.main.async { completion(false, L("Image impossible à enregistrer.")) }
                return
            }
            let folder = FileManager.default.temporaryDirectory
            let file = folder.appendingPathComponent("Cinevo-\(Int(seconds)).jpg")
            do {
                try data.write(to: file, options: .atomic)
            } catch {
                DispatchQueue.main.async { completion(false, L("Image impossible à enregistrer.")) }
                return
            }
            DispatchQueue.main.async {
                PhotoSaver.save(video: nil, images: [file]) { ok, message in
                    completion(ok, message)
                }
            }
        }
    }
}
