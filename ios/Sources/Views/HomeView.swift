import SwiftUI

private struct ConversionFolderGroup: Identifiable {
    let path: String
    let tracks: [Track]
    var id: String { path }
}

/// Onglet Accueil : écoutés récemment, ajoutés récemment, albums, vidéos,
/// playlists et artistes, comme la page d'accueil de Musique.
struct HomeView: View {
    private enum ToolSheet: Identifiable {
        case chooseVideo, convert(Track), compress, compressApp
        var id: String {
            switch self {
            case .chooseVideo: return "choose-video"
            case .compress: return "compress"
            case .compressApp: return "compress-app"
            case .convert(let track): return "convert-\(track.id)"
            }
        }
    }

    @EnvironmentObject var model: AppModel
    @EnvironmentObject var player: AudioPlayer
    @ObservedObject private var library = MediaLibrary.shared
    @State private var importing = false
    @State private var toolSheet: ToolSheet?
    @State private var conversionSearch = ""
    @State private var cachedConversionGroups: [ConversionFolderGroup] = []
    @State private var cachedConversionVideos: [Track] = []
    @State private var conversionSearchIndex: [String: String] = [:]
    @AppStorage("faxelProfileName") private var profileName = "Faxel"
    @AppStorage("faxelProfilePhotoPath") private var profilePhotoPath = ""
    @AppStorage("homeTitleSize") private var titleSize = 30.0
    @AppStorage("homeShortcuts") private var shortcutsRaw = HomeShortcut.defaultRaw

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 5 || hour >= 18 { return L("Bonsoir,") }
        if hour >= 12 { return L("Bon après-midi,") }
        return L("Bonjour,")
    }

    private var dateHeading: String {
        let formatter = DateFormatter()
        formatter.locale = Lang.locale
        formatter.dateFormat = "EEEE d MMMM"
        return formatter.string(from: Date()).uppercased(with: Lang.locale)
    }

    private var conversionVideos: [Track] {
        let query = conversionSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return cachedConversionVideos }
        let foldedQuery = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Lang.locale)
        return cachedConversionVideos.filter { conversionSearchIndex[$0.id]?.contains(foldedQuery) == true }
    }

    private var conversionVideoGroups: [ConversionFolderGroup] {
        let query = conversionSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return cachedConversionGroups }
        let foldedQuery = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Lang.locale)
        return cachedConversionGroups.compactMap { group in
            let tracks = group.tracks.filter { conversionSearchIndex[$0.id]?.contains(foldedQuery) == true }
            return tracks.isEmpty ? nil : ConversionFolderGroup(path: group.path, tracks: tracks)
        }
    }

    private func rebuildConversionIndex() {
        let videos = model.videos
        let grouped = Dictionary(grouping: videos) { $0.fileURL.deletingLastPathComponent().path }
        let groups = grouped.keys.sorted().map { path in
            let tracks = (grouped[path] ?? []).sorted {
                $0.fileURL.lastPathComponent.localizedStandardCompare($1.fileURL.lastPathComponent) == .orderedAscending
            }
            return ConversionFolderGroup(path: path, tracks: tracks)
        }
        cachedConversionGroups = groups
        cachedConversionVideos = groups.flatMap(\.tracks)
        conversionSearchIndex = Dictionary(cachedConversionVideos.map { track in
            let searchable = "\(track.title) \(track.fileURL.lastPathComponent) \(track.fileURL.deletingLastPathComponent().path)"
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Lang.locale)
            return (track.id, searchable)
        }, uniquingKeysWith: { _, newest in newest })
    }

    @ViewBuilder
    private var profileImage: some View {
        if let image = storedPhoto(profilePhotoPath) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Image("Logo").resizable().scaledToFill()
        }
    }

    /// Nom affiché : jamais vide, sans espaces superflus.
    private var displayName: String {
        let name = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Faxel" : name
    }

    private var welcomeHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text(dateHeading)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                VStack(alignment: .leading, spacing: 0) {
                    Text(greeting)
                        .font(.system(size: CGFloat(titleSize) * 0.62, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(displayName)
                        .font(.system(size: CGFloat(titleSize), weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.55)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            Button { model.showSearch = true } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 64, height: 64)
                    .background(Color(.secondarySystemBackground), in: Circle())
            }
            .buttonStyle(.plain)
            Button { model.tab = .settings } label: {
                profileImage
                    .frame(width: 72, height: 72)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.7), lineWidth: 2))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.top, 24)
        .padding(.bottom, 6)
    }

    var body: some View {
        NavigationStack(path: $model.homePath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    welcomeHeader
                    if let error = model.engineError {
                        EngineErrorCard(message: error)
                            .padding(.horizontal, 16)
                    }
                    quickActions
                    Button { toolSheet = .compress } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .background(Color.brand, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L("Compresser une vidéo"))
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(.primary)
                                Text(L("Créer une version plus légère sans remplacer l'original"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    spaceSuggestion
                    content
                }
                .padding(.vertical, 8)
                .padding(.bottom, 20)
            }
            .dockClearance()
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button {
                            toolSheet = .chooseVideo
                        } label: {
                            Label(L("Convertir une vidéo en audio"), systemImage: "waveform")
                        }
                        Button {
                            toolSheet = .compress
                        } label: {
                            Label(L("Compresser une vidéo"), systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                    } label: {
                        CircleIcon(systemName: "wrench.and.screwdriver")
                    }
                    .accessibilityLabel(L("Outils vidéo et audio"))
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        importing = true
                    } label: {
                        CircleIcon(systemName: "square.and.arrow.down")
                    }
                }
            }
            .refreshable {
                await MainActor.run { model.rescan(force: true) }
            }
            .onAppear { rebuildConversionIndex() }
            .onChange(of: model.tracks) { _ in rebuildConversionIndex() }
            .libraryDestinations()
            .importer(isPresented: $importing)
            .sheet(item: $toolSheet) { sheet in
                switch sheet {
                case .chooseVideo:
                    NavigationStack {
                        List {
                            if !conversionSearch.isEmpty {
                                Section(L("Résultats de recherche")) {
                                    ForEach(conversionVideos) { track in conversionVideoRow(track) }
                                }
                            } else if conversionVideoGroups.isEmpty {
                                Text(L("Aucune vidéo disponible dans la bibliothèque."))
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(conversionVideoGroups) { group in
                                    let folderURL = URL(fileURLWithPath: group.path, isDirectory: true)
                                    let parentName = folderURL.deletingLastPathComponent().lastPathComponent
                                    DisclosureGroup {
                                        ForEach(group.tracks) { track in conversionVideoRow(track) }
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Label(folderURL.lastPathComponent, systemImage: "folder.fill")
                                                .font(.system(size: 15, weight: .semibold))
                                            if !parentName.isEmpty, parentName != "/" {
                                                Text("…/\(parentName)/\(folderURL.lastPathComponent)")
                                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            Text(L("{count} vidéos", ["count": "\(group.tracks.count)"]))
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                        .searchable(text: $conversionSearch, prompt: L("Rechercher une vidéo ou un dossier"))
                        .navigationTitle(L("Choisir une vidéo"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) {
                            Button(L("Fermer")) { conversionSearch = ""; toolSheet = nil }
                        } }
                    }
                case .convert(let track):
                    VideoAudioConversionView(track: track).environmentObject(model)
                case .compress:
                    CompressionView().environmentObject(model)
                case .compressApp:
                    CompressionView(startOnApp: true).environmentObject(model)
                }
            }
        }
    }

    /// Vidéos de l'app qui prennent le plus de place et qu'on peut alléger.
    private var heavyVideos: [Track] {
        model.videos.filter { ($0.filesize ?? 0) > 150_000_000 }
    }

    @ViewBuilder
    private var spaceSuggestion: some View {
        let heavy = heavyVideos
        if !heavy.isEmpty {
            let total = heavy.reduce(0) { $0 + ($1.filesize ?? 0) }
            Button { toolSheet = .compressApp } label: {
                HStack(spacing: 12) {
                    Image(systemName: "externaldrive.badge.minus")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.orange)
                        .frame(width: 42, height: 42)
                        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("Libérer de l'espace"))
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.primary)
                        Text(L("{count} vidéo(s) de plus de 150 Mo · {size}", ["count": "\(heavy.count)", "size": Fmt.size(total)]))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
        }
    }

    /// Vidéos commencées, la dernière regardée d'abord.
    private struct ResumeItem: Identifiable {
        let track: Track
        let progress: Double
        var id: String { track.id }
    }

    private var continueWatching: [ResumeItem] {
        let positions = VideoPlayerModel.allSavedPositions
        guard !positions.isEmpty else { return [] }
        let last = UserDefaults.standard.string(forKey: "lastVideoPath")
        var list: [ResumeItem] = []
        for track in model.videos {
            guard let position = positions[track.path], position > 5,
                  let duration = library.duration(track), duration > 0 else { continue }
            list.append(ResumeItem(track: track, progress: min(position / duration, 1)))
        }
        list.sort { ($0.track.path == last ? 1 : 0) > ($1.track.path == last ? 1 : 0) }
        return Array(list.prefix(10))
    }

    private var quickActions: some View {
        let list = HomeShortcut.parse(shortcutsRaw)
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                Button {
                    run(item)
                } label: {
                    Label(item.title, systemImage: item.icon)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .buttonStyle(PrimaryButtonStyle(filled: index == 0))
                .disabled(!enabled(item))
            }
        }
        .padding(.horizontal, 16)
    }

    private func enabled(_ item: HomeShortcut) -> Bool {
        switch item {
        case .shuffle: return !model.songs.isEmpty
        case .favorites: return model.favoriteTracks.contains { $0.isAudio }
        case .resume: return lastVideo != nil
        case .randomVideo: return !model.videos.isEmpty
        case .newest: return !model.recentlyAdded.isEmpty
        default: return true
        }
    }

    private var lastVideo: Track? {
        guard let path = UserDefaults.standard.string(forKey: "lastVideoPath") else { return nil }
        return model.videos.first { $0.path == path }
    }

    private func run(_ item: HomeShortcut) {
        switch item {
        case .shuffle:
            model.shuffle(model.songs)
        case .favorites:
            model.shuffle(model.favoriteTracks.filter { $0.isAudio })
        case .resume:
            if let track = lastVideo { model.play([track], start: 0) }
        case .randomVideo:
            if let track = model.videos.randomElement() { model.play([track], start: 0) }
        case .newest:
            if let track = model.recentlyAdded.first { model.play([track], start: 0) }
        case .series:
            model.tab = .library
            model.libraryPath = [.series]
        case .compress:
            toolSheet = .compress
        case .download:
            model.tab = .download
        case .vault:
            model.openVault()
        }
    }

    private func conversionVideoRow(_ track: Track) -> some View {
        Button {
            conversionSearch = ""
            toolSheet = .convert(track)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "video.fill").foregroundStyle(Color.brand).frame(width: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).foregroundStyle(.primary).lineLimit(2)
                    Text(track.fileURL.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var content: some View {
        let songs = model.songs
        let videos = model.videos
        if songs.isEmpty && videos.isEmpty {
            if model.libraryLoaded || model.engineError != nil {
                AddMusicCard(importing: $importing)
                    .padding(.horizontal, 16)
            } else {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 40)
            }
        } else {
            let resume = continueWatching
            if !resume.isEmpty {
                shelf(L("Continuer à regarder"), route: nil) {
                    ForEach(resume) { item in
                        Button {
                            model.play([item.track], start: 0)
                        } label: {
                            VideoTile(track: item.track, width: 230, progress: item.progress)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            let recentPlayed = player.recent.compactMap { path in songs.first { $0.path == path } }
            if !recentPlayed.isEmpty {
                shelf(L("Écoutés récemment"), route: nil) {
                    ForEach(Array(recentPlayed.prefix(15).enumerated()), id: \.element.id) { index, track in
                        Button {
                            model.play(Array(recentPlayed.prefix(15)), start: index)
                        } label: {
                            CoverTile(title: library.title(track), subtitle: library.artist(track),
                                      artwork: library.artwork(track), seed: track.id, size: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            let added = songs.sorted { $0.addedDate > $1.addedDate }
            if !added.isEmpty {
                shelf(L("Musique ajoutée récemment"), route: .songs) {
                    ForEach(Array(added.prefix(15).enumerated()), id: \.element.id) { index, track in
                        Button {
                            model.play(Array(added.prefix(15)), start: index)
                        } label: {
                            CoverTile(title: library.title(track), subtitle: library.artist(track),
                                      artwork: library.artwork(track), seed: track.id, size: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            let recentVideos = videos.sorted { $0.addedDate > $1.addedDate }
            if !recentVideos.isEmpty {
                shelf(L("Vidéos"), route: .videos) {
                    ForEach(Array(recentVideos.prefix(12).enumerated()), id: \.element.id) { index, track in
                        Button {
                            model.play(recentVideos, start: index)
                        } label: {
                            VideoTile(track: track, width: 230)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            let albums = library.albums(songs)
            if !albums.isEmpty {
                shelf(L("Albums"), route: .albums) {
                    ForEach(albums.prefix(15)) { album in
                        NavigationLink(value: LibraryRoute.album(album.id)) {
                            CoverTile(title: album.name, subtitle: album.subtitle, artwork: album.artwork,
                                      seed: album.id, icon: "square.stack.fill", size: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !model.playlists.isEmpty {
                shelf(L("Mes playlists"), route: .playlists) {
                    ForEach(model.playlists) { playlist in
                        NavigationLink(value: LibraryRoute.playlist(playlist.id)) {
                            CoverTile(title: playlist.name,
                                      subtitle: L("{count} élément(s)", ["count": "\(playlist.items.count)"]),
                                      artwork: playlist.items.lazy.compactMap { library.artwork($0) }.first,
                                      seed: playlist.id, icon: "music.note.list", size: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            let artists = library.artists(songs)
            if artists.count > 1 {
                shelf(L("Artistes"), route: .artists) {
                    ForEach(artists.prefix(15)) { artist in
                        NavigationLink(value: LibraryRoute.artist(artist.id)) {
                            CoverTile(title: artist.name, subtitle: "", artwork: artist.artwork, seed: artist.id,
                                      icon: "music.mic", size: 110, round: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func shelf<Items: View>(_ title: String, route: LibraryRoute?,
                                    @ViewBuilder items: () -> Items) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let route = route {
                NavigationLink(value: route) {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(.primary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
            } else {
                Text(title)
                    .font(.system(size: 22, weight: .bold))
                    .padding(.horizontal, 16)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    items()
                }
                .padding(.horizontal, 16)
            }
        }
    }
}
