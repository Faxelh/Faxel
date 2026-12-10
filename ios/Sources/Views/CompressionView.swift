import AVFoundation
import Photos
import SwiftUI
import UIKit

// MARK: - Source et réglages

/// Ce qu'on compresse : une vidéo de l'app ou une vidéo de la photothèque.
private enum CompressionSource: Identifiable {
    case app(Track)
    case photo(PHAsset)

    var id: String {
        switch self {
        case .app(let track): return "app-" + track.path
        case .photo(let asset): return "photo-" + asset.localIdentifier
        }
    }
}

/// Informations affichées avant de compresser.
private struct VideoFacts {
    var name = ""
    var duration = 0.0
    var bytes = 0.0
    var width = 0.0
    var height = 0.0

    var shortEdge: Double { min(width, height) }
    var resolution: String {
        guard width > 0, height > 0 else { return "—" }
        return "\(Int(max(width, height)))×\(Int(min(width, height)))"
    }
}

/// Une qualité de compression proposée.
private struct CompressionPreset: Identifiable {
    let id: String
    let title: String
    let detail: String
    let icon: String
    let exportPreset: String
    /// Petit côté visé en pixels (0 : on garde la définition d'origine).
    let shortEdge: Double
    /// Débit vidéo visé (kb/s) pour estimer la taille du fichier.
    let videoKbps: Double

    static var all: [CompressionPreset] {
        [
            CompressionPreset(id: "small", title: L("Très compacte"), detail: L("480p · fichier minuscule"),
                              icon: "arrow.down.right.and.arrow.up.left", exportPreset: AVAssetExportPreset640x480,
                              shortEdge: 480, videoKbps: 900),
            CompressionPreset(id: "balanced", title: L("Équilibrée"), detail: L("720p · idéale pour partager"),
                              icon: "scale.3d", exportPreset: AVAssetExportPreset1280x720,
                              shortEdge: 720, videoKbps: 2200),
            CompressionPreset(id: "high", title: L("Haute qualité"), detail: L("1080p · proche de l'original"),
                              icon: "sparkles.tv", exportPreset: AVAssetExportPreset1920x1080,
                              shortEdge: 1080, videoKbps: 4500),
            CompressionPreset(id: "hevc", title: L("Même définition (HEVC)"),
                              detail: L("Garde la résolution, fichier bien plus léger"),
                              icon: "wand.and.stars", exportPreset: AVAssetExportPresetHEVCHighestQuality,
                              shortEdge: 0, videoKbps: 0),
        ]
    }

    /// Taille approximative du fichier obtenu. On part du débit réel de la vidéo : une vidéo déjà
    /// très légère ne gagne presque rien en baissant la définition, mais gagne beaucoup en HEVC.
    func estimate(for facts: VideoFacts) -> Double {
        guard facts.bytes > 0 else { return 0 }
        guard facts.duration >= 1 else { return facts.bytes * (shortEdge == 0 ? 0.5 : 0.6) }
        if shortEdge == 0 { return facts.bytes * 0.5 }
        let sourceEdge = facts.shortEdge > 0 ? facts.shortEdge : shortEdge
        let edge = min(shortEdge, sourceEdge)
        // Taille à qualité égale : proportionnelle au nombre de pixels (un peu de marge pour le ré-encodage).
        let byPixels = facts.bytes * pow(edge / sourceEdge, 2) * 0.9
        // Plafond du débit visé par ce niveau de qualité.
        let byBitrate = facts.duration * (videoKbps * pow(edge / shortEdge, 2) + 128) * 1000 / 8
        return min(byPixels, byBitrate, facts.bytes * 0.98)
    }
}

// MARK: - Travail de compression

/// Lance et suit une compression ; le résultat est écrit dans un fichier temporaire.
private final class CompressionJob: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running
        case done
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var progress = 0.0
    @Published var output: URL?
    @Published var outputBytes = 0.0
    private var session: AVAssetExportSession?
    private var timer: Timer?

    func start(asset: AVAsset, preset requested: String) {
        discard()
        progress = 0
        phase = .running
        var preset = requested
        if !AVAssetExportSession.exportPresets(compatibleWith: asset).contains(preset) {
            preset = AVAssetExportPresetMediumQuality
        }
        guard let export = AVAssetExportSession(asset: asset, presetName: preset) else {
            phase = .failed(L("Cette vidéo ne peut pas être compressée."))
            return
        }
        let type: AVFileType = export.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
        guard export.supportedFileTypes.contains(type) else {
            phase = .failed(L("Le format de compression n'est pas compatible avec cette vidéo."))
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + (type == .mp4 ? ".mp4" : ".mov"))
        export.outputURL = url
        export.outputFileType = type
        export.shouldOptimizeForNetworkUse = true
        session = export
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self = self, let current = self.session else { return }
            self.progress = Double(current.progress)
        }
        export.exportAsynchronously { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.timer?.invalidate()
                self.timer = nil
                let status = export.status
                self.session = nil
                if status == .completed {
                    self.progress = 1
                    self.output = url
                    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
                    self.outputBytes = (attributes?[.size] as? NSNumber)?.doubleValue ?? 0
                    self.phase = .done
                } else {
                    try? FileManager.default.removeItem(at: url)
                    self.phase = status == .cancelled
                        ? .idle
                        : .failed(export.error?.localizedDescription ?? L("La compression a échoué."))
                }
            }
        }
    }

    func cancel() {
        session?.cancelExport()
    }

    /// Supprime le fichier temporaire et revient à l'état initial.
    func discard() {
        timer?.invalidate()
        timer = nil
        if let output = output { try? FileManager.default.removeItem(at: output) }
        output = nil
        outputBytes = 0
        if phase != .running { phase = .idle }
    }
}

// MARK: - Vignettes

private func compressionFrame(url: URL, maxSide: CGFloat) -> UIImage? {
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxSide, height: maxSide)
    generator.requestedTimeToleranceBefore = .positiveInfinity
    generator.requestedTimeToleranceAfter = .positiveInfinity
    let total = max(CMTimeGetSeconds(asset.duration), 1)
    for moment in [total * 0.1, 1.0, 0.0] {
        let time = CMTime(seconds: min(max(moment, 0), max(total - 0.2, 0)), preferredTimescale: 600)
        if let image = try? generator.copyCGImage(at: time, actualTime: nil) { return UIImage(cgImage: image) }
    }
    return nil
}

/// Vraie image de la vidéo (jamais un simple pictogramme).
private struct CompressionThumb: View {
    let source: CompressionSource
    var maxSide: CGFloat = 480
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(.tertiarySystemFill)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "film").font(.system(size: 22)).foregroundStyle(.secondary)
            }
        }
        .task(id: source.id) { await load() }
    }

    private func load() async {
        switch source {
        case .app(let track):
            if let text = MediaLibrary.shared.artwork(track), let url = URL(string: text), url.isFileURL,
               let saved = UIImage(contentsOfFile: url.path) {
                image = saved
                return
            }
            let url = track.fileURL
            let side = maxSide
            image = await Task.detached { compressionFrame(url: url, maxSide: side) }.value
        case .photo(let asset):
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            let side = maxSide
            let result: UIImage? = await withCheckedContinuation { continuation in
                var answered = false
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                                      contentMode: .aspectFill, options: options) { value, _ in
                    guard !answered else { return }
                    answered = true
                    continuation.resume(returning: value)
                }
            }
            image = result
        }
    }
}

// MARK: - Choix de la vidéo

/// Choisit une vidéo (photothèque ou bibliothèque de l'app), puis ouvre l'écran de réglage.
struct CompressionView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var sourceTab = 0
    @State private var photoVideos: [PHAsset] = []
    @State private var photosAuthorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var chosen: CompressionSource?
    @State private var showDetail = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    init(startOnApp: Bool = false) {
        _sourceTab = State(initialValue: startOnApp ? 1 : 0)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker(L("Source"), selection: $sourceTab) {
                        Text(L("Photos")).tag(0)
                        Text(L("Vidéos de l'app")).tag(1)
                    }
                    .pickerStyle(.segmented)
                    Text(L("Touchez une vidéo pour choisir la qualité et voir la taille obtenue."))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    if sourceTab == 0 { photosGrid } else { appGrid }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(L("Compresser une vidéo"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(L("Actualiser"))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Fermer")) { dismiss() }
                }
            }
            .navigationDestination(isPresented: $showDetail) {
                if let chosen {
                    CompressionDetailView(source: chosen, onClose: { dismiss() })
                        .environmentObject(model)
                }
            }
        }
        .presentationDetents([.large])
        .onAppear { loadPhotos() }
        .onChange(of: showDetail) { open in
            if !open { refresh() }   // retour de l'écran de compression : liste à jour
        }
    }

    // MARK: Vidéos de l'app

    @ViewBuilder
    private var appGrid: some View {
        if model.videos.isEmpty {
            EmptyState(icon: "film", title: L("Aucune vidéo à compresser"), subtitle: "")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 50)
        } else {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(model.videos) { track in
                    Button {
                        chosen = .app(track)
                        showDetail = true
                    } label: {
                        card(source: .app(track), title: track.title,
                             duration: MediaLibrary.shared.duration(track) ?? 0, bytes: fileSize(track.path))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Photothèque

    @ViewBuilder
    private var photosGrid: some View {
        switch photosAuthorization {
        case .authorized, .limited:
            if photoVideos.isEmpty {
                EmptyState(icon: "film", title: L("Aucune vidéo à compresser"),
                           subtitle: L("Votre photothèque ne contient pas de vidéo."))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
            } else {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(photoVideos, id: \.localIdentifier) { asset in
                        Button {
                            chosen = .photo(asset)
                            showDetail = true
                        } label: {
                            card(source: .photo(asset), title: photoAssetName(asset),
                                 duration: asset.duration, bytes: photoAssetSize(asset))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        case .notDetermined:
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 48)
        default:
            VStack(spacing: 12) {
                Label(L("Accès aux Photos refusé"), systemImage: "lock.circle")
                Text(L("Autorisez Cinevo à accéder à vos photos dans les Réglages pour compresser vos vidéos."))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(L("Ouvrir les Réglages")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        }
    }

    private func card(source: CompressionSource, title: String, duration: Double, bytes: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CompressionThumb(source: source, maxSide: 420)
                .frame(height: 112)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    if duration > 0 { pill(Fmt.clock(duration)) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if bytes > 0 { pill(Fmt.size(bytes)) }
                }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
        }
        .padding(8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.black.opacity(0.62)))
            .padding(6)
    }

    /// Recharge la liste (vidéos de l'app et Photos), par exemple après une compression.
    private func refresh() {
        model.rescan(force: true) {}
        loadPhotos()
    }

    private func loadPhotos() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { updated in
                DispatchQueue.main.async {
                    photosAuthorization = updated
                    if updated == .authorized || updated == .limited { loadPhotos() }
                }
            }
            return
        }
        photosAuthorization = status
        guard status == .authorized || status == .limited else { return }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: .video, options: options)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        photoVideos = assets
    }
}

// MARK: - Réglage et résultat

private struct CompressionDetailView: View {
    let source: CompressionSource
    let onClose: () -> Void
    @EnvironmentObject private var model: AppModel
    @StateObject private var job = CompressionJob()
    @State private var facts = VideoFacts()
    @State private var presetID = "balanced"
    @State private var recommendedID = "balanced"
    @State private var message: String?
    @State private var messageIsError = false
    @State private var confirmReplace = false
    @State private var finished = false

    private var presets: [CompressionPreset] { CompressionPreset.all }
    private var selected: CompressionPreset { presets.first { $0.id == presetID } ?? presets[1] }
    private var running: Bool { job.phase == .running }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                header
                switch job.phase {
                case .running:
                    progressCard
                case .done:
                    resultCard
                default:
                    presetList
                    if case .failed(let text) = job.phase { note(text, error: true) }
                }
                if let message { note(message, error: messageIsError) }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(L("Compression"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(running)
        .toolbar {
            if job.phase == .done {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        job.discard()
                        message = nil
                        finished = false
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(L("Actualiser"))
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .confirmationDialog(L("Remplacer l'original ?"), isPresented: $confirmReplace, titleVisibility: .visible) {
            Button(L("Remplacer l'original"), role: .destructive) { replaceOriginal() }
            Button(L("Annuler"), role: .cancel) {}
        } message: {
            Text(L("La vidéo d'origine sera supprimée définitivement."))
        }
        .task { await loadFacts() }
        .onChange(of: running) { value in
            UIApplication.shared.isIdleTimerDisabled = value
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if running { job.cancel() }
            job.discard()
        }
    }

    // MARK: Parties de l'écran

    private var header: some View {
        HStack(spacing: 14) {
            CompressionThumb(source: source, maxSide: 360)
                .frame(width: 128, height: 82)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(facts.name.isEmpty ? "…" : facts.name)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
                HStack(spacing: 6) {
                    chip(Fmt.size(facts.bytes))
                    if facts.duration > 0 { chip(Fmt.clock(facts.duration)) }
                }
                if facts.width > 0 { chip(facts.resolution) }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color(.tertiarySystemFill)))
    }

    private var presetList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Qualité"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            ForEach(presets) { preset in
                presetRow(preset)
            }
            if selected.id == "hevc" {
                Text(L("Le format HEVC se lit sur les appareils récents."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
    }

    private func presetRow(_ preset: CompressionPreset) -> some View {
        let isSelected = preset.id == presetID
        let size = preset.estimate(for: facts)
        let gain = facts.bytes > 0 ? 1 - size / facts.bytes : 0
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            presetID = preset.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: preset.icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white : Color.brand)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(isSelected ? Color.brand : Color.brand.opacity(0.12)))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(preset.title).font(.system(size: 15, weight: .semibold))
                        if preset.id == recommendedID {
                            Text(L("Recommandé"))
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.brand)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.brand.opacity(0.14)))
                        }
                    }
                    Text(preset.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("≈ " + Fmt.size(size))
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    Text(gain > 0.04 ? "−\(Int((gain * 100).rounded())) %" : L("Aucun gain"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(gain > 0.04 ? Color.green : Color.secondary)
                }
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isSelected ? Color.brand : Color.clear, lineWidth: 2))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var progressCard: some View {
        VStack(spacing: 14) {
            Text("\(Int((job.progress * 100).rounded())) %")
                .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
            ProgressView(value: job.progress)
                .tint(Color.brand)
            Text(L("Compression en cours…"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Text(L("L'écran reste allumé pendant la compression."))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var resultCard: some View {
        let before = max(facts.bytes, 1)
        let after = job.outputBytes
        let saved = max(before - after, 0)
        let percent = Int(((1 - after / before) * 100).rounded())
        let small = after >= before * 0.95
        return VStack(spacing: 14) {
            HStack(spacing: 0) {
                VStack(spacing: 4) {
                    Text(L("Avant")).font(.system(size: 12)).foregroundStyle(.secondary)
                    Text(Fmt.size(facts.bytes)).font(.system(size: 18, weight: .semibold).monospacedDigit())
                }
                .frame(maxWidth: .infinity)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                VStack(spacing: 4) {
                    Text(L("Après")).font(.system(size: 12)).foregroundStyle(.secondary)
                    Text(Fmt.size(after))
                        .font(.system(size: 18, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color.brand)
                }
                .frame(maxWidth: .infinity)
            }
            if small {
                Text(L("Gain faible : cette vidéo est déjà légère."))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                Text(L("Vous économisez {size} (−{percent} %)", ["size": Fmt.size(saved), "percent": "\(percent)"]))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.green)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func note(_ text: String, error: Bool) -> some View {
        Label(text, systemImage: error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(error ? Color.red : Color.green)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: Barre du bas

    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: 10) {
            switch job.phase {
            case .running:
                barButton(L("Annuler"), icon: "xmark", style: .secondary) { job.cancel() }
            case .done:
                doneActions
            default:
                barButton(L("Compresser la vidéo"), icon: "arrow.down.right.and.arrow.up.left", style: .primary) { start() }
                    .disabled(facts.bytes <= 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.bar)
    }

    @ViewBuilder
    private var doneActions: some View {
        switch source {
        case .photo:
            barButton(finished ? L("Enregistrée dans Photos.") : L("Enregistrer dans Photos"),
                      icon: finished ? "checkmark" : "photo.badge.plus", style: .primary) { saveToPhotos() }
                .disabled(finished)
        case .app:
            barButton(finished ? L("Ajoutée à la bibliothèque.") : L("Ajouter à la bibliothèque"),
                      icon: finished ? "checkmark" : "plus.rectangle.on.folder", style: .primary) { addToLibrary() }
                .disabled(finished)
        }
        HStack(spacing: 10) {
            if let output = job.output {
                ShareLink(item: output) {
                    Label(L("Partager ou enregistrer dans Fichiers"), systemImage: "square.and.arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            if case .app = source, !finished {
                Button { confirmReplace = true } label: {
                    Label(L("Remplacer l'original"), systemImage: "arrow.triangle.swap")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .foregroundStyle(Color.red)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        Button(L("Nouvelle compression")) {
            job.discard()
            message = nil
            finished = false
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
    }

    private enum BarStyle { case primary, secondary }

    private func barButton(_ title: String, icon: String, style: BarStyle, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(style == .primary ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(style == .primary ? Color.brand : Color(.tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: Actions

    private func loadFacts() async {
        switch source {
        case .app(let track):
            let url = track.fileURL
            let title = track.title
            let bytes = fileSize(track.path)
            facts = await Task.detached {
                let asset = AVURLAsset(url: url)
                var info = VideoFacts(name: title, duration: CMTimeGetSeconds(asset.duration), bytes: bytes)
                if let video = asset.tracks(withMediaType: .video).first {
                    let size = video.naturalSize.applying(video.preferredTransform)
                    info.width = abs(size.width)
                    info.height = abs(size.height)
                }
                if !info.duration.isFinite { info.duration = 0 }
                return info
            }.value
        case .photo(let asset):
            facts = VideoFacts(name: photoAssetName(asset), duration: asset.duration, bytes: photoAssetSize(asset),
                               width: Double(asset.pixelWidth), height: Double(asset.pixelHeight))
        }
        let pick = facts.shortEdge > 760 ? "balanced" : "hevc"
        recommendedID = pick
        presetID = pick
    }

    private func start() {
        message = nil
        finished = false
        let preset = selected.exportPreset
        switch source {
        case .app(let track):
            job.start(asset: AVURLAsset(url: track.fileURL), preset: preset)
        case .photo(let photo):
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            job.phase = .running
            PHImageManager.default().requestAVAsset(forVideo: photo, options: options) { avAsset, _, _ in
                DispatchQueue.main.async {
                    if let avAsset {
                        job.start(asset: avAsset, preset: preset)
                    } else {
                        job.phase = .failed(L("Cette vidéo ne peut pas être compressée."))
                    }
                }
            }
        }
    }

    private func saveToPhotos() {
        guard let output = job.output else { return }
        PhotoSaver.save(video: output, images: []) { ok, text in
            finished = ok
            messageIsError = !ok
            message = ok ? L("Enregistrée dans Photos.") : text
        }
    }

    private func libraryTarget(for original: URL, ext: String) -> URL {
        let base = original.deletingLastPathComponent()
            .appendingPathComponent(original.deletingPathExtension().lastPathComponent + " (compressée)")
        var target = base.appendingPathExtension(ext)
        var number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = URL(fileURLWithPath: base.path + " \(number)." + ext)
            number += 1
        }
        return target
    }

    private func addToLibrary() {
        guard case .app(let track) = source, let output = job.output else { return }
        let target = libraryTarget(for: track.fileURL, ext: output.pathExtension)
        do {
            try FileManager.default.copyItem(at: output, to: target)
            finished = true
            messageIsError = false
            message = L("Ajoutée à la bibliothèque.")
            model.rescan(force: true) {}
        } catch {
            messageIsError = true
            message = error.localizedDescription
        }
    }

    private func replaceOriginal() {
        guard case .app(let track) = source, let output = job.output else { return }
        let original = track.fileURL
        let target = original.deletingPathExtension().appendingPathExtension(output.pathExtension)
        do {
            if target == original {
                _ = try FileManager.default.replaceItemAt(original, withItemAt: output)
            } else {
                try FileManager.default.copyItem(at: output, to: target)
                try FileManager.default.removeItem(at: original)
            }
            finished = true
            messageIsError = false
            message = L("Original remplacé.")
            model.rescan(force: true) {}
        } catch {
            messageIsError = true
            message = error.localizedDescription
        }
    }
}

/// Extrait toute la piste sonore ou un passage choisi d'une vidéo locale.
struct VideoAudioConversionView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let track: Track
    @State private var trim = false
    @State private var duration = 1.0
    @State private var start = 0.0
    @State private var end = 1.0
    @State private var exporting = false
    @State private var progress = 0.0
    @State private var error: String?
    @State private var currentExport: AVAssetExportSession?

    var body: some View {
        NavigationStack {
            Form {
                Section(L("Vidéo source")) {
                    Text(track.title).font(.headline)
                    Text(L("Le son sera enregistré en M4A (AAC, audio MP4), à côté de la vidéo."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(L("Extrait")) {
                    Toggle(L("Couper un extrait"), isOn: $trim)
                    if trim {
                        Text(L("Début : {time}", ["time": Fmt.clock(start)]))
                        Slider(value: $start, in: 0...max(0.1, duration - 0.1))
                            .onChange(of: start) { value in if end <= value { end = min(duration, value + 0.1) } }
                        Text(L("Fin : {time}", ["time": Fmt.clock(end)]))
                        Slider(value: $end, in: min(duration, start + 0.1)...max(duration, start + 0.1))
                    }
                    if exporting {
                        ProgressView(value: progress)
                        Button(L("Annuler"), role: .destructive) { currentExport?.cancelExport() }
                    } else {
                        Button { convert() } label: { Label(L("Convertir en audio"), systemImage: "waveform") }
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                }
            }
            .navigationTitle(L("Vidéo vers audio"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button(exporting ? L("Annuler") : L("Fermer")) {
                    if exporting { currentExport?.cancelExport() } else { dismiss() }
                }
            } }
            .interactiveDismissDisabled(exporting)
        }
        .onAppear {
            duration = max(MediaLibrary.shared.duration(track) ?? 1, 1)
            end = duration
        }
    }

    private func convert() {
        let source = track.fileURL
        let base = source.deletingLastPathComponent().appendingPathComponent(source.deletingPathExtension().lastPathComponent + " (audio)")
        var target = base.appendingPathExtension("m4a")
        var suffix = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = URL(fileURLWithPath: base.path + " \(suffix).m4a")
            suffix += 1
        }
        exporting = true
        progress = 0
        error = nil
        MediaCompressor.extractAudio(source: source, target: target, start: trim ? start : 0, end: trim ? end : nil,
                                     progress: { progress = $0 }, exportSession: { currentExport = $0 }) { result in
            exporting = false
            currentExport = nil
            switch result {
            case .success:
                model.rescan(force: true) {
                    model.show(L("Audio créé : {name}", ["name": target.lastPathComponent]), .ok)
                    dismiss()
                }
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }
}

private func photoAssetName(_ asset: PHAsset) -> String {
    PHAssetResource.assetResources(for: asset).first?.originalFilename ?? L("Vidéo")
}

private func photoAssetSize(_ asset: PHAsset) -> Double {
    let resource = PHAssetResource.assetResources(for: asset).first { $0.type == .video || $0.type == .fullSizeVideo }
    return (resource?.value(forKey: "fileSize") as? NSNumber)?.doubleValue ?? 0
}

