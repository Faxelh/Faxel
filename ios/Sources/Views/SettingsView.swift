import SwiftUI
import PhotosUI
import UIKit

/// Onglet Réglages, organisé comme les Réglages d'iOS.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var browser: BrowserModel
    @AppStorage("language") private var language = "system"
    @AppStorage("homeTitleSize") private var homeTitleSize = 30.0
    @AppStorage("theme") private var theme = "system"
    @AppStorage("maxParallel") private var maxParallel = 2
    @AppStorage("defaultMedia") private var defaultMedia = "video"
    @AppStorage("defaultQuality") private var defaultQuality = "Meilleure"
    @AppStorage("saveToPhotos") private var saveToPhotos = true
    @AppStorage("skipDuplicates") private var skipDuplicates = true
    @AppStorage("cleanTitles") private var cleanTitles = true
    @AppStorage("autoRetry") private var autoRetry = true
    @AppStorage("keepAwake") private var keepAwake = true
    @AppStorage("homePage") private var homePage = "https://www.tiktok.com/"
    @AppStorage("useCookies") private var useCookies = true
    @AppStorage("appLock") private var appLock = false
    @AppStorage("openPlayer") private var openPlayer = false
    @AppStorage("autoLandscape") private var autoLandscape = true
    @AppStorage("autoSubtitles") private var autoSubtitles = true
    @AppStorage("autoNextVideo") private var autoNextVideo = true
    @AppStorage("faxelAccentHex") private var accentHex = Color.defaultAccentHex
    @AppStorage("faxelProfileName") private var profileName = "Faxel"
    @FocusState private var nameFocused: Bool
    @AppStorage("faxelProfilePhotoPath") private var profilePhotoPath = ""
    @AppStorage("faxelPlayerPhotoPath") private var playerPhotoPath = ""
    @AppStorage("faxelDimPlayerBackground") private var dimPlayerBackground = true
    @AppStorage("faxelAnimations") private var playerAnimations = true
    @AppStorage("faxelCoverStyle") private var coverStyle = "cassette"
    @AppStorage("faxelVisualizer") private var visualizer = "bars"
    @AppStorage("faxelBackground") private var playerBackground = "artwork"
    @State private var profilePicker: PhotosPickerItem?
    @State private var backgroundPicker: PhotosPickerItem?
    @AppStorage("askDownload") private var askDownload = true
    @AppStorage("allowAV1") private var allowAV1 = true
    @AppStorage("subtitleSize") private var subtitleSize = 2
    @AppStorage("subtitlePolish") private var subtitlePolish = true
    @State private var storage = ""
    @State private var confirmRestore = false
    @State private var showCleanup = false
    @AppStorage("backgroundAudio") private var backgroundAudio = true
    @AppStorage("downloadWifiOnly") private var downloadWifiOnly = false
    @State private var importing = false
    @State private var showWifi = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Group {
                            if let image = storedPhoto(profilePhotoPath) {
                                Image(uiImage: image).resizable().scaledToFill()
                            } else {
                                Image(systemName: "person.crop.circle.fill").resizable().scaledToFit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 64, height: 64).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            TextField(L("Nom du profil"), text: $profileName)
                                .font(.system(size: 18, weight: .semibold))
                                .submitLabel(.done)
                                .autocorrectionDisabled()
                                .focused($nameFocused)
                                .onSubmit { nameFocused = false }
                                // Les onglets restent en mémoire : on quitte le champ quand on change d'onglet.
                                .onChange(of: model.tab) { tab in
                                    if tab != .settings { nameFocused = false }
                                }
                                .onChange(of: nameFocused) { focused in
                                    if !focused && profileName.trimmingCharacters(in: .whitespaces).isEmpty { profileName = "Faxel" }
                                }
                                .onChange(of: profileName) { value in
                                    if value.count > 24 { profileName = String(value.prefix(24)) }
                                }
                            let songs = model.songs
                            let videos = model.videos
                            let bytes = (songs + videos).compactMap(\.filesize).reduce(0, +)
                            Text("\(videos.count) \(L("vidéos")) · \(songs.count) \(L("morceaux")) · \(Fmt.size(bytes))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    PhotosPicker(selection: $profilePicker, matching: .images) {
                        Label(L("Modifier la photo de profil"), systemImage: "camera")
                    }
                    if !profilePhotoPath.isEmpty {
                        Button(L("Retirer la photo de profil"), role: .destructive) { profilePhotoPath = "" }
                    }
                } header: { Text(L("Profil")) }
                Section {
                    HStack {
                        ForEach(["0EA5E9", "2563EB", "FF2D60", "FF9500", "FFCC00", "34C759", "00C7BE", "A855F7"], id: \.self) { hex in
                            Circle().fill(Color.hex(hex)).frame(width: 28, height: 28)
                                .overlay(Circle().stroke(.white, lineWidth: accentHex == hex ? 2 : 0).padding(2))
                                .onTapGesture { accentHex = hex }
                        }
                    }
                    Toggle(L("Animations"), isOn: $playerAnimations)
                } header: { Text(L("Apparence")) }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L("Taille du titre"))
                            Spacer()
                            Text("\(Int(homeTitleSize))")
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $homeTitleSize, in: 20...42, step: 1)
                        Text(L("Bonjour,") + " Cinevo")
                            .font(.system(size: CGFloat(homeTitleSize), weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    NavigationLink {
                        HomeShortcutsEditor()
                    } label: {
                        Label(L("Raccourcis de l'accueil"), systemImage: "square.grid.2x2")
                    }
                    if homeTitleSize != 30 {
                        Button(L("Rétablir la taille par défaut")) { homeTitleSize = 30 }
                    }
                } header: { Text(L("Accueil")) }
                Section {
                    Picker(L("Fond du lecteur"), selection: $playerBackground) {
                        Text(L("Pochette" )).tag("artwork")
                        Text(L("Ma photo")).tag("photo")
                        Text(L("Dégradé")).tag("aurora")
                        Text(L("Noir")).tag("black")
                    }
                    if playerBackground == "photo" {
                        PhotosPicker(selection: $backgroundPicker, matching: .images) {
                            Label(L(playerPhotoPath.isEmpty ? "Choisir une photo" : "Changer la photo de fond"), systemImage: "photo")
                        }
                    }
                    Picker(L("Pochette"), selection: $coverStyle) {
                        Text(L("Cassette")).tag("cassette")
                        Text(L("Vinyle")).tag("vinyl")
                        Text(L("Carré")).tag("square")
                        Text(L("CD")).tag("cd")
                        Text(L("Polaroid")).tag("polaroid")
                    }
                    Picker(L("Visualiseur"), selection: $visualizer) {
                        Text(L("Barres")).tag("bars")
                        Text(L("Onde")).tag("wave")
                        Text(L("Désactivé")).tag("none")
                    }
                    Toggle(L("Assombrir le fond"), isOn: $dimPlayerBackground)
                } header: { Text(L("Lecteur")) }
                Section {
                    Button {
                        model.showSearch = true
                    } label: {
                        SettingsLabel(title: L("Rechercher (bibliothèque et YouTube)"), icon: "magnifyingglass",
                                      color: .brand)
                    }
                    .foregroundColor(.primary)
                    Button {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { model.showBrowser = true }
                    } label: {
                        SettingsLabel(title: L("Navigateur"), icon: "safari.fill", color: .blue)
                    }
                    .foregroundColor(.primary)
                }

                Section {
                    Picker(selection: $language) {
                        Text(L("Langue du téléphone")).tag("system")
                        ForEach(Lang.supported, id: \.self) { code in
                            Text(Lang.name(code)).tag(code)
                        }
                    } label: {
                        SettingsLabel(title: L("Langue"), icon: "globe", color: .blue)
                    }
                    .pickerStyle(.navigationLink)
                    Picker(selection: $theme) {
                        Text(L("Automatique (système)")).tag("system")
                        Text(L("Clair")).tag("light")
                        Text(L("Sombre")).tag("dark")
                    } label: {
                        SettingsLabel(title: L("Thème"), icon: "moon.fill", color: .indigo)
                    }
                    .pickerStyle(.navigationLink)
                } header: {
                    Text(L("Général"))
                }

                Section {
                    Toggle(isOn: $openPlayer) {
                        SettingsLabel(title: L("Ouvrir le lecteur en plein écran"), icon: "music.note", color: .pink)
                    }
                    Toggle(isOn: $autoLandscape) {
                        SettingsLabel(title: L("Vidéos horizontales en paysage"), icon: "rectangle.landscape.rotate",
                                      color: .orange)
                    }
                    Toggle(isOn: $autoSubtitles) {
                        SettingsLabel(title: L("Sous-titres automatiques"), icon: "captions.bubble.fill", color: .blue)
                    }
                    Picker(selection: $subtitleSize) {
                        Text(L("Très petit")).tag(0)
                        Text(L("Petit")).tag(1)
                        Text(L("Moyen")).tag(2)
                        Text(L("Grand")).tag(3)
                        Text(L("Très grand")).tag(4)
                    } label: {
                        SettingsLabel(title: L("Taille des sous-titres"), icon: "textformat.size", color: .indigo)
                    }
                    Toggle(isOn: $subtitlePolish) {
                        SettingsLabel(title: L("Sous-titres soignés"), icon: "text.alignleft", color: .indigo)
                    }
                    Toggle(isOn: $autoNextVideo) {
                        SettingsLabel(title: L("Enchaîner les vidéos"), icon: "forward.end.fill", color: .green)
                    }
                    Toggle(isOn: $backgroundAudio) {
                        SettingsLabel(title: L("Écouter l'écran éteint"), icon: "moon.circle.fill", color: .purple)
                    }
                } header: {
                    Text(L("Lecture"))
                } footer: {
                    Text(L("Les sous-titres .srt ou .vtt portant le même nom que la vidéo (ex. Film.mp4 et Film.srt) sont chargés automatiquement."))
                }

                Section {
                    Button {
                        importing = true
                    } label: {
                        SettingsLabel(title: L("Importer depuis Fichiers"), icon: "square.and.arrow.down.fill", color: .brand)
                    }
                    .foregroundColor(.primary)
                    Button {
                        showWifi = true
                    } label: {
                        SettingsLabel(title: L("Transfert Wi-Fi depuis l'ordinateur"), icon: "wifi", color: .blue)
                    }
                    .foregroundColor(.primary)
                    Button {
                        model.rescan(force: true)
                    } label: {
                        SettingsLabel(title: L("Actualiser la bibliothèque"), icon: "arrow.clockwise", color: .green)
                    }
                    .foregroundColor(.primary)
                    Button {
                        showCleanup = true
                    } label: {
                        SettingsLabel(title: L("Nettoyer la bibliothèque"), icon: "sparkles.rectangle.stack.fill", color: .orange)
                    }
                    .foregroundColor(.primary)
                } header: {
                    Text(L("Bibliothèque"))
                } footer: {
                    Text(L("« Importer depuis Fichiers » : choisissez un ou plusieurs fichiers, ou un dossier entier (avec ses sous-dossiers) à copier dans Cinevo. Avec 3uTools : Apps › Cinevo › Documents (partage de fichiers), puis glissez vos musiques et vidéos. Cinevo les affiche à la prochaine ouverture ou en tirant vers le bas."))
                }

                Section {
                    Picker(selection: $maxParallel) {
                        ForEach(1...3, id: \.self) { count in
                            Text("\(count)").tag(count)
                        }
                    } label: {
                        SettingsLabel(title: L("Simultanés"), icon: "square.stack.3d.down.right.fill", color: .brand)
                    }
                    Toggle(isOn: $downloadWifiOnly) {
                        SettingsLabel(title: L("Télécharger seulement en Wi-Fi"), icon: "wifi.circle.fill", color: .blue)
                    }
                    if DeviceCodecs.av1Supported {
                        Toggle(isOn: $allowAV1) {
                            SettingsLabel(title: L("Vidéos 2K / 4K (AV1)"), icon: "sparkles.tv.fill", color: .orange)
                        }
                    }
                    Picker(selection: $defaultMedia) {
                        Text(L("Vidéo (MP4)")).tag("video")
                        Text(L("Audio (M4A)")).tag("audio")
                    } label: {
                        SettingsLabel(title: L("Type par défaut"), icon: "film.fill", color: .brand)
                    }
                    .pickerStyle(.navigationLink)
                    Picker(selection: $defaultQuality) {
                        ForEach(standardQualities, id: \.self) { item in
                            Text(qualityLabel(item)).tag(item)
                        }
                    } label: {
                        SettingsLabel(title: L("Qualité par défaut"), icon: "sparkles.tv.fill", color: .teal)
                    }
                    .pickerStyle(.navigationLink)
                    Toggle(isOn: $saveToPhotos) {
                        SettingsLabel(title: L("Ajouter à l'app Photos"), icon: "photo.fill", color: .pink)
                    }
                    Toggle(isOn: $skipDuplicates) {
                        SettingsLabel(title: L("Ignorer les doublons"), icon: "doc.on.doc.fill", color: .gray)
                    }
                    Toggle(isOn: $cleanTitles) {
                        SettingsLabel(title: L("Noms de fichiers propres"), icon: "textformat", color: .blue)
                    }
                    Toggle(isOn: $autoRetry) {
                        SettingsLabel(title: L("Nouvelles tentatives"), icon: "arrow.clockwise", color: .green)
                    }
                    Toggle(isOn: $keepAwake) {
                        SettingsLabel(title: L("Écran toujours allumé"), icon: "sun.max.fill", color: .orange)
                    }
                } header: {
                    Text(L("Téléchargements"))
                }

                Section {
                    Picker(selection: $homePage) {
                        ForEach(browserSites) { site in
                            Text(site.name).tag(site.link)
                        }
                    } label: {
                        SettingsLabel(title: L("Page d'accueil"), icon: "safari.fill", color: .blue)
                    }
                    .pickerStyle(.navigationLink)
                    Toggle(isOn: $askDownload) {
                        SettingsLabel(title: L("Proposer de télécharger les vidéos lues"), icon: "arrow.down.app.fill",
                                      color: .brand)
                    }
                    Toggle(isOn: $useCookies) {
                        SettingsLabel(title: L("Utiliser mes connexions"), icon: "person.crop.circle.badge.checkmark",
                                      color: .green)
                    }
                    Button {
                        model.showBrowser = true
                    } label: {
                        SettingsLabel(title: L("Ouvrir le navigateur"), icon: "safari", color: .blue)
                    }
                    .foregroundColor(.primary)
                    Button {
                        model.forgetCookies()
                    } label: {
                        SettingsLabel(title: L("Oublier les connexions"), icon: "person.crop.circle.badge.xmark",
                                      color: .red)
                    }
                    .foregroundColor(.primary)
                } header: {
                    Text(L("Navigateur"))
                } footer: {
                    Text(L("Connectez-vous à vos comptes dans le Navigateur : Cinevo réutilise ces connexions pour les contenus réservés aux abonnés."))
                }

                Section {
                    Toggle(isOn: $appLock) {
                        SettingsLabel(title: L("Verrouiller Cinevo à l'ouverture"), icon: "faceid", color: .green)
                    }
                    Button {
                        model.openVault()
                    } label: {
                        HStack {
                            SettingsLabel(title: L("Coffre"), icon: "lock.fill", color: .red)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Color(.tertiaryLabel))
                        }
                    }
                    .foregroundColor(.primary)
                } header: {
                    Text(L("Confidentialité"))
                } footer: {
                    Text(L("Cinevo demandera Face ID à chaque ouverture. Le Coffre est toujours protégé, même si cette option est désactivée."))
                }

                Section {
                    Button {
                        model.openInFiles()
                    } label: {
                        SettingsLabel(title: L("Ouvrir dans Fichiers"), icon: "folder.fill", color: .blue)
                    }
                    .foregroundColor(.primary)
                    Button {
                        model.backup()
                    } label: {
                        SettingsLabel(title: L("Sauvegarder"), icon: "externaldrive.fill", color: .gray)
                    }
                    .foregroundColor(.primary)
                    Button {
                        confirmRestore = true
                    } label: {
                        SettingsLabel(title: L("Restaurer"), icon: "arrow.counterclockwise", color: .gray)
                    }
                    .foregroundColor(.primary)
                } header: {
                    Text(L("Stockage"))
                } footer: {
                    Text(storage)
                }

                Section {
                    ShareLink(item: L("J'utilise Cinevo pour garder mes vidéos et musiques hors ligne. Essayez-la !")) {
                        SettingsLabel(title: L("Partager Cinevo"), icon: "square.and.arrow.up", color: .brand)
                    }
                    .foregroundColor(.primary)
                    if let mail = URL(string: "mailto:kwadioh@gmail.com?subject=Cinevo") {
                        Link(destination: mail) {
                            SettingsLabel(title: L("Envoyer un avis"), icon: "envelope.fill", color: .blue)
                        }
                        .foregroundColor(.primary)
                    }
                    NavigationLink {
                        ChangelogView()
                    } label: {
                        SettingsLabel(title: L("Historique des nouveautés"), icon: "clock.arrow.circlepath", color: .teal)
                    }
                    NavigationLink {
                        AppIconView()
                    } label: {
                        SettingsLabel(title: L("Icône de l'application"), icon: "app.dashed", color: .brand)
                    }
                    NavigationLink {
                        AppNameView()
                    } label: {
                        SettingsLabel(title: L("Nom de l'application"), icon: "app.badge", color: .brand)
                    }
                    NavigationLink {
                        UpdatesView()
                    } label: {
                        SettingsLabel(title: L("Mises à jour"), icon: "arrow.down.circle.fill", color: .green)
                    }
                    NavigationLink {
                        AudioLogView()
                    } label: {
                        SettingsLabel(title: L("Journal du lecteur"), icon: "list.bullet.rectangle", color: .gray)
                    }
                    NavigationLink {
                        HelpView()
                    } label: {
                        SettingsLabel(title: L("Aide"), icon: "questionmark.circle.fill", color: .orange)
                    }
                    NavigationLink {
                        AboutView()
                    } label: {
                        SettingsLabel(title: L("À propos"), icon: "info.circle.fill", color: .gray)
                    }
                } footer: {
                    Text(L("Cinevo télécharge uniquement les contenus publics, ou ceux auxquels vous avez légitimement accès. Respectez le droit d'auteur et les règles des plateformes."))
                }
            }
            .dockClearance()
            .onChange(of: profilePicker) { item in saveImage(item, key: "faxelProfilePhotoPath") }
            .onChange(of: backgroundPicker) { item in saveImage(item, key: "faxelPlayerPhotoPath") }
            .sheet(isPresented: $showCleanup) { CleanupView().environmentObject(model) }
            .navigationTitle(L("Réglages"))
            .onAppear {
                DispatchQueue.global(qos: .utility).async {
                    let text = model.storageText()
                    DispatchQueue.main.async { storage = text }
                }
            }
            .onChange(of: maxParallel) { _ in model.applyEngineSettings() }
            .onChange(of: skipDuplicates) { _ in model.applyEngineSettings() }
            .onChange(of: cleanTitles) { _ in model.applyEngineSettings() }
            .onChange(of: autoRetry) { _ in model.applyEngineSettings() }
            .onChange(of: allowAV1) { _ in model.applyEngineSettings() }
            .onChange(of: useCookies) { enabled in
                model.applyEngineSettings()
                if enabled { browser.exportCookies() }
            }
            .onChange(of: defaultMedia) { value in model.media = value }
            .onChange(of: defaultQuality) { value in
                if model.analysis == nil { model.quality = value }
            }
            .onChange(of: homePage) { link in
                browser.load(link)
                model.showBrowser = true
                model.show(L("Connectez-vous à votre compte si besoin : Cinevo réutilisera cette connexion pour télécharger."),
                           .info)
            }
            .importer(isPresented: $importing)
            .sheet(isPresented: $showWifi) {
                WifiTransferView()
                    .environmentObject(model)
            }
            .confirmationDialog(L("Restaurer la sauvegarde ?"), isPresented: $confirmRestore, titleVisibility: .visible) {
                Button(L("Restaurer")) { model.restore() }
                Button(L("Annuler"), role: .cancel) {}
            } message: {
                Text(L("La bibliothèque et les playlists actuelles seront remplacées par celles de la sauvegarde."))
            }
        }
    }

    private func saveImage(_ item: PhotosPickerItem?, key: String) {
        guard let item else { return }
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let jpeg = image.jpegData(compressionQuality: 0.9) else { return }
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("\(key).jpg")
            do {
                try jpeg.write(to: url, options: .atomic)
                await MainActor.run {
                    UserDefaults.standard.set(url.path, forKey: key)
                    if key == "faxelPlayerPhotoPath" { playerBackground = "photo" }
                }
            } catch { }
        }
    }
}

struct HelpItem: Identifiable {
    let question: String
    let answer: String
    var id: String { question }
}

struct HelpView: View {
    private let items: [HelpItem] = [
        HelpItem(question: "Comment ajouter ma musique avec 3uTools ?",
                 answer: "Branchez l'iPhone, ouvrez 3uTools › Apps, choisissez Cinevo puis « Documents » (partage de fichiers), et glissez vos fichiers MP3, M4A, FLAC, WAV, MP4, MOV… Rouvrez Cinevo : ils apparaissent dans la Bibliothèque. iTunes et le Finder du Mac fonctionnent de la même façon."),
        HelpItem(question: "Comment ajouter des fichiers depuis l'iPhone ?",
                 answer: "Dans l'app Fichiers, copiez-les dans « Sur mon iPhone › Cinevo », ou touchez « Importer » dans Cinevo. Depuis une autre app, utilisez « Partager › Ouvrir avec Cinevo »."),
        HelpItem(question: "Comment télécharger une vidéo ou une musique ?",
                 answer: "Dans TikTok, YouTube, Instagram, Facebook…, touchez « Partager » puis « Copier le lien ». Dans Cinevo, onglet Télécharger, touchez « Coller », choisissez Vidéo ou Audio. Vous pouvez aussi chercher un titre dans l'onglet Rechercher › YouTube."),
        HelpItem(question: "Comment afficher des sous-titres ?",
                 answer: "Placez le fichier .srt ou .vtt à côté de la vidéo avec le même nom (Film.mp4 et Film.srt) : il est chargé tout seul. Sinon, dans le lecteur, touchez la bulle de sous-titres puis « Charger un fichier ». Les sous-titres intégrés à la vidéo apparaissent aussi dans ce menu."),
        HelpItem(question: "Comment regarder en paysage ?",
                 answer: "Les vidéos horizontales passent en paysage automatiquement. Touchez « Pivoter » pour changer, et le cadenas pour bloquer la rotation. Pincez l'image pour remplir l'écran, double-touchez à droite ou à gauche pour avancer ou reculer de 10 s, glissez à gauche pour la luminosité et à droite pour le volume."),
        HelpItem(question: "Comment cacher un fichier ?",
                 answer: "Touchez ⋯ puis « Mettre au Coffre ». Il n'apparaît plus que dans le Coffre, protégé par Face ID."),
        HelpItem(question: "Pourquoi un téléchargement échoue ?",
                 answer: "Le contenu est peut-être privé, supprimé, en direct ou protégé (DRM). Pour un contenu réservé aux abonnés, connectez-vous dans le Navigateur puis réessayez."),
    ]

    var body: some View {
        List {
            ForEach(items) { item in
                DisclosureGroup {
                    Text(L(item.answer))
                        .font(.system(size: 15))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 4)
                } label: {
                    Text(L(item.question))
                        .font(.system(size: 16, weight: .medium))
                }
                .tint(.brand)
            }
        }
        .dockClearance()
        .navigationTitle(L("Aide"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AboutView: View {
    @EnvironmentObject var model: AppModel

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.0"
    }

    private var engineText: String {
        if model.engineReady { return "Python " + (model.engineInfo["python"] ?? "") }
        return model.engineError == nil ? L("Démarrage…") : L("Erreur")
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image("Logo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 110, height: 110)
                        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                    Text(AppName.current)
                        .font(.system(size: 30, weight: .bold))
                    Text(L("Version {version}", ["version": version]))
                        .foregroundColor(.secondary)
                    Text(L("Votre musique et vos vidéos, partout, hors ligne."))
                        .font(.system(size: 16))
                    Text(L("par Faxel Kwadio"))
                        .font(.system(size: 14))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .listRowBackground(Color.clear)
            }
            Section {
                LabeledContent(L("Moteur"), value: engineText)
                LabeledContent("yt-dlp", value: model.engineInfo["ytdlp"] ?? "—")
                LabeledContent(L("JavaScript (YouTube)"), value: model.engineInfo["javascript"] == "1" ? "JavaScriptCore" : "—")
            } header: {
                Text(L("Moteur de téléchargement"))
            } footer: {
                if let error = model.engineError {
                    Text(error)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            Section {
                Text(L("Toutes les nouveautés et tous les correctifs, de la plus récente à la plus ancienne."))
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            } header: {
                Text(L("Historique des nouveautés"))
            }
            ChangeList(entries: Changelog.bundled)
        }
        .dockClearance()
        .navigationTitle(L("À propos"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
