import AVKit
import SwiftUI
import UniformTypeIdentifiers

private enum PlayerPanel: String, Identifiable {
    case subtitles, options, episodes, translation, speed, ai, dubbing
    case watermark, chapters, clip, marks, search
    var id: String { rawValue }
}

/// Lecteur vidéo plein écran : portrait / paysage, sous-titres, vitesse,
/// pistes audio, gestes (double-toucher pour avancer, glisser pour la
/// luminosité et le volume, pincer pour remplir l'écran), verrou.
struct VideoPlayerView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var video: VideoPlayerModel
    @ObservedObject private var library = MediaLibrary.shared
    let session: VideoSession

    @AppStorage("subtitleSize") private var subtitleSize = 2
    @AppStorage("subtitleBackground") private var subtitleBackground = true
    @AppStorage("videoSpeechLanguage") private var videoSpeechLanguage = "fr-FR"
    @AppStorage("subtitleTargetLanguage") private var subtitleTargetLanguage = "fr"
    @AppStorage("autoLandscape") private var autoLandscape = true
    @AppStorage("autoSubtitles") private var autoSubtitles = true
    @AppStorage("autoNextVideo") private var autoNextVideo = true
    @AppStorage("videoNightLevel") private var nightLevel: Double = 0
    @AppStorage("subtitlesOnline") private var subtitlesOnline = false
    @AppStorage("subtitleSounds") private var subtitleSounds = true

    @State private var controlsVisible = true
    @State private var hideWork: DispatchWorkItem?
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var touchLocked = false
    @State private var rotationLocked = false
    @Environment(\.scenePhase) private var scenePhase
    /// Orientation affichée avant de quitter l'app, pour la retrouver au retour.
    @State private var orientationBefore: UIInterfaceOrientationMask?
    @State private var seekFlash: (forward: Bool, amount: Int)?
    @State private var seekFlashWork: DispatchWorkItem?
    @State private var hud: (icon: String, value: Double, left: Bool)?
    @State private var scrubStart: Double = 0
    @State private var scrubPreview: Double?
    @StateObject private var preview = FramePreview()
    @ObservedObject private var scenes = SceneScan.shared
    @ObservedObject private var marks = Bookmarks.shared
    @State private var searchText = ""
    @State private var newMarkName = ""
    @State private var snapshotImage: UIImage?
    @State private var dragStart: CGFloat = 0
    @State private var dragKind = 0
    @State private var pinchHandled = false
    /// Agrandissement de l'image (1 = normal) et déplacement quand elle est agrandie.
    @State private var zoom: CGFloat = 1
    /// Début de l'intro en cours de repérage (−1 : rien de commencé).
    @State private var introStart: Double = -1
    @State private var zoomStart: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panStart: CGSize = .zero
    @State private var importingSubtitle = false
    @State private var noticeText: String?
    @State private var subtitleGenerationError: String?
    @State private var generatingSubtitles = false
    @State private var detectingLanguage = false
    @State private var playerPanel: PlayerPanel?
    @State private var confirmRepair = false
    @State private var sleepChoice = 0

    private static let speeds: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5]

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                VideoSurface(video: video, fill: video.fill)
                    .scaleEffect(zoom)
                    .offset(pan)
                    .ignoresSafeArea()
                    .animation(.easeOut(duration: 0.15), value: zoom)
                // Mode nuit : assombrit l'image au-delà du minimum de l'iPhone.
                if nightLevel > 0.01 {
                    Color.black
                        .opacity(min(0.85, nightLevel))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                HiddenVolumeView()
                    .frame(width: 2, height: 2)
                    .allowsHitTesting(false)

                gestureLayer(size: geometry.size)

                subtitleLayer(landscape: landscape, size: geometry.size)

                if video.isBuffering && !scrubbing {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(1.4)
                        .allowsHitTesting(false)
                }

                if let flash = seekFlash {
                    seekBubble(flash.forward, flash.amount)
                        .frame(maxWidth: .infinity, alignment: flash.forward ? .trailing : .leading)
                        .padding(.horizontal, landscape ? 90 : 40)
                        .allowsHitTesting(false)
                }

                if let hud = hud {
                    hudView(hud.icon, hud.value)
                        .frame(maxWidth: .infinity, alignment: hud.left ? .leading : .trailing)
                        .padding(.horizontal, landscape ? 70 : 28)
                        .allowsHitTesting(false)
                }

                if let target = scrubPreview {
                    scrubBubble(target)
                        .allowsHitTesting(false)
                }

                if video.boosted {
                    VStack {
                        Label(L("Vitesse ×2"), systemImage: "forward.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.black.opacity(0.65)))
                            .padding(.top, landscape ? 24 : 70)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // « Passer l'intro » : apparaît pendant le générique mémorisé pour la série.
                if let range = introRange, video.currentTime >= range.start, video.currentTime < range.end - 1 {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button {
                                video.seek(to: range.end)
                            } label: {
                                Text(L("Passer l'intro"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 11)
                                    .background(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(Color.black.opacity(0.72))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                    .stroke(Color.white.opacity(0.6), lineWidth: 1)
                                            )
                                    )
                            }
                            .padding(.trailing, landscape ? 40 : 22)
                            .padding(.bottom, landscape ? 90 : 130)
                        }
                    }
                }

                if showNextCard {
                    nextEpisodeCard(landscape: landscape)
                }

                if touchLocked {
                    lockedOverlay
                } else if controlsVisible {
                    controls(landscape: landscape)
                        .transition(.opacity)
                }

                if let text = noticeText {
                    VStack {
                        Text(text)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.black.opacity(0.7)))
                            .padding(.top, landscape ? 60 : 110)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
        }
        .statusBarHidden(!controlsVisible || touchLocked)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onAppear(perform: start)
        .onChange(of: video.current?.id) { _ in prepareScan() }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                // Au retour (Centre de contrôle, autre app, sélecteur), l'écran peut être
                // revenu en portrait : on remet la vidéo comme elle était.
                Orientation.allow(.allButUpsideDown)
                if let before = orientationBefore {
                    orientationBefore = nil
                    let wasLandscape = before == .landscapeLeft || before == .landscapeRight
                    if wasLandscape != Orientation.isLandscape {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            Orientation.rotate(to: before)
                        }
                    }
                }
            default:
                if orientationBefore == nil { orientationBefore = Orientation.current }
            }
        }
        .onChange(of: session.id) { _ in start() }
        .onDisappear(perform: finish)
        .onChange(of: video.notice) { text in
            guard let text = text else { return }
            showNotice(text)
            video.notice = nil
        }
        .onChange(of: video.isPlaying) { playing in
            if playing { scheduleHide() } else { showControls(autoHide: false) }
        }
        .onChange(of: playerPanel) { panel in
            if panel == nil {
                scheduleHide()
            } else {
                hideWork?.cancel()
                controlsVisible = true
            }
        }
        .onChange(of: video.index) { _ in
            autoRotate()
        }
        .onChange(of: library.metas[video.current?.path ?? ""]) { _ in
            autoRotate()
        }
        .sheet(item: $playerPanel) { panel in
            Group {
                switch panel {
                case .subtitles: subtitleOptionsSheet
                case .ai: aiPanel
                case .dubbing: DubbingView().environmentObject(video)
                case .options: moreOptionsPanel
                case .episodes: episodeListPanel
                case .speed: speedOptionsPanel
                case .translation:
                    if #available(iOS 18.0, *), let subtitle = video.selectedExternal {
                        SubtitleTranslationView(sourceURL: subtitle, initialSourceLanguage: subtitleSpeechLanguageCode,
                                                initialTargetLanguage: subtitleTargetLanguage == "none" ? "fr" : subtitleTargetLanguage) { translated in
                            let target = translated.deletingPathExtension().pathExtension
                            video.importSubtitle(translated, tag: (target.isEmpty ? "fr" : target) + ".ia")
                            try? FileManager.default.removeItem(at: translated)
                            playerPanel = nil
                            showNotice(L("Sous-titres traduits et ajoutés au lecteur."))
                        }
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "translate").font(.system(size: 34)).foregroundStyle(Color.brand)
                            Text(L("iOS 18 requis")).font(.headline)
                            Text(L("La traduction locale des sous-titres nécessite iOS 18 ou une version ultérieure."))
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button(L("Fermer")) { playerPanel = nil }
                                .buttonStyle(.borderedProminent)
                        }.padding()
                    }
                case .watermark:
                    if let track = video.current { WatermarkView(track: track).environmentObject(model) }
                case .chapters:
                    chaptersPage
                case .marks:
                    marksPage
                case .search:
                    searchPage
                case .clip:
                    if let track = video.current {
                        ClipView(track: track, start: video.currentTime)
                            .environmentObject(model)
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .fileImporter(isPresented: $importingSubtitle, allowedContentTypes: subtitleTypes,
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                video.importSubtitle(url)
            }
        }
        // Les panneaux du lecteur restent ouverts pendant les gestes et le
        // défilement; fermeture uniquement via leur bouton dédié ou une action.
        .interactiveDismissDisabled(playerPanel != nil)
        .alert(L("Sous-titres"), isPresented: Binding(
            get: { subtitleGenerationError != nil },
            set: { if !$0 { subtitleGenerationError = nil } }
        )) {
            Button(L("Fermer"), role: .cancel) { subtitleGenerationError = nil }
        } message: {
            Text(subtitleGenerationError ?? "")
        }
    }

    private var subtitleTypes: [UTType] {
        var types: [UTType] = []
        if let srt = UTType(filenameExtension: "srt") { types.append(srt) }
        if let vtt = UTType(filenameExtension: "vtt") { types.append(vtt) }
        if let ass = UTType(filenameExtension: "ass") { types.append(ass) }
        if let ssa = UTType(filenameExtension: "ssa") { types.append(ssa) }
        types.append(.plainText)
        types.append(.data)
        return types
    }

    // MARK: - Ouverture / fermeture

    private func start() {
        Orientation.allow(.allButUpsideDown)
        // Retour depuis l'Image dans l'image : même file déjà en cours, on ne relance pas.
        let sameContent = video.current != nil
            && video.items.map { $0.id } == session.items.map { $0.id }
            && video.index == session.start
        if !sameContent {
            video.open(session.items, start: session.start)
        }
        autoRotate()
        scheduleHide()
        prepareScan()
    }

    /// Garde l'image agrandie dans l'écran : on ne peut pas la pousser hors du cadre.
    private func clampPan() {
        guard zoom > 1.01 else {
            pan = .zero
            return
        }
        let size = UIScreen.main.bounds.size
        let maxX = size.width * (zoom - 1) / 2
        let maxY = size.height * (zoom - 1) / 2
        pan = CGSize(width: min(maxX, max(-maxX, pan.width)),
                     height: min(maxY, max(-maxY, pan.height)))
    }

    /// Le nom de la série de la vidéo en cours, s'il y en a une.
    private var seriesName: String? {
        guard let track = video.current else { return nil }
        return SeriesStore.shared.seriesName(forFileNamed: track.fileURL.deletingPathExtension().lastPathComponent)
    }

    /// Le générique mémorisé pour cette série.
    private var introRange: (start: Double, end: Double)? {
        guard let name = seriesName else { return nil }
        return SeriesStore.shared.intro(for: name)
    }

    /// Prépare l'aperçu d'images et récupère les chapitres déjà trouvés pour cette vidéo.
    /// Séries déjà analysées pendant cette session (on ne recommence pas à chaque épisode).
    private static var introTried: Set<String> = []

    /// « Passer l'intro » automatique : à l'ouverture d'un épisode, si la série n'a pas encore
    /// de générique mémorisé, Cinevo compare le son de cet épisode et d'un épisode voisin
    /// pour trouver le générique commun, en arrière-plan.
    private func autoFindIntro() {
        guard let name = seriesName, SeriesStore.shared.intro(for: name) == nil,
              !Self.introTried.contains(name), let track = video.current else { return }
        let sameSeries = video.items.filter {
            $0.id != track.id
                && SeriesStore.shared.seriesName(forFileNamed: $0.fileURL.deletingPathExtension().lastPathComponent) == name
        }
        guard !sameSeries.isEmpty else { return }
        Self.introTried.insert(name)
        let first = track.fileURL
        let others = Array(sameSeries.prefix(3)).map(\.fileURL)
        DispatchQueue.global(qos: .utility).async {
            for other in others {
                if let found = IntroFinder.common(between: first, and: other) {
                    DispatchQueue.main.async {
                        guard SeriesStore.shared.intro(for: name) == nil else { return }
                        SeriesStore.shared.setIntro(series: name, start: found.start, end: found.end)
                        showNotice(L("Générique repéré : « Passer l'intro » est prêt pour toute la série."))
                    }
                    return
                }
            }
        }
    }

    private func prepareScan() {
        autoFindIntro()
        zoom = 1
        zoomStart = 1
        pan = .zero
        guard let url = video.current?.fileURL else { return }
        preview.prepare(url)
        scenes.load(url)
    }

    private func finish() {
        // L'Image dans l'image vient de démarrer : l'écran se referme pour laisser
        // voir le reste de l'app, mais la lecture continue dans la mini-fenêtre.
        if !video.pipActive {
            video.close()
        }
        rotationLocked = false
        Orientation.allow(.portrait)
        Orientation.rotate(to: .portrait)
    }

    private func close() {
        video.close()
        model.videoSession = nil
    }

    /// Vidéo horizontale : passe en paysage (réglable).
    private func autoRotate() {
        guard autoLandscape, !rotationLocked, let track = video.current,
              let meta = library.meta(track), meta.width != nil else { return }
        if meta.isLandscape && !Orientation.isLandscape {
            Orientation.rotate(to: .landscapeRight)
        } else if !meta.isLandscape && Orientation.isLandscape {
            Orientation.rotate(to: .portrait)
        }
    }

    private func toggleRotation() {
        rotationLocked = false
        if Orientation.isLandscape {
            Orientation.allow(.allButUpsideDown)
            Orientation.rotate(to: .portrait)
        } else {
            Orientation.allow(.allButUpsideDown)
            Orientation.rotate(to: .landscapeRight)
        }
        scheduleHide()
    }

    private func toggleRotationLock() {
        rotationLocked.toggle()
        if rotationLocked {
            Orientation.lockCurrent()
            showNotice(L("Rotation verrouillée"))
        } else {
            Orientation.allow(.allButUpsideDown)
            showNotice(L("Rotation automatique"))
        }
        scheduleHide()
    }

    // MARK: - Affichage des commandes

    private func showControls(autoHide: Bool = true) {
        withAnimation(.easeOut(duration: 0.2)) { controlsVisible = true }
        if autoHide { scheduleHide() } else { hideWork?.cancel() }
    }

    private func scheduleHide() {
        hideWork?.cancel()
        guard playerPanel == nil else { return }
        let work = DispatchWorkItem {
            if video.isPlaying && !scrubbing && playerPanel == nil {
                withAnimation(.easeOut(duration: 0.3)) { controlsVisible = false }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    /// Écoute un extrait pour trouver la langue parlée, puis règle le choix tout seul.
    private func detectSpokenLanguage() {
        guard let track = video.current, !detectingLanguage else { return }
        detectingLanguage = true
        showNotice(L("Écoute d'un extrait pour trouver la langue…"))
        let candidates = ["fr-FR", "en-US", "es-ES", "de-DE", "pt-BR", "it-IT", "ru-RU", "ar-SA", "zh-CN"]
        AISubtitleGenerator.detectLanguage(in: track.fileURL, candidates: candidates) { found in
            detectingLanguage = false
            if let found = found {
                videoSpeechLanguage = found
                showNotice(L("Langue trouvée : {language}", ["language": speechLanguageName]))
            } else {
                showNotice(L("Langue non reconnue. Choisissez-la à la main."))
            }
        }
    }

    private func generateSubtitles() {
        guard let track = video.current else { return }
        generatingSubtitles = true
        showControls(autoHide: false)
        showNotice(L("Analyse du son, puis transcription sur cet iPhone…"))
        AISubtitleGenerator.generate(from: track.fileURL, localeIdentifier: videoSpeechLanguage, progress: { index, count in
            if index < 0 {
                noticeText = L("Sous-titres : ajout des sons de la scène…")
                return
            }
            // Pourcentage plutôt que « 12/190 » : plus parlant sur un film de deux heures.
            let percent = Int(Double(index + 1) / Double(max(count, 1)) * 100)
            noticeText = L("Sous-titres : {percent} % du film", ["percent": "\(percent)"])
        }) { result in
            generatingSubtitles = false
            switch result {
            case .success(let url):
                video.importSubtitle(url, tag: subtitleSpeechLanguageCode + ".ia")
                showNotice(L("Sous-titres IA ajoutés à cette vidéo."))
                if #available(iOS 18.0, *), subtitleTargetLanguage != "none",
                   subtitleSpeechLanguageCode != subtitleTargetLanguage {
                    playerPanel = .translation
                }
            case .failure(let error):
                playerPanel = nil
                subtitleGenerationError = error.localizedDescription
            }
            scheduleHide()
        }
    }

    private func showNotice(_ text: String) {
        withAnimation { noticeText = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if noticeText == text {
                withAnimation { noticeText = nil }
            }
        }
    }

    // MARK: - Gestes

    private func gestureLayer(size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { location in
                guard !touchLocked else { return }
                let forward = location.x > size.width / 2
                video.skip(by: forward ? 10 : -10)
                flashSeek(forward)
            }
            .onTapGesture { _ in
                if touchLocked {
                    showControls()
                    return
                }
                if controlsVisible {
                    withAnimation(.easeOut(duration: 0.2)) { controlsVisible = false }
                } else {
                    showControls()
                }
            }
            // Appui long : vitesse ×2 tant que le doigt reste posé (comme YouTube).
            .onLongPressGesture(minimumDuration: 0.45, maximumDistance: 12, perform: {
                guard !touchLocked, video.isPlaying else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                video.setBoost(true)
            }, onPressingChanged: { pressing in
                if !pressing { video.setBoost(false) }
            })
            .gesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { value in
                        guard !touchLocked else { return }
                        // Image agrandie : le glissement la déplace au lieu de changer le son ou l'avance.
                        if zoom > 1.01 {
                            if dragKind != 4 {
                                dragKind = 4
                                panStart = pan
                            }
                            pan = CGSize(width: panStart.width + value.translation.width,
                                         height: panStart.height + value.translation.height)
                            return
                        }
                        if dragKind == 0 {
                            let vertical = abs(value.translation.height) > abs(value.translation.width)
                            guard vertical else {
                                // Glisser à l'horizontale : avancer ou reculer dans la vidéo.
                                dragKind = 3
                                scrubStart = video.currentTime
                                showControls(autoHide: false)
                                return
                            }
                            if value.startLocation.x < size.width / 2 {
                                dragKind = 1
                                dragStart = DeviceControls.brightness
                            } else {
                                dragKind = 2
                                dragStart = CGFloat(DeviceControls.volume)
                            }
                        }
                        if dragKind == 3 {
                            let span = min(max(video.duration, 1), 180)
                            let offset = Double(value.translation.width / max(size.width, 1)) * span
                            let target = min(max(0, scrubStart + offset), max(video.duration, 0))
                            scrubPreview = target
                            preview.request(target)
                            return
                        }
                        let delta = -value.translation.height / max(220, size.height * 0.6)
                        let level = min(1, max(0, dragStart + delta))
                        if dragKind == 1 {
                            DeviceControls.brightness = level
                            hud = ("sun.max.fill", Double(level), true)
                        } else if dragKind == 2 {
                            DeviceControls.volume = Float(level)
                            hud = (level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", Double(level), false)
                        }
                    }
                    .onEnded { _ in
                        if dragKind == 4 {
                            clampPan()
                            dragKind = 0
                            return
                        }
                        if dragKind == 2 { DeviceControls.endVolumeGesture() }
                        if dragKind == 3, let target = scrubPreview {
                            video.seek(to: target)
                            preview.clear()
                            scheduleHide()
                        }
                        scrubPreview = nil
                        dragKind = 0
                        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { hud = nil }
                    }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { scale in
                        guard !touchLocked else { return }
                        // Écarter les doigts agrandit l'image ; les rapprocher sous 1 revient au normal.
                        let wanted = min(4, max(1, zoomStart * scale))
                        if zoom == 1 && zoomStart == 1 && scale < 0.87 && video.fill {
                            if !pinchHandled {
                                pinchHandled = true
                                withAnimation { video.fill = false }
                                showNotice(L("Image entière"))
                            }
                            return
                        }
                        zoom = wanted
                        if wanted <= 1.01 { pan = .zero }
                    }
                    .onEnded { _ in
                        pinchHandled = false
                        zoomStart = zoom
                        if zoom <= 1.01 {
                            zoom = 1
                            zoomStart = 1
                            pan = .zero
                        } else {
                            showNotice(L("Agrandissement ×{value}", ["value": String(format: "%.1f", Double(zoom))]))
                        }
                        clampPan()
                    }
            )
    }

    private func flashSeek(_ forward: Bool) {
        let amount = (seekFlash?.forward == forward ? (seekFlash?.amount ?? 0) : 0) + 10
        withAnimation(.easeOut(duration: 0.15)) { seekFlash = (forward, amount) }
        seekFlashWork?.cancel()
        let work = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.3)) { seekFlash = nil }
        }
        seekFlashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private func seekBubble(_ forward: Bool, _ amount: Int) -> some View {
        VStack(spacing: 6) {
            Image(systemName: forward ? "goforward" : "gobackward")
                .font(.system(size: 30, weight: .semibold))
            Text(forward ? "+\(amount) s" : "−\(amount) s")
                .font(.system(size: 14, weight: .bold))
        }
        .foregroundColor(.white)
        .frame(width: 110, height: 110)
        .background(Circle().fill(Color.white.opacity(0.18)))
    }

    /// Barre verticale : luminosité à gauche, volume à droite.
    private func hudView(_ icon: String, _ value: Double) -> some View {
        VStack(spacing: 10) {
            Text("\(Int(value * 100))")
                .font(.system(size: 13, weight: .bold).monospacedDigit())
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.white.opacity(0.25))
                Capsule().fill(Color.white)
                    .frame(height: max(6, 150 * CGFloat(value)))
            }
            .frame(width: 8, height: 150)
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
        }
        .foregroundColor(.white)
        .padding(.vertical, 14)
        .frame(width: 52)
        .background(Capsule().fill(Color.black.opacity(0.6)))
    }

    /// Petits traits sur la barre : le début de chaque chapitre.
    private var chapterMarks: some View {
        GeometryReader { proxy in
            let total = max(video.duration, 1)
            ZStack(alignment: .leading) {
                ForEach(scenes.chapters.dropFirst()) { chapter in
                    Capsule()
                        .fill(Color.white.opacity(0.85))
                        .frame(width: 2, height: 10)
                        .offset(x: proxy.size.width * CGFloat(min(1, chapter.start / total)))
                }
            }
            .frame(height: proxy.size.height, alignment: .center)
        }
        .allowsHitTesting(false)
    }

    /// Les chapitres trouvés dans la vidéo, pour sauter d'une scène à l'autre.
    private var chaptersPage: some View {
        let url = video.current?.fileURL
        return NavigationStack {
            List {
                Section {
                    if scenes.scanning {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: scenes.progress)
                            HStack {
                                Text(L("Repérage des scènes… {percent} %", ["percent": "\(Int(scenes.progress * 100))"]))
                                    .font(.footnote).foregroundStyle(.secondary)
                                Spacer()
                                Button(L("Arrêter")) { scenes.cancel() }
                                    .font(.footnote.weight(.semibold))
                            }
                        }
                    } else if scenes.chapters.isEmpty {
                        Button {
                            if let url = url { scenes.scan(url, duration: video.duration) }
                        } label: {
                            Label(L("Trouver les chapitres"), systemImage: "wand.and.stars")
                        }
                        .disabled(url == nil || video.duration <= 60)
                    } else {
                        Button {
                            if let url = url {
                                scenes.forget(url)
                                scenes.scan(url, duration: video.duration)
                            }
                        } label: {
                            Label(L("Refaire la recherche"), systemImage: "arrow.clockwise")
                        }
                    }
                }
                if !scenes.chapters.isEmpty {
                    Section(L("Chapitres")) {
                        ForEach(Array(scenes.chapters.enumerated()), id: \.element.id) { offset, chapter in
                            Button {
                                video.seek(to: chapter.start)
                                playerPanel = nil
                            } label: {
                                HStack(alignment: .firstTextBaseline) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(L("Scène {n}", ["n": "\(offset + 1)"]))
                                            .fontWeight(.semibold)
                                        // Première réplique de la scène : un titre qui dit
                                        // vraiment de quoi il s'agit, au lieu d'un numéro.
                                        if let line = firstLine(after: chapter.start) {
                                            Text(line)
                                                .font(.system(size: 13))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                    }
                                    Spacer()
                                    Text(Fmt.clock(chapter.start))
                                        .font(.system(size: 14).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(L("Chapitres"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fermer")) { playerPanel = nil } } }
        }
    }

    /// La première réplique prononcée après cet instant, pour nommer un chapitre.
    private func firstLine(after time: Double) -> String? {
        guard let cue = video.currentCues.first(where: { $0.start >= time - 0.5 && $0.start < time + 45 }) else { return nil }
        let text = cue.text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-– "))
        return text.isEmpty ? nil : text
    }

    /// Marque-pages : poser un repère et y revenir.
    private var marksPage: some View {
        let path = video.current?.path ?? ""
        let list = marks.marks(for: path)
        return NavigationStack {
            List {
                Section {
                    HStack {
                        TextField(L("Nom du repère (facultatif)"), text: $newMarkName)
                        Button {
                            let name = newMarkName.trimmingCharacters(in: .whitespaces)
                            marks.add(VideoMark(time: video.currentTime,
                                                name: name.isEmpty ? Fmt.clock(video.currentTime) : name),
                                      for: path)
                            newMarkName = ""
                        } label: {
                            Label(L("Poser"), systemImage: "bookmark.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(path.isEmpty)
                    }
                }
                if list.isEmpty {
                    Text(L("Aucun repère dans cette vidéo."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Section(L("Repères")) {
                        ForEach(list) { mark in
                            Button {
                                video.seek(to: mark.time)
                                playerPanel = nil
                            } label: {
                                HStack {
                                    Image(systemName: "bookmark.fill").foregroundStyle(Color.brand)
                                    Text(mark.name).lineLimit(1)
                                    Spacer()
                                    Text(Fmt.clock(mark.time))
                                        .font(.system(size: 14).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    marks.remove(mark, for: path)
                                } label: { Label(L("Supprimer"), systemImage: "trash") }
                            }
                        }
                    }
                }
            }
            .navigationTitle(L("Marque-pages"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fermer")) { playerPanel = nil } } }
        }
    }

    /// Chercher une phrase dans les sous-titres et sauter à l'endroit où elle est dite.
    private var searchPage: some View {
        let needle = searchText.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let found = needle.count < 2 ? [] : video.currentCues.filter { cue in
            cue.text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).contains(needle)
        }
        return NavigationStack {
            List {
                Section {
                    TextField(L("Une phrase ou quelques mots…"), text: $searchText)
                        .autocorrectionDisabled(true)
                }
                if !found.isEmpty {
                    Section(L("{count} passage(s) trouvé(s)", ["count": "\(found.count)"])) {
                        ForEach(Array(found.prefix(100).enumerated()), id: \.offset) { _, cue in
                            Button {
                                video.seek(to: max(0, cue.start - 0.3))
                                playerPanel = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(cue.text)
                                        .font(.system(size: 14))
                                        .lineLimit(3)
                                    Text(Fmt.clock(cue.start))
                                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(Color.brand)
                                }
                            }
                        }
                    }
                } else if needle.count >= 2 && !video.currentCues.isEmpty {
                    Text(L("Rien trouvé."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(L("Chercher une phrase"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fermer")) { playerPanel = nil } } }
        }
    }

    private func scrubBubble(_ target: Double) -> some View {
        let delta = target - scrubStart
        return VStack(spacing: 4) {
            if let image = preview.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 190, maxHeight: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.35), lineWidth: 1))
                    .padding(.bottom, 2)
            }
            Text(Fmt.clock(target))
                .font(.system(size: 30, weight: .bold).monospacedDigit())
            Text((delta >= 0 ? "+" : "−") + Fmt.clock(abs(delta)))
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundColor(.white.opacity(0.75))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.65)))
    }

    // MARK: - Épisode suivant

    private var showNextCard: Bool {
        !touchLocked && video.nextCountdown != nil
    }

    private func nextEpisodeCard(landscape: Bool) -> some View {
        let remaining = video.nextCountdown ?? 0
        let next = video.items.indices.contains(video.index + 1) ? video.items[video.index + 1] : nil
        return VStack {
            Spacer()
            HStack {
                Spacer()
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("Épisode suivant dans {n} s", ["n": "\(remaining)"]))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.75))
                        .contentTransition(.numericText())
                        .animation(.easeInOut(duration: 0.25), value: remaining)
                    if let next = next {
                        Text(next.title)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                    }
                    HStack(spacing: 10) {
                        Button {
                            video.next()
                        } label: {
                            Label(L("Lire"), systemImage: "play.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(Color.white))
                        }
                        Button {
                            video.cancelAutoNext = true
                        } label: {
                            Text(L("Annuler"))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(Color.white.opacity(0.18)))
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: 300, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.75)))
            }
            .padding(.horizontal, landscape ? 60 : 16)
            .padding(.bottom, landscape ? 90 : 140)
        }
        .transition(.opacity)
    }

    // MARK: - Sous-titres

    private var subtitleFont: CGFloat {
        switch subtitleSize {
        case 0: return 11
        case 1: return 13
        case 3: return 19
        case 4: return 24
        default: return 15
        }
    }

    /// Couleur de la deuxième langue : jaune doux, pour la distinguer d'un coup d'œil.
    private static let secondLanguageColor = Color(red: 1.0, green: 0.86, blue: 0.45)

    private func subtitleBlock(landscape: Bool) -> some View {
        let main = landscape ? subtitleFont + 2 : subtitleFont
        return VStack(spacing: 5) {
            if let text = video.subtitleText {
                subtitleLine(text, size: main, weight: .semibold, color: .white, italic: false)
            }
            if let other = video.secondSubtitleText {
                subtitleLine(other, size: max(10, main * 0.86), weight: .medium,
                             color: Self.secondLanguageColor, italic: true)
            }
        }
        .padding(.horizontal, landscape ? 60 : 16)
    }

    private func subtitleLine(_ text: String, size: CGFloat, weight: Font.Weight, color: Color, italic: Bool) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight))
            .italic(italic)
            .foregroundColor(color)
            .multilineTextAlignment(.center)
            .lineSpacing(1)
            .shadow(color: .black.opacity(0.9), radius: 2, x: 0, y: 1)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.black.opacity(subtitleBackground ? 0.55 : 0))
            )
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Bas de l'image dans l'écran (mode « Ajuster »), ou nil si on ne le connaît pas.
    private func pictureBottom(in size: CGSize) -> CGFloat? {
        guard video.videoAspect > 0, !video.fill, zoom <= 1.01, size.width > 0 else { return nil }
        let height = min(size.height, size.width / video.videoAspect)
        return (size.height + height) / 2
    }

    @ViewBuilder
    private func subtitleLayer(landscape: Bool, size: CGSize) -> some View {
        let hasText = video.subtitleText != nil || video.secondSubtitleText != nil
        // Portrait avec une bande noire sous l'image : les sous-titres se posent juste sous
        // l'image, à une place fixe, au lieu de flotter tout en bas de l'écran.
        if !landscape, let bottom = pictureBottom(in: size), size.height - bottom > 110 {
            VStack(spacing: 0) {
                if hasText { subtitleBlock(landscape: false) }
                Spacer(minLength: 0)
            }
            .padding(.top, bottom + 10)
            .allowsHitTesting(false)
        } else {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if hasText { subtitleBlock(landscape: landscape) }
            }
            .padding(.bottom, controlsVisible && !touchLocked ? (landscape ? 96 : 150) : (landscape ? 26 : 60))
            .animation(.easeOut(duration: 0.2), value: controlsVisible)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Commandes

    private var lockedOverlay: some View {
        VStack {
            Spacer()
            if controlsVisible {
                Button {
                    touchLocked = false
                    showControls()
                } label: {
                    Label(L("Déverrouiller l'écran"), systemImage: "lock.open.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(Color.white.opacity(0.22)))
                }
                .padding(.bottom, 50)
            }
        }
    }

    private func controls(landscape: Bool) -> some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [Color.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 140)
                Spacer()
                LinearGradient(colors: [.clear, Color.black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 200)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                Spacer()
                centerButtons(landscape: landscape)
                Spacer()
                bottomBar
            }
            .padding(.horizontal, landscape ? 24 : 12)
            .padding(.vertical, landscape ? 8 : 4)
        }
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .bold))
                    .frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(video.current.map { library.title($0) } ?? "")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                if video.items.count > 1 {
                    Text(L("{index} sur {count}", ["index": "\(video.index + 1)", "count": "\(video.items.count)"]))
                        .font(.system(size: 12))
                        .opacity(0.7)
                }
            }
            Spacer(minLength: 4)
            AirPlayButton(tint: .white, video: true)
                .frame(width: 36, height: 40)
            if video.pipPossible {
                Button {
                    video.togglePictureInPicture()
                } label: {
                    Image(systemName: video.pipActive ? "pip.exit" : "pip.enter")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 38, height: 40)
                }
            }
            if video.items.count > 1 {
                Button {
                    hideWork?.cancel()
                    playerPanel = .episodes
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 42, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Épisodes"))
            }
            aiMenu
            subtitleMenu
            moreMenu
        }
        .foregroundColor(.white)
    }

    /// Doublage : écouter la vidéo en français (transcription, traduction puis voix de synthèse).
    private var aiMenu: some View {
        Button {
            hideWork?.cancel()
            playerPanel = .dubbing
            controlsVisible = true
        } label: {
            Image(systemName: generatingSubtitles ? "hourglass" : (video.dubber.isActive ? "person.wave.2.fill" : "person.wave.2"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(video.dubber.isActive ? Color.brand : .white)
                .frame(width: 42, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("Doublage"))
    }

    private var subtitleMenu: some View {
        Button {
            hideWork?.cancel()
            playerPanel = .subtitles
            controlsVisible = true
        } label: {
            Image(systemName: video.hasSubtitles ? "captions.bubble.fill" : "captions.bubble")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 42, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("Sous-titres"))
    }

    private var currentSubtitleName: String {
        if let url = video.selectedExternal { return SubtitleParser.displayName(url) }
        if let option = video.selectedEmbedded { return VideoPlayerModel.optionName(option) }
        return L("Désactivés")
    }

    private func checkRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.brand) }
            }
            .contentShape(Rectangle())
            .frame(minHeight: 36)
        }
        .buttonStyle(.plain)
    }

    private var subtitleOptionsSheet: some View {
        NavigationStack {
            Form {
                Section(L("Sous-titres")) {
                    checkRow(L("Désactivés"), selected: video.selectedExternal == nil && video.selectedEmbedded == nil) {
                        video.subtitlesOff()
                    }
                    if video.externalSubtitles.isEmpty && video.embeddedSubtitles.isEmpty {
                        Text(L("Aucun sous-titre détecté dans cette vidéo."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(video.externalSubtitles, id: \.self) { url in
                        checkRow(SubtitleParser.displayName(url), selected: video.selectedExternal == url) {
                            video.selectExternal(url)
                        }
                    }
                    ForEach(video.embeddedSubtitles, id: \.self) { option in
                        checkRow(VideoPlayerModel.optionName(option), selected: video.selectedEmbedded == option) {
                            video.selectEmbedded(option)
                        }
                    }
                    Button {
                        playerPanel = nil
                        importingSubtitle = true
                    } label: { Label(L("Charger un fichier de sous-titres…"), systemImage: "doc.badge.plus") }
                }
                Section {
                    Toggle(L("Afficher automatiquement"), isOn: $autoSubtitles)
                }
                Section {
                    Button {
                        playerPanel = .ai
                    } label: { Label(L("Générer des sous-titres avec l'IA…"), systemImage: "sparkles") }
                    NavigationLink {
                        SubtitleLibraryView { url in
                            video.importSubtitle(url)
                        }
                    } label: { Label(L("Mes sous-titres"), systemImage: "folder") }
                }
                if video.externalSubtitles.count > 1 {
                    Section {
                        checkRow(L("Aucune"), selected: video.secondSubtitle == nil) {
                            video.selectSecondSubtitle(nil)
                        }
                        ForEach(video.externalSubtitles.filter { $0 != video.selectedExternal }, id: \.self) { url in
                            checkRow(SubtitleParser.displayName(url), selected: video.secondSubtitle == url) {
                                video.selectSecondSubtitle(url)
                            }
                        }
                    } header: {
                        Text(L("Deuxième langue (sous-titres bilingues)"))
                    }
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(L("Assombrir l'image"), systemImage: "moon.fill")
                            Spacer()
                            Text(nightLevel < 0.02 ? L("Désactivé") : L("{percent} %", ["percent": "\(Int(nightLevel * 100))"]))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $nightLevel, in: 0...0.8, step: 0.05)
                    }
                } header: {
                    Text(L("Mode nuit"))
                }
                Section(L("Apparence")) {
                    Picker(L("Taille du texte"), selection: $subtitleSize) {
                        ForEach([0, 1, 2, 3, 4], id: \.self) { size in Text(sizeName(size)).tag(size) }
                    }
                    Toggle(L("Fond sombre"), isOn: $subtitleBackground)
                    if video.selectedExternal != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(L("Décalage : {value} s", ["value": delayText(video.subtitleDelay)]))
                                Spacer()
                                Button("−0,5") { video.subtitleDelay -= 0.5 }
                                    .buttonStyle(.bordered).controlSize(.small)
                                Button("0") { video.subtitleDelay = 0 }
                                    .buttonStyle(.bordered).controlSize(.small)
                                Button("+0,5") { video.subtitleDelay += 0.5 }
                                    .buttonStyle(.bordered).controlSize(.small)
                            }
                            Slider(value: $video.subtitleDelay, in: -10...10, step: 0.1)
                            Text(L("Négatif : les sous-titres passent plus tôt. Positif : plus tard. Le réglage est gardé pour cette vidéo."))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle(L("Sous-titres"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fermer")) { playerPanel = nil } } }
        }
    }

    /// Sous-titres IA : transcrire la voix, puis (au choix) traduire, comme sur une plateforme de streaming.
    private var aiPanel: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("Langue parlée dans la vidéo"), selection: $videoSpeechLanguage) {
                        Text("Français").tag("fr-FR")
                        Text("English").tag("en-US")
                        Text("Русский").tag("ru-RU")
                        Text("Español").tag("es-ES")
                        Text("Deutsch").tag("de-DE")
                        Text("Português").tag("pt-BR")
                        Text("Italiano").tag("it-IT")
                        Text("العربية").tag("ar-SA")
                        Text("中文").tag("zh-CN")
                    }
                    Button { detectSpokenLanguage() } label: {
                        Label(detectingLanguage ? L("Écoute d'un extrait…") : L("Détecter la langue parlée"),
                              systemImage: "waveform.badge.magnifyingglass")
                    }
                    .disabled(detectingLanguage || generatingSubtitles)
                    Toggle(isOn: $subtitlesOnline) {
                        Label(L("Transcription plus précise (Internet)"), systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(generatingSubtitles)
                    Toggle(isOn: $subtitleSounds) {
                        Label(L("Décrire les sons (acclamations, rires, musique…)"), systemImage: "waveform.badge.plus")
                    }
                    .disabled(generatingSubtitles)
                    if generatingSubtitles {
                        Button(role: .destructive) {
                            AISubtitleGenerator.stop()
                            showNotice(L("Arrêt demandé : les sous-titres déjà transcrits seront gardés."))
                        } label: {
                            Label(L("Arrêter et garder ce qui est fait"), systemImage: "stop.circle")
                        }
                    }
                    Button { generateSubtitles() } label: {
                        Label(generatingSubtitles ? L("Génération des sous-titres…") : L("Générer les sous-titres"), systemImage: "waveform.and.mic")
                    }
                    .disabled(generatingSubtitles)
                    if generatingSubtitles {
                        ProgressView(L("Transcription audio en cours sur l’iPhone…"))
                            .font(.footnote)
                    }
                } header: {
                    Text(L("1. Transcrire la voix"))
                }
                Section {
                    Picker(L("Traduire en"), selection: $subtitleTargetLanguage) {
                        Text(L("Ne pas traduire")).tag("none")
                        Text("Français").tag("fr")
                        Text("English").tag("en")
                        Text("Español").tag("es")
                        Text("Русский").tag("ru")
                        Text("Deutsch").tag("de")
                        Text("Português").tag("pt")
                        Text("العربية").tag("ar")
                    }
                    if #available(iOS 18.0, *) {
                        if subtitleTargetLanguage != "none" {
                            if video.selectedExternal != nil {
                                Button {
                                    playerPanel = .translation
                                } label: {
                                    Label(L("Traduire les sous-titres affichés en {language}", ["language": subtitleTargetName]), systemImage: "translate")
                                }
                            } else {
                                Text(L("Après la transcription, Cinevo propose la traduction en {language} si la langue parlée est différente.", ["language": subtitleTargetName]))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text(L("La traduction locale des sous-titres nécessite iOS 18 ou une version ultérieure."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text(L("2. Traduire (facultatif)"))
                }
                Section {
                    Button {
                        playerPanel = .subtitles
                    } label: { Label(L("Retour aux sous-titres"), systemImage: "captions.bubble") }
                }
            }
            .navigationTitle(L("Sous-titres IA"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fermer")) { playerPanel = nil } } }
        }
    }

    private func speedList(closeOnPick: Bool) -> some View {
        List {
            Section(L("Vitesse de lecture")) {
                ForEach([0.5, 1, 1.5, 2, 2.5], id: \.self) { value in
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        video.setRate(Float(value))
                        if closeOnPick { playerPanel = nil }
                        showControls()
                    } label: {
                        HStack {
                            Text(value == 1 ? L("Normale (1×)") : speedText(Float(value)))
                            Spacer()
                            if video.rate == Float(value) { Image(systemName: "checkmark").foregroundStyle(Color.brand) }
                        }
                        .contentShape(Rectangle())
                        .frame(minHeight: 42)
                    }
                    .buttonStyle(.plain)
                }
            }
            Section(L("Réglage précis")) {
                HStack {
                    Text("0,25×").font(.caption).foregroundStyle(.secondary)
                    Slider(value: Binding(
                        get: { Double(video.rate) },
                        set: { video.setRate(Float($0)) }
                    ), in: 0.25...2.5, step: 0.05)
                    .tint(.brand)
                    .accessibilityLabel(L("Vitesse de lecture"))
                    Text("2,5×").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(L("Vitesse actuelle"))
                    Spacer()
                    Text(speedText(video.rate)).fontWeight(.semibold).foregroundStyle(Color.brand)
                }
                ForEach([0.25, 0.75, 1.25, 1.75], id: \.self) { value in
                    Button {
                        video.setRate(Float(value))
                        if closeOnPick { playerPanel = nil }
                        showControls()
                    } label: {
                        HStack {
                            Text(speedText(Float(value)))
                            Spacer()
                            if video.rate == Float(value) { Image(systemName: "checkmark").foregroundStyle(Color.brand) }
                        }
                        .contentShape(Rectangle())
                        .frame(minHeight: 42)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle(L("Vitesse"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var speedOptionsPanel: some View {
        NavigationStack {
            speedList(closeOnPick: true)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fermer")) { playerPanel = nil } } }
        }
    }

    private var episodeListPanel: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(Array(video.items.enumerated()), id: \.element.id) { index, track in
                    Button {
                        video.playEpisode(at: index)
                        playerPanel = nil
                        showControls()
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(index + 1)").foregroundStyle(.secondary).frame(width: 28, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(library.title(track)).lineLimit(2)
                                Text(track.fileURL.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if index == video.index { Image(systemName: "waveform").foregroundStyle(Color.brand) }
                        }
                    }
                    .buttonStyle(.plain)
                    .id(index)
                }
                .onAppear { proxy.scrollTo(video.index, anchor: .center) }
                .onChange(of: video.index) { index in
                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(index, anchor: .center) }
                }
            }
            .navigationTitle(L("Épisodes"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fermer")) { playerPanel = nil } } }
        }
    }

    // MARK: - Options du lecteur (menu principal et sous-menus)

    private func optionRow(_ title: String, _ icon: String, _ color: Color, value: String? = nil,
                           chevron: Bool = false) -> some View {
        HStack {
            SettingsLabel(title: title, icon: icon, color: color)
            Spacer(minLength: 8)
            if let value = value, !value.isEmpty {
                Text(value).foregroundStyle(.secondary).lineLimit(1)
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    private var sleepValue: String {
        if video.sleepAtEnd { return L("Fin de la vidéo") }
        if let end = video.sleepEnd {
            return L("{n} min", ["n": "\(max(1, Int(ceil(end.timeIntervalSinceNow / 60))))"])
        }
        return L("Désactivée")
    }

    private func sleepSelected(_ minutes: Int) -> Bool {
        if video.sleepAtEnd { return minutes == -1 }
        if video.sleepEnd == nil { return minutes == 0 }
        return minutes == sleepChoice
    }

    private func sleepTitle(_ minutes: Int) -> String {
        switch minutes {
        case 0: return L("Désactivée")
        case -1: return L("Fin de la vidéo")
        default: return L("Arrêt dans {n} min", ["n": "\(minutes)"])
        }
    }

    private var sleepPage: some View {
        List {
            Section {
                ForEach([0, 15, 30, 45, 60, 90, -1], id: \.self) { minutes in
                    checkRow(sleepTitle(minutes), selected: sleepSelected(minutes)) {
                        sleepChoice = minutes
                        video.setSleep(minutes: minutes)
                    }
                }
            }
        }
        .navigationTitle(L("Minuterie"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var audioPage: some View {
        List {
            Section {
                ForEach(video.audioOptions, id: \.self) { option in
                    checkRow(VideoPlayerModel.optionName(option), selected: video.selectedAudio == option) {
                        video.selectAudio(option)
                    }
                }
            }
        }
        .navigationTitle(L("Piste audio"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var imagePage: some View {
        List {
            Section {
                Toggle(L("Remplir l'écran"), isOn: Binding(
                    get: { video.fill },
                    set: { value in withAnimation { video.fill = value } }
                ))
                Toggle(L("Verrouiller la rotation"), isOn: Binding(
                    get: { rotationLocked },
                    set: { _ in toggleRotationLock() }
                ))
            }
            Section {
                Button {
                    video.snapshot { image in
                        if let image = image {
                            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                            showNotice(L("Capture enregistrée dans Photos"))
                        }
                    }
                } label: { Label(L("Capture d'écran"), systemImage: "camera") }
            }
        }
        .navigationTitle(L("Image"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var playbackPage: some View {
        List {
            Section {
                Toggle(L("Répéter cette vidéo"), isOn: $video.repeatOne)
                Toggle(L("Vidéo suivante automatique"), isOn: $autoNextVideo)
            }
        }
        .navigationTitle(L("Lecture"))
        .navigationBarTitleDisplayMode(.inline)
    }

    /// La vidéo contient une seule voix et aucun sous-titre intégré : on peut la réécrire sans rien perdre.
    private var canRepair: Bool {
        guard let track = video.current else { return false }
        let ext = track.fileURL.pathExtension.lowercased()
        return ["mp4", "m4v", "mov"].contains(ext) && video.audioOptions.isEmpty && video.embeddedSubtitles.isEmpty
    }

    private func repairCurrentVideo() {
        guard let track = video.current else { return }
        let path = track.fileURL.path
        video.pause()
        playerPanel = nil
        showNotice(L("Réparation de la vidéo…"))
        PythonEngine.shared.run("repair", ["path": path], slow: true) { result in
            if let message = result["error"] as? String {
                showNotice(L("Réparation impossible : {error}", ["error": message]))
            } else {
                showNotice(L("Vidéo réparée : la lecture devrait être fluide."))
                video.reloadCurrent()
            }
        }
    }

    private var moreOptionsPanel: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        speedList(closeOnPick: false)
                    } label: {
                        optionRow(L("Vitesse de lecture"), "speedometer", .orange, value: speedText(video.rate))
                    }
                    if !video.audioOptions.isEmpty {
                        NavigationLink {
                            audioPage
                        } label: {
                            optionRow(L("Piste audio"), "waveform", .blue,
                                      value: video.selectedAudio.map { VideoPlayerModel.optionName($0) })
                        }
                    }
                    Button {
                        playerPanel = .subtitles
                    } label: {
                        optionRow(L("Sous-titres"), "captions.bubble", .teal, value: currentSubtitleName, chevron: true)
                    }
                    .buttonStyle(.plain)
                    Button {
                        playerPanel = .ai
                    } label: {
                        optionRow(L("Sous-titres IA"), "sparkles", .purple, chevron: true)
                    }
                    .buttonStyle(.plain)
                }
                Section {
                    NavigationLink {
                        imagePage
                    } label: {
                        optionRow(L("Image"), "rectangle.on.rectangle", .green,
                                  value: video.fill ? L("Remplie") : L("Entière"))
                    }
                    NavigationLink {
                        playbackPage
                    } label: {
                        optionRow(L("Lecture"), "repeat", .pink, value: video.repeatOne ? L("Répétée") : nil)
                    }
                    NavigationLink {
                        sleepPage
                    } label: {
                        optionRow(L("Minuterie"), "moon.zzz", .indigo, value: sleepValue)
                    }
                }
                if let track = video.current {
                    Section(L("Outils")) {
                        Button {
                            video.pause()
                            playerPanel = nil
                            model.compress(track)
                        } label: { Label(L("Compresser une copie"), systemImage: "arrow.down.right.and.arrow.up.left") }
                        Button {
                            video.pause()
                            playerPanel = .watermark
                        } label: { Label(L("Retirer un filigrane…"), systemImage: "wand.and.stars") }
                        Button {
                            video.pause()
                            playerPanel = .clip
                        } label: { Label(L("Couper un extrait…"), systemImage: "scissors") }
                        Button {
                            playerPanel = .chapters
                        } label: { Label(L("Chapitres"), systemImage: "list.bullet.indent") }
                        Button {
                            playerPanel = .marks
                        } label: { Label(L("Marque-pages"), systemImage: "bookmark") }
                        if let name = seriesName {
                            Button {
                                if introStart < 0 {
                                    introStart = video.currentTime
                                    noticeText = L("Début de l'intro noté. Touchez à nouveau à la fin.")
                                } else {
                                    SeriesStore.shared.setIntro(series: name, start: introStart, end: video.currentTime)
                                    introStart = -1
                                    noticeText = L("Intro mémorisée pour cette série.")
                                }
                            } label: {
                                Label(introStart < 0 ? L("L'intro commence ici") : L("L'intro se termine ici"),
                                      systemImage: "forward.end.alt")
                            }
                            if SeriesStore.shared.intro(for: name) != nil {
                                Button(role: .destructive) {
                                    SeriesStore.shared.forgetIntro(series: name)
                                    noticeText = L("Intro oubliée.")
                                } label: { Label(L("Oublier l'intro"), systemImage: "xmark.circle") }
                            }
                        }
                        Button {
                            playerPanel = .search
                        } label: { Label(L("Chercher une phrase…"), systemImage: "text.magnifyingglass") }
                        Button {
                            guard let url = video.current?.fileURL else { return }
                            FrameCapture.save(url: url, at: video.currentTime) { ok, message in
                                noticeText = ok ? L("Image enregistrée dans Photos.") : (message ?? L("Image impossible à enregistrer."))
                            }
                        } label: { Label(L("Enregistrer l'image affichée"), systemImage: "camera") }
                        if canRepair {
                            Button {
                                confirmRepair = true
                            } label: { Label(L("Réparer la lecture…"), systemImage: "wrench.and.screwdriver") }
                        }
                        ShareLink(item: track.fileURL) { Label(L("Partager"), systemImage: "square.and.arrow.up") }
                    }
                }
            }
            .navigationTitle(L("Options du lecteur"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fermer")) { playerPanel = nil } } }
            .alert(L("Réparer la lecture ?"), isPresented: $confirmRepair) {
                Button(L("Réparer")) { repairCurrentVideo() }
                Button(L("Annuler"), role: .cancel) {}
            } message: {
                Text(L("Cinevo réécrit le fichier avec l'image et le son entrelacés pour supprimer les blocages. Le contenu n'est pas modifié."))
            }
        }
    }

    private var speechLanguageName: String {
        switch videoSpeechLanguage {
        case "fr-FR": return "Français"
        case "en-US": return "English"
        case "ru-RU": return "Русский"
        case "es-ES": return "Español"
        case "de-DE": return "Deutsch"
        case "pt-BR": return "Português"
        case "it-IT": return "Italiano"
        case "ar-SA": return "العربية"
        case "zh-CN": return "中文"
        default: return "Français"
        }
    }

    private var subtitleTargetName: String {
        switch subtitleTargetLanguage {
        case "fr": return "Français"
        case "en": return "English"
        case "es": return "Español"
        case "ru": return "Русский"
        case "de": return "Deutsch"
        case "pt": return "Português"
        case "ar": return "العربية"
        default: return "Français"
        }
    }

    private var subtitleSpeechLanguageCode: String {
        if videoSpeechLanguage == "zh-CN" { return "zh-Hans" }
        return String(videoSpeechLanguage.split(separator: "-").first ?? "fr")
    }

    private var moreMenu: some View {
        Button {
            hideWork?.cancel()
            controlsVisible = true
            playerPanel = .options
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 42, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("Options du lecteur"))
    }

    private var legacyMoreMenu: some View {
        Menu {
            Menu {
                ForEach(VideoPlayerView.speeds, id: \.self) { value in
                    Button {
                        video.setRate(value)
                    } label: {
                        if video.rate == value {
                            Label(speedText(value), systemImage: "checkmark")
                        } else {
                            Text(speedText(value))
                        }
                    }
                }
            } label: {
                Label(L("Vitesse : {value}", ["value": speedText(video.rate)]), systemImage: "speedometer")
            }
            if !video.audioOptions.isEmpty {
                Menu {
                    ForEach(video.audioOptions, id: \.self) { option in
                        Button {
                            video.selectAudio(option)
                        } label: {
                            if video.selectedAudio == option {
                                Label(VideoPlayerModel.optionName(option), systemImage: "checkmark")
                            } else {
                                Text(VideoPlayerModel.optionName(option))
                            }
                        }
                    }
                } label: {
                    Label(L("Piste audio"), systemImage: "waveform")
                }
            }
            Button {
                video.repeatOne.toggle()
                showNotice(video.repeatOne ? L("Répétition de la vidéo activée") : L("Répétition désactivée"))
            } label: {
                Label(L("Répéter cette vidéo"), systemImage: video.repeatOne ? "checkmark" : "repeat.1")
            }
            Menu {
                Button(L("Désactivée")) { video.setSleep(minutes: 0) }
                Button(L("Fin de la vidéo")) {
                    video.setSleep(minutes: -1)
                    showNotice(L("Arrêt à la fin de la vidéo"))
                }
                ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                    Button(L("{n} min", ["n": "\(minutes)"])) {
                        video.setSleep(minutes: minutes)
                        showNotice(L("Arrêt dans {n} min", ["n": "\(minutes)"]))
                    }
                }
            } label: {
                Label(sleepLabel, systemImage: "moon.zzz")
            }
            Button {
                video.snapshot { image in
                    guard let image = image else { return }
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                    showNotice(L("Capture enregistrée dans Photos"))
                }
            } label: {
                Label(L("Capture d'écran"), systemImage: "camera")
            }
            if let track = video.current {
                Button {
                    video.pause()
                    model.compress(track)
                } label: {
                    Label(L("Compresser une copie"), systemImage: "arrow.down.right.and.arrow.up.left")
                }
                Button {
                    video.pause()
                    playerPanel = .watermark
                } label: {
                    Label(L("Retirer un filigrane…"), systemImage: "wand.and.stars")
                }
            }
            Button {
                withAnimation { video.fill.toggle() }
            } label: {
                Label(video.fill ? L("Image entière") : L("Remplir l'écran"),
                      systemImage: video.fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            Button {
                toggleRotationLock()
            } label: {
                Label(rotationLocked ? L("Déverrouiller la rotation") : L("Verrouiller la rotation"),
                      systemImage: rotationLocked ? "lock.rotation.open" : "lock.rotation")
            }
            Button {
                touchLocked = true
                controlsVisible = false
                showNotice(L("Écran verrouillé : touchez pour déverrouiller"))
            } label: {
                Label(L("Verrouiller l'écran"), systemImage: "lock.fill")
            }
            if let track = video.current {
                ShareLink(item: track.fileURL) {
                    Label(L("Partager"), systemImage: "square.and.arrow.up")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 40, height: 40)
        }
        .simultaneousGesture(TapGesture().onEnded { hideWork?.cancel() })
    }

    private func centerButtons(landscape: Bool) -> some View {
        HStack(spacing: landscape ? 54 : 30) {
            if video.items.count > 1 {
                Button {
                    video.previous()
                    scheduleHide()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 24))
                }
                .opacity(video.hasPrevious || video.currentTime > 5 ? 1 : 0.4)
            }
            Button {
                video.skip(by: -10)
                flashSeek(false)
                scheduleHide()
            } label: {
                Image(systemName: "gobackward.10")
                    .font(.system(size: 30, weight: .medium))
            }
            Button {
                video.toggle()
            } label: {
                Image(systemName: video.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 44))
                    .frame(width: 76, height: 76)
                    .background(Circle().fill(Color.white.opacity(0.16)))
            }
            Button {
                video.skip(by: 10)
                flashSeek(true)
                scheduleHide()
            } label: {
                Image(systemName: "goforward.10")
                    .font(.system(size: 30, weight: .medium))
            }
            if video.items.count > 1 {
                Button {
                    video.next()
                    scheduleHide()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 24))
                }
                .disabled(!video.hasNext)
                .opacity(video.hasNext ? 1 : 0.4)
            }
        }
        .foregroundColor(.white)
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Text(Fmt.clock(scrubbing ? scrubValue : video.currentTime))
                    .frame(minWidth: 44, alignment: .leading)
                Slider(value: Binding(
                    get: { scrubbing ? scrubValue : min(video.currentTime, max(video.duration, 1)) },
                    set: { value in
                        scrubValue = value
                        if scrubbing {
                            video.seek(to: value)
                            scrubPreview = value
                            preview.request(value)
                        }
                    }
                ), in: 0...max(video.duration, 1), onEditingChanged: { editing in
                    if editing {
                        scrubValue = video.currentTime
                        scrubbing = true
                        scrubStart = video.currentTime
                        hideWork?.cancel()
                    } else {
                        video.seek(to: scrubValue)
                        scrubbing = false
                        scrubPreview = nil
                        preview.clear()
                        scheduleHide()
                    }
                })
                .tint(.brand)
                .overlay(alignment: .leading) { chapterMarks }
                Text("-" + Fmt.clock(max(0, video.duration - (scrubbing ? scrubValue : video.currentTime))))
                    .frame(minWidth: 50, alignment: .trailing)
            }
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            HStack(spacing: 0) {
                barButton(Orientation.isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate",
                          L("Pivoter")) { toggleRotation() }
                Spacer()
                barButton(rotationLocked ? "lock.rotation" : "lock.rotation.open",
                          rotationLocked ? L("Verrouillée") : L("Auto"), active: rotationLocked) { toggleRotationLock() }
                Spacer()
                barButton(video.fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                          video.fill ? L("Remplir") : L("Ajuster")) {
                    withAnimation { video.fill.toggle() }
                    scheduleHide()
                }
                Spacer()
                Button {
                    hideWork?.cancel()
                    playerPanel = .speed
                    controlsVisible = true
                } label: {
                    barLabel("speedometer", speedText(video.rate), active: video.rate != 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Vitesse : {value}", ["value": speedText(video.rate)]))
                Spacer()
                barButton("lock", L("Écran")) {
                    touchLocked = true
                    controlsVisible = false
                    showNotice(L("Écran verrouillé : touchez pour déverrouiller"))
                }
            }
            .padding(.horizontal, 6)
        }
        .foregroundColor(.white)
        .padding(.bottom, 6)
    }

    private func barButton(_ icon: String, _ title: String, active: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            barLabel(icon, title, active: active)
        }
    }

    private func barLabel(_ icon: String, _ title: String, active: Bool = false) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
            Text(title)
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundColor(active ? .brand : .white)
        .frame(minWidth: 52, minHeight: 40)
    }

    private var sleepLabel: String {
        if video.sleepAtEnd { return L("Minuterie : fin de la vidéo") }
        if let end = video.sleepEnd {
            let minutes = max(1, Int(ceil(end.timeIntervalSinceNow / 60)))
            return L("Minuterie : {n} min", ["n": "\(minutes)"])
        }
        return L("Minuterie")
    }

    private func speedText(_ value: Float) -> String {
        let text = value == Float(Int(value)) ? "\(Int(value))" : String(format: "%g", value)
        return text.replacingOccurrences(of: ".", with: Lang.code == "fr" ? "," : ".") + "×"
    }

    private func stepLabel(_ step: Double) -> String {
        if step == 0 { return L("Remettre à zéro") }
        let sign = step > 0 ? "+" : ""
        return sign + delayText(step) + " s"
    }

    private func delayText(_ value: Double) -> String {
        let text = String(format: "%.1f", value)
        return Lang.code == "fr" ? text.replacingOccurrences(of: ".", with: ",") : text
    }

    private func sizeName(_ size: Int) -> String {
        switch size {
        case 0: return L("Très petit")
        case 1: return L("Petit")
        case 3: return L("Grand")
        case 4: return L("Très grand")
        default: return L("Moyen")
        }
    }
}
