import AVFoundation
import SwiftUI

/// Couper un extrait d'une vidéo : on choisit le début et la fin, on écoute,
/// puis on enregistre une copie. La vidéo d'origine n'est pas touchée.
struct ClipView: View {
    let track: Track
    let start: Double

    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var strip = FramePreview()
    @StateObject private var exporter = ClipExporter()
    @State private var duration: Double = 0
    @State private var from: Double = 0
    @State private var to: Double = 0
    @State private var frames: [UIImage] = []
    @State private var editing = 0      // 0 = début, 1 = fin
    @State private var note: String?
    /// Rognage : proportions du cadre gardé (0 = image d'origine).
    @State private var ratio: Double = 0
    /// Rotation en quarts de tour (0, 1, 2, 3).
    @State private var quarter = 0
    @State private var mute = false

    private var length: Double { max(0, to - from) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L("Choisissez le début et la fin, puis créez l'extrait. La vidéo d'origine n'est pas modifiée."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    filmstrip
                    handles
                    summary
                    framing
                    if let note = note {
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                    actions
                }
                .padding()
            }
            .navigationTitle(L("Couper et rogner"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Fermer")) {
                        exporter.cancel()
                        dismiss()
                    }
                }
            }
            .onAppear(perform: load)
            .onChange(of: exporter.result) { value in
                if value != nil { model.rescan(force: true) }
            }
        }
    }

    // MARK: - Bande d'images

    private var filmstrip: some View {
        GeometryReader { proxy in
            let total = max(duration, 1)
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(Array(frames.enumerated()), id: \.offset) { _, image in
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: proxy.size.width / CGFloat(max(frames.count, 1)), height: 74)
                            .clipped()
                    }
                }
                .frame(width: proxy.size.width, height: 74)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                if frames.isEmpty {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 74)
                }
                // Ce qui est gardé reste clair, le reste est assombri.
                Rectangle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: proxy.size.width * CGFloat(min(1, from / total)), height: 74)
                Rectangle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: proxy.size.width * CGFloat(max(0, 1 - to / total)), height: 74)
                    .offset(x: proxy.size.width * CGFloat(min(1, to / total)))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.brand, lineWidth: 3)
                    .frame(width: max(6, proxy.size.width * CGFloat(min(1, length / total))), height: 74)
                    .offset(x: proxy.size.width * CGFloat(min(1, from / total)))
            }
            .frame(height: 74)
        }
        .frame(height: 74)
    }

    private var handles: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(L("Début")).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(Fmt.clock(from)).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { from },
                    set: { value in
                        from = min(value, max(0, to - 0.5))
                        editing = 0
                        strip.request(from)
                    }
                ), in: 0...max(duration, 1))
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(L("Fin")).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(Fmt.clock(to)).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { to },
                    set: { value in
                        to = max(value, min(duration, from + 0.5))
                        editing = 1
                        strip.request(to)
                    }
                ), in: 0...max(duration, 1))
            }
            HStack(spacing: 8) {
                ForEach([5.0, 15.0, 30.0, 60.0], id: \.self) { seconds in
                    Button {
                        to = min(duration, from + seconds)
                        strip.request(to)
                    } label: {
                        Text(L("{seconds} s", ["seconds": "\(Int(seconds))"]))
                            .font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 14) {
            if let image = strip.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 120, height: 70)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(editing == 0 ? L("Image de début") : L("Image de fin"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(L("Durée de l'extrait : {time}", ["time": Fmt.clock(length)]))
                    .font(.system(size: 15, weight: .semibold))
            }
            Spacer()
        }
    }

    /// Rogner, tourner, couper le son.
    private var framing: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Cadre")).font(.system(size: 13, weight: .semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ClipExporter.ratios, id: \.value) { item in
                        Button {
                            ratio = item.value
                        } label: {
                            Text(L(item.label))
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(ratio == item.value ? Color.brand : Color.white.opacity(0.1)))
                                .foregroundColor(ratio == item.value ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack(spacing: 10) {
                Button {
                    quarter = (quarter + 1) % 4
                } label: {
                    Label(quarter == 0 ? L("Tourner") : L("Tourné de {deg}°", ["deg": "\(quarter * 90)"]),
                          systemImage: "rotate.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Toggle(isOn: $mute) {
                    Label(L("Sans le son"), systemImage: "speaker.slash")
                }
                .toggleStyle(.button)
                .buttonStyle(.bordered)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if exporter.running {
                ProgressView(value: exporter.progress)
                HStack {
                    Text(L("Création de l'extrait… {percent} %", ["percent": "\(Int(exporter.progress * 100))"]))
                        .font(.footnote)
                    Spacer()
                    Button(L("Annuler")) { exporter.cancel() }
                        .font(.footnote.weight(.semibold))
                }
            } else if let result = exporter.result {
                Text(L("Extrait créé : {name}", ["name": result.lastPathComponent]))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.green)
                HStack(spacing: 10) {
                    Button {
                        PhotoSaver.save(video: result, images: []) { ok, message in
                            note = ok ? L("Ajouté à l'app Photos.") : message
                        }
                    } label: {
                        Label(L("Ajouter à l'app Photos"), systemImage: "photo.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    ShareLink(item: result) {
                        Label(L("Partager"), systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button(L("Couper un autre extrait")) { exporter.reset() }
                    .font(.footnote.weight(.semibold))
            } else {
                if let failed = exporter.failed {
                    Text(failed).font(.footnote).foregroundColor(.orange)
                }
                Button {
                    note = nil
                    exporter.export(source: track.fileURL, from: from, to: to,
                                    ratio: ratio, quarter: quarter, mute: mute)
                } label: {
                    Label(L("Créer l'extrait"), systemImage: "scissors")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(length < 0.5)
            }
        }
    }

    // MARK: - Chargement

    private func load() {
        strip.prepare(track.fileURL)
        let asset = AVURLAsset(url: track.fileURL)
        let total = asset.duration.seconds
        duration = total.isFinite && total > 0 ? total : (track.duration ?? 0)
        from = min(max(0, start), max(0, duration - 1))
        to = min(duration, from + min(30, max(5, duration / 10)))
        strip.request(from)
        buildStrip()
    }

    /// Dix images réparties sur toute la vidéo, pour voir où on coupe.
    private func buildStrip() {
        guard duration > 1 else { return }
        let url = track.fileURL
        let total = duration
        DispatchQueue.global(qos: .userInitiated).async {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 180, height: 180)
            generator.requestedTimeToleranceBefore = .positiveInfinity
            generator.requestedTimeToleranceAfter = .positiveInfinity
            var made: [UIImage] = []
            for index in 0..<10 {
                let seconds = total * (Double(index) + 0.5) / 10
                if let image = try? generator.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: nil) {
                    made.append(UIImage(cgImage: image))
                }
            }
            let built = made
            DispatchQueue.main.async { frames = built }
        }
    }
}

/// Écrit l'extrait choisi dans un nouveau fichier, à côté de la vidéo d'origine.
final class ClipExporter: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var result: URL?
    @Published private(set) var failed: String?

    private var session: AVAssetExportSession?
    private var timer: Timer?

    func reset() {
        result = nil
        failed = nil
        progress = 0
    }

    /// Cadres proposés : (nom, largeur / hauteur ; 0 = celui de la vidéo).
    static let ratios: [(label: String, value: Double)] = [
        ("Original", 0), ("9:16 (story)", 9.0 / 16), ("1:1 (carré)", 1), ("4:5", 4.0 / 5), ("16:9", 16.0 / 9),
    ]

    /// Copie avec rognage, rotation et son coupé : composition + transformation de l'image.
    private static func edited(_ asset: AVURLAsset, from: Double, to: Double, ratio: Double,
                               quarter: Int, mute: Bool) -> (AVAsset, AVVideoComposition?)? {
        guard let source = asset.tracks(withMediaType: .video).first else { return nil }
        let range = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600),
                                duration: CMTime(seconds: to - from, preferredTimescale: 600))
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              (try? video.insertTimeRange(range, of: source, at: .zero)) != nil else { return nil }
        if !mute {
            for audio in asset.tracks(withMediaType: .audio) {
                let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                try? track?.insertTimeRange(range, of: audio, at: .zero)
            }
        }
        // Image redressée (orientation de la prise de vue), puis tournée de quarter × 90°.
        func normalized(_ transform: CGAffineTransform, size: CGSize) -> (CGAffineTransform, CGSize) {
            let box = CGRect(origin: .zero, size: size).applying(transform)
            return (transform.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY)),
                    CGSize(width: abs(box.width), height: abs(box.height)))
        }
        var (transform, size) = normalized(source.preferredTransform, size: source.naturalSize)
        if quarter % 4 != 0 {
            let turn = normalized(CGAffineTransform(rotationAngle: CGFloat(quarter % 4) * .pi / 2), size: size)
            transform = transform.concatenating(turn.0)
            size = turn.1
        }
        // Cadre centré aux proportions choisies.
        var crop = CGRect(origin: .zero, size: size)
        if ratio > 0 {
            if size.width / size.height > CGFloat(ratio) {
                crop.size.width = size.height * CGFloat(ratio)
                crop.origin.x = (size.width - crop.width) / 2
            } else {
                crop.size.height = size.width / CGFloat(ratio)
                crop.origin.y = (size.height - crop.height) / 2
            }
        }
        transform = transform.concatenating(CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        let render = CGSize(width: max(2, (crop.width / 2).rounded() * 2), height: max(2, (crop.height / 2).rounded() * 2))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        layer.setTransform(transform, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
        instruction.layerInstructions = [layer]
        let settings = AVMutableVideoComposition()
        settings.renderSize = render
        let fps = source.nominalFrameRate > 1 ? source.nominalFrameRate : 30
        settings.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(60, fps.rounded())))
        settings.instructions = [instruction]
        return (composition, settings)
    }

    func export(source: URL, from: Double, to: Double, ratio: Double = 0, quarter: Int = 0, mute: Bool = false) {
        guard !running, to > from else { return }
        running = true
        progress = 0
        result = nil
        failed = nil
        let asset = AVURLAsset(url: source)
        let reframed = ratio > 0 || quarter % 4 != 0
        var exportAsset: AVAsset = asset
        var composition: AVVideoComposition?
        if reframed || mute {
            guard let made = ClipExporter.edited(asset, from: from, to: to, ratio: ratio, quarter: quarter, mute: mute) else {
                running = false
                failed = L("Extrait impossible pour cette vidéo.")
                return
            }
            exportAsset = made.0
            composition = reframed ? made.1 : nil
        }
        let preset = AVAssetExportSession.exportPresets(compatibleWith: exportAsset).contains(AVAssetExportPresetHighestQuality)
            ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough
        guard let export = AVAssetExportSession(asset: exportAsset, presetName: preset) else {
            running = false
            failed = L("Extrait impossible pour cette vidéo.")
            return
        }
        let target = ClipExporter.targetURL(for: source)
        export.outputURL = target
        export.outputFileType = export.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
        if let composition = composition {
            export.videoComposition = composition
        }
        if exportAsset === asset {
            export.timeRange = CMTimeRange(
                start: CMTime(seconds: from, preferredTimescale: 600),
                duration: CMTime(seconds: to - from, preferredTimescale: 600)
            )
        }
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
                    self.failed = export.error?.localizedDescription ?? L("Extrait impossible pour cette vidéo.")
                }
                self.session = nil
            }
        }
    }

    func cancel() {
        session?.cancelExport()
    }

    /// « Ma vidéo (extrait).mp4 » à côté de l'original, sans écraser un fichier existant.
    static func targetURL(for source: URL) -> URL {
        let folder = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + " (" + L("extrait") + ")"
        var candidate = folder.appendingPathComponent(base + ".mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(base + " \(n).mp4")
            n += 1
        }
        return candidate
    }
}
