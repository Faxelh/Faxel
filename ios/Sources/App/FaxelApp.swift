import SwiftUI

@main
struct FaxelApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var player = AudioPlayer()
    @StateObject private var video = VideoPlayerModel()
    @StateObject private var browser = BrowserModel()
    @AppStorage("theme") private var theme = "system"
    @AppStorage("language") private var language = "system"
    @AppStorage("faxelAccentHex") private var accentHex = Color.defaultAccentHex
    @AppStorage("faxelProfilePhotoPath") private var profilePhotoPath = ""
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let storedAccent = UserDefaults.standard.string(forKey: "faxelAccentHex")
        let legacyPurpleAccents: Set<String> = ["8B5CF6", "5E5CE6", "AF52DE"]
        // Ancien bleu profond par défaut (et anciens violets) : remplacés par le bleu ciel.
        if storedAccent == nil || storedAccent.map({ legacyPurpleAccents.contains($0.uppercased()) || $0.uppercased() == "1D4ED8" }) == true {
            UserDefaults.standard.set(Color.defaultAccentHex, forKey: "faxelAccentHex")
        }
        SelfTest.runIfRequested()
    }

    private var scheme: ColorScheme? {
        switch theme {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            let _ = Lang.apply(language)
            RootView()
                .environmentObject(model)
                .environmentObject(player)
                .environmentObject(video)
                .environmentObject(browser)
                .environmentObject(model.jobStore)
                .tint(Color.hex(accentHex))
                .preferredColorScheme(scheme)
                .id(language + accentHex)
                .onAppear {
                    // Une icône choisie dans une version précédente peut ne plus exister ici.
                    AppIconOption.repairIfNeeded()
                }
                .onAppear {
                    model.attach(player)
                    model.attach(video)
                }
                .onChange(of: scenePhase) { phase in
                    model.scenePhaseChanged(phase)
                    if phase == .background { browser.exportCookies() }
                }
                .onChange(of: language) { _ in
                    model.setEngineLanguage()
                }
                .onOpenURL { url in
                    model.handleOpenURL(url)
                }
                .updatePrompt()
        }
    }
}

/// Écran posé sur l'app quand elle quitte l'avant-plan : son contenu n'apparaît
/// pas dans le sélecteur d'applications ni sur une capture faite par une autre app.
struct PrivacyScreen: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            VStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 46, weight: .semibold))
                Text(AppName.current)
                    .font(.system(size: 17, weight: .bold))
            }
            .foregroundColor(.brand)
        }
        .ignoresSafeArea()
    }
}

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appLock") private var appLock = false
    @Environment(\.colorScheme) private var colorScheme
    private var darkDock: Bool { colorScheme == .dark }
    @AppStorage("faxelBottomSpace") private var storedBottomSpace: Double = 60
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var video: VideoPlayerModel
    @EnvironmentObject var browser: BrowserModel
    @EnvironmentObject var jobStore: JobStore
    @State private var showQueue = false
    @State private var showCompression = false
    @State private var miniPlayerOffset: CGSize = .zero
    @State private var miniPlayerDragOrigin: CGSize = .zero
    @State private var scrubIndex: Int? = nil
    @State private var dragX: CGFloat? = nil
    @AppStorage("faxelProfilePhotoPath") private var profilePhotoPath = ""
    @AppStorage("faxelMiniCollapsed") private var miniCollapsed = false

    /// Place laissée sous le contenu de chaque écran : un peu d'air au-dessus de la barre flottante,
    /// plus la hauteur du mini-lecteur quand il est affiché en barre.
    private var bottomSpace: CGFloat {
        let barVisible = player.current != nil && !miniCollapsed
        return barVisible ? 134 : 70
    }

    private var activeCount: Int {
        jobStore.jobs.filter { $0.active }.count
    }

    private var failedCount: Int {
        jobStore.jobs.filter(\.isFailed).count
    }

    var body: some View {
        mainTabs
        .safeAreaInset(edge: .bottom, spacing: 0) { faxelDock }
        .overlay(alignment: .bottom) {
            MiniPlayer { model.showNowPlaying = true }
                .frame(maxWidth: 360)
                .padding(.horizontal, 8)
                .padding(.bottom, 62)
                .offset(x: miniPlayerOffset.width, y: miniPlayerOffset.height)
                .simultaneousGesture(DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        miniPlayerOffset = CGSize(width: miniPlayerDragOrigin.width + value.translation.width,
                                                  height: miniPlayerDragOrigin.height + value.translation.height)
                    }
                    .onEnded { value in
                        miniPlayerDragOrigin = CGSize(width: miniPlayerDragOrigin.width + value.translation.width,
                                                      height: miniPlayerDragOrigin.height + value.translation.height)
                    })
        }
        .overlay {
            if model.showBrowser {
                BrowserView()
                    .environmentObject(model)
                    .environmentObject(browser)
                    .environmentObject(jobStore)
                    .background(Color(.systemBackground).ignoresSafeArea())
                    .transition(.move(edge: .trailing))
                    .zIndex(1)
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.9), value: model.showBrowser)
        .overlay(alignment: .top) {
            if let toast = model.toast, model.videoSession == nil {
                ToastBanner(toast: toast)
                    .padding(.top, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture {
                        withAnimation { model.toast = nil }
                    }
            }
        }
        .overlay {
            if model.appLocked {
                LockView()
                    .transition(.opacity)
            }
            // Aperçu masqué dans le sélecteur d'applications quand le verrouillage est actif.
            if appLock && scenePhase != .active && !model.appLocked {
                PrivacyScreen()
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: $model.showNowPlaying) {
            NowPlayingView()
                .environmentObject(player)
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showSearch) {
            SearchView()
                .environmentObject(model)
                .environmentObject(player)
                .environmentObject(video)
                .environmentObject(browser)
                .environmentObject(jobStore)
        }
        .sheet(isPresented: $showQueue) {
            DownloadQueueView()
                .environmentObject(model)
                .environmentObject(jobStore)
        }
        .sheet(isPresented: $showCompression) {
            CompressionView().environmentObject(model)
        }
        .sheet(item: $model.audioConversionTrack) { track in
            VideoAudioConversionView(track: track)
                .environmentObject(model)
        }
        .fullScreenCover(item: $model.videoSession) { session in
            VideoPlayerView(session: session)
                .environmentObject(model)
                .environmentObject(player)
                .environmentObject(video)
        }
        .coverEditor()
        .watermarkEditor(model)
        .onChange(of: model.tab) { tab in
            if tab != .library {
                model.lockVault()
            }
        }
    }

    private var mainTabs: some View {
        ZStack {
            HomeView().opacity(model.tab == .home || model.tab == .browser ? 1 : 0)
                .allowsHitTesting(model.tab == .home || model.tab == .browser)
            LibraryView().opacity(model.tab == .library ? 1 : 0).allowsHitTesting(model.tab == .library)
            DownloadView().opacity(model.tab == .download ? 1 : 0).allowsHitTesting(model.tab == .download)
            SettingsView().opacity(model.tab == .settings ? 1 : 0).allowsHitTesting(model.tab == .settings)
        }
        .animation(.easeInOut(duration: 0.18), value: model.tab)
        // L'espace sous le contenu est appliqué écran par écran (.dockClearance()), pas ici.
        .onAppear { storedBottomSpace = Double(bottomSpace) }
        .onChange(of: bottomSpace) { storedBottomSpace = Double($0) }
    }

    /// Un onglet de la barre flottante.
    private struct DockEntry: Identifiable {
        let id: Int
        let icon: String?          // nil = photo de profil
        let label: String
        let selected: Bool
        var badge: Int = 0
        let action: () -> Void
    }

    private var dockEntries: [DockEntry] {
        let idle = !model.showBrowser && !showQueue && !showCompression
        return [
            DockEntry(id: 0, icon: "house.fill", label: L("Accueil"), selected: model.tab == .home && idle) { model.tab = .home },
            DockEntry(id: 1, icon: "play.rectangle.fill", label: L("Bibliothèque"), selected: model.tab == .library && idle) { model.tab = .library },
            DockEntry(id: 2, icon: "storefront.fill", label: L("Télécharger"), selected: model.tab == .download && idle, badge: activeCount) { model.tab = .download },
            DockEntry(id: 3, icon: nil, label: L("Réglages"), selected: model.tab == .settings && idle) { model.tab = .settings },
            DockEntry(id: 4, icon: "globe", label: L("Navigateur"), selected: model.showBrowser && !showQueue && !showCompression) {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.9)) { model.showBrowser = true }
            }
        ]
    }

    private var faxelDock: some View {
        let entries = dockEntries
        let current = entries.firstIndex(where: { $0.selected })
        return GeometryReader { geo in
            let cell = (geo.size.width - 10) / CGFloat(entries.count)
            let capsuleX = dockCapsuleX(cell: cell, count: entries.count, current: current)
            ZStack(alignment: .topLeading) {
                // Pastille de sélection : elle suit le doigt en continu, puis se pose sur l'onglet choisi.
                Capsule()
                    .fill(Color.brand.opacity(darkDock ? 0.26 : 0.16))
                    .overlay(Capsule().stroke(Color.white.opacity(darkDock ? 0.16 : 0.55), lineWidth: 0.6))
                    .frame(width: cell, height: 46)
                    .offset(x: capsuleX, y: 5)
                    .opacity(current == nil && dragX == nil ? 0 : 1)
                // Icônes au repos.
                HStack(spacing: 0) {
                    ForEach(entries) { entry in
                        dockCell(entry, tinted: false).frame(width: cell, height: 46)
                    }
                }
                .padding(.horizontal, 5)
                .padding(.top, 5)
                // Mêmes icônes colorées, visibles seulement sous la pastille (elles se colorent au passage).
                HStack(spacing: 0) {
                    ForEach(entries) { entry in
                        dockCell(entry, tinted: true).frame(width: cell, height: 46)
                    }
                }
                .padding(.horizontal, 5)
                .padding(.top, 5)
                .mask(alignment: .topLeading) {
                    Capsule().frame(width: cell, height: 46).offset(x: capsuleX, y: 5)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .frame(width: geo.size.width, height: 56, alignment: .topLeading)
            .contentShape(Capsule())
            // Un seul geste pour toute la barre : toucher = choisir, glisser = parcourir les onglets.
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        withAnimation(.interactiveSpring(response: 0.16, dampingFraction: 0.9)) { dragX = value.location.x }
                        let index = dockIndex(x: value.location.x, cell: cell, count: entries.count)
                        if scrubIndex != index {
                            scrubIndex = index
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    }
                    .onEnded { value in
                        let index = dockIndex(x: value.location.x, cell: cell, count: entries.count)
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) {
                            dragX = nil
                            scrubIndex = nil
                            entries[index].action()
                        }
                    }
            )
        }
        .frame(height: 56)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Capsule().fill(darkDock ? Color.black.opacity(0.28) : Color.white.opacity(0.55)))
        .overlay(Capsule().stroke(darkDock ? Color.white.opacity(0.16) : Color.black.opacity(0.07), lineWidth: 0.8))
        .shadow(color: .black.opacity(darkDock ? 0.3 : 0.12), radius: 10, y: 4)
        .padding(.horizontal, 30)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .animation(.spring(response: 0.34, dampingFraction: 0.8), value: current)
        .onChange(of: model.tab) { _ in
            // Ferme le clavier quand on change d'onglet (un champ resté actif continuerait à recevoir le texte).
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    /// Position de la pastille : sous le doigt pendant un glissement, sinon sur l'onglet actif.
    private func dockCapsuleX(cell: CGFloat, count: Int, current: Int?) -> CGFloat {
        let minX: CGFloat = 5
        let maxX = 5 + cell * CGFloat(count - 1)
        if let dragX {
            return min(max(dragX - cell / 2, minX), maxX)
        }
        return minX + cell * CGFloat(current ?? 0)
    }

    private func dockIndex(x: CGFloat, cell: CGFloat, count: Int) -> Int {
        min(max(Int(((x - 5) / max(cell, 1)).rounded(.down)), 0), count - 1)
    }

    private func dockCell(_ entry: DockEntry, tinted: Bool) -> some View {
        VStack(spacing: 2) {
            Group {
                if let icon = entry.icon {
                    Image(systemName: icon).font(.system(size: 19, weight: .medium))
                } else {
                    profileAvatar
                        .frame(width: 22, height: 22).clipShape(Circle())
                        .overlay(Circle().stroke(tinted ? Color.brand : Color.primary.opacity(0.35), lineWidth: 1.5))
                }
            }
            .frame(height: 22)
            Text(entry.label)
                .font(.system(size: 9.5, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(tinted ? Color.brand : Color.primary.opacity(0.62))
        .overlay(alignment: .topTrailing) {
            if entry.badge > 0 && !tinted {
                Text(entry.badge > 99 ? "99+" : "\(entry.badge)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Color.red, in: Capsule())
                    .offset(x: -8, y: 2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.label)
        .accessibilityAddTraits(entry.selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { entry.action() }
    }

    @ViewBuilder
    private var profileAvatar: some View {
        if let image = storedPhoto(profilePhotoPath) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Image("Logo").resizable().scaledToFill()
        }
    }
}

private struct DownloadQueueView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: JobStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if store.jobs.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "bell").font(.system(size: 34)).foregroundStyle(.secondary)
                        Text(L("Aucun téléchargement")).font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 50)
                } else {
                    JobsSection(store: store)
                        .padding(.top, 12)
                }
            }
            .navigationTitle(L("Téléchargements"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Fermer")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Écran de verrouillage (Face ID à l'ouverture).
struct LockView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 16) {
                Spacer()
                Image("Logo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 96, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                Text("Cinevo")
                    .font(.system(size: 28, weight: .bold))
                Text(L("Cinevo est verrouillée."))
                    .foregroundColor(.secondary)
                Button {
                    model.unlockApp()
                } label: {
                    Label(L("Déverrouiller"), systemImage: "faceid")
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal, 60)
                .padding(.top, 12)
                Spacer()
            }
        }
    }
}
