import SwiftUI

/// Un épisode d'une série : la vidéo, sa saison et son numéro.
struct SeriesEpisode: Identifiable {
    let track: Track
    let season: Int
    let episode: Int
    var id: String { track.id }
}

/// Une série : ses épisodes, rangés par saison puis par numéro.
struct SeriesGroup: Identifiable {
    let id: String
    let name: String
    let episodes: [SeriesEpisode]

    var tracks: [Track] { episodes.map { $0.track } }
    var seasons: [Int] { Array(Set(episodes.map { $0.season })).sorted() }

    func episodes(in season: Int) -> [SeriesEpisode] {
        episodes.filter { $0.season == season }
    }
}

/// Reconnaît les séries d'après le nom des fichiers (S02E05, 1x05, Saison 2 Épisode 5…) et garde
/// les réglages manuels : série choisie, saison et numéro corrigés, épisodes vus.
final class SeriesStore: ObservableObject {
    static let shared = SeriesStore()

    /// Réglage manuel d'une vidéo. `series == ""` : la vidéo n'appartient à aucune série.
    struct Override: Codable, Equatable {
        var series: String?
        var season: Int?
        var episode: Int?
    }

    @Published private(set) var overrides: [String: Override] = [:]
    @Published private(set) var watched: Set<String> = []

    private let overridesKey = "seriesOverrides"
    private let watchedKey = "seriesWatched"
    private var parseCache: [String: Parsed?] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: overridesKey),
           let saved = try? JSONDecoder().decode([String: Override].self, from: data) {
            overrides = saved
        }
        watched = Set(UserDefaults.standard.stringArray(forKey: watchedKey) ?? [])
        intros = UserDefaults.standard.dictionary(forKey: introsKey) as? [String: [Double]] ?? [:]
    }

    private func saveOverrides() {
        if let data = try? JSONEncoder().encode(overrides) {
            UserDefaults.standard.set(data, forKey: overridesKey)
        }
    }

    // MARK: - Générique d'ouverture (« Passer l'intro »)

    private let introsKey = "seriesIntros"

    /// Début et fin du générique, en secondes, par série.
    @Published private(set) var intros: [String: [Double]] = [:]

    /// Mémorise le générique d'une série : le bouton « Passer l'intro » apparaît
    /// au même endroit sur tous les épisodes suivants.
    func setIntro(series: String, start: Double, end: Double) {
        guard end > start else { return }
        intros[SeriesStore.key(series)] = [start, end]
        UserDefaults.standard.set(intros, forKey: introsKey)
    }

    func intro(for series: String) -> (start: Double, end: Double)? {
        guard let values = intros[SeriesStore.key(series)], values.count == 2 else { return nil }
        return (values[0], values[1])
    }

    func forgetIntro(series: String) {
        intros.removeValue(forKey: SeriesStore.key(series))
        UserDefaults.standard.set(intros, forKey: introsKey)
    }

    /// Le nom de la série d'un fichier, s'il en a une.
    func seriesName(forFileNamed name: String) -> String? {
        guard let found = SeriesStore.parse(name), !found.name.isEmpty else { return nil }
        return found.name
    }

    // MARK: - Épisodes vus

    func markWatched(_ path: String) {
        guard !watched.contains(path) else { return }
        watched.insert(path)
        UserDefaults.standard.set(Array(watched), forKey: watchedKey)
    }

    func isWatched(_ track: Track) -> Bool { watched.contains(track.path) }

    // MARK: - Réglages manuels

    /// Range ces vidéos dans la série `name` (créée si elle n'existe pas).
    func assign(_ tracks: [Track], to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let ordered = tracks.sorted {
            $0.fileURL.lastPathComponent.localizedStandardCompare($1.fileURL.lastPathComponent) == .orderedAscending
        }
        var next = 1
        for track in ordered {
            var value = overrides[track.path] ?? Override()
            value.series = clean
            if let parsed = SeriesStore.parse(track.fileURL.deletingPathExtension().lastPathComponent) {
                value.season = value.season ?? parsed.season
                value.episode = value.episode ?? parsed.episode
            } else {
                value.season = value.season ?? 1
                if value.episode == nil {
                    value.episode = next
                }
            }
            next = (value.episode ?? next) + 1
            overrides[track.path] = value
        }
        saveOverrides()
        objectWillChange.send()
    }

    /// Retire ces vidéos de toute série (même reconnue automatiquement).
    func remove(_ tracks: [Track]) {
        for track in tracks {
            var value = overrides[track.path] ?? Override()
            value.series = ""
            overrides[track.path] = value
        }
        saveOverrides()
        objectWillChange.send()
    }

    func setNumbers(_ track: Track, season: Int, episode: Int) {
        var value = overrides[track.path] ?? Override()
        value.season = max(0, season)
        value.episode = max(0, episode)
        overrides[track.path] = value
        saveOverrides()
        objectWillChange.send()
    }

    func rename(_ group: SeriesGroup, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        for episode in group.episodes {
            var value = overrides[episode.track.path] ?? Override()
            value.series = clean
            value.season = value.season ?? episode.season
            value.episode = value.episode ?? episode.episode
            overrides[episode.track.path] = value
        }
        saveOverrides()
        objectWillChange.send()
    }

    // MARK: - Reconnaissance par le nom

    struct Parsed {
        let name: String
        let season: Int
        let episode: Int
    }

    private static let patterns: [(NSRegularExpression, Bool)] = {
        let separators = "[ ._\\-–]"
        let list: [(String, Bool)] = [
            ("^(.*?)\(separators)*s(\\d{1,2})\(separators)?e(\\d{1,3})(?![0-9])", true),
            ("^(.*?)\(separators)+(\\d{1,2})x(\\d{2,3})(?![0-9])", true),
            ("^(.*?)\(separators)*(?:saison|season|staffel|temporada)\(separators)*(\\d{1,2}).*?(?:épisode|episode|episodio|folge|ep|e)\(separators)*(\\d{1,3})(?![0-9])", true),
            ("^(.*?)\(separators)+(?:épisode|episode|episodio|folge|ep)\(separators)*(\\d{1,3})(?![0-9])", false),
        ]
        return list.compactMap { pattern, withSeason in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            return (regex, withSeason)
        }
    }()

    /// « Power Book II_ Ghost_S03E01_Titre » → série « Power Book II: Ghost », saison 3, épisode 1.
    static func parse(_ fileName: String) -> Parsed? {
        for (regex, withSeason) in patterns {
            let range = NSRange(fileName.startIndex..., in: fileName)
            guard let match = regex.firstMatch(in: fileName, range: range),
                  let nameRange = Range(match.range(at: 1), in: fileName) else { continue }
            let season: Int
            let episode: Int
            if withSeason {
                guard let seasonRange = Range(match.range(at: 2), in: fileName),
                      let episodeRange = Range(match.range(at: 3), in: fileName),
                      let seasonValue = Int(fileName[seasonRange]), let episodeValue = Int(fileName[episodeRange]) else { continue }
                season = seasonValue
                episode = episodeValue
            } else {
                guard let episodeRange = Range(match.range(at: 2), in: fileName),
                      let episodeValue = Int(fileName[episodeRange]) else { continue }
                season = 1
                episode = episodeValue
            }
            return Parsed(name: cleanName(String(fileName[nameRange])), season: season, episode: episode)
        }
        return nil
    }

    private static func cleanName(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "_ ", with: ": ")
        text = text.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ")
        while text.contains("  ") { text = text.replacingOccurrences(of: "  ", with: " ") }
        let trimSet = CharacterSet(charactersIn: " -–:")
        return text.trimmingCharacters(in: trimSet)
    }

    static func key(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private func parsed(_ track: Track) -> Parsed? {
        if let cached = parseCache[track.path] { return cached }
        var found = SeriesStore.parse(track.fileURL.deletingPathExtension().lastPathComponent)
        if let value = found, value.name.isEmpty {
            // « S01E02 - Titre.mp4 » sans nom de série : on prend le nom du dossier.
            let folder = track.fileURL.deletingLastPathComponent().lastPathComponent
            let name = SeriesStore.cleanName(folder)
            found = name.isEmpty || ["videos", "vidéos", "documents"].contains(name.lowercased()) ? nil
                : Parsed(name: name, season: value.season, episode: value.episode)
        }
        parseCache[track.path] = .some(found)
        return found
    }

    /// Toutes les séries des vidéos données : celles reconnues (au moins 2 épisodes) et celles faites à la main.
    func groups(from videos: [Track]) -> [SeriesGroup] {
        var buckets: [String: [SeriesEpisode]] = [:]
        var names: [String: [String: Int]] = [:]
        var manualKeys: Set<String> = []
        for track in videos where !track.isFolder && !track.isAudio {
            let override = overrides[track.path]
            if override?.series == "" { continue }
            let auto = parsed(track)
            let name: String
            var manual = false
            if let chosen = override?.series, !chosen.isEmpty {
                name = chosen
                manual = true
            } else if let auto = auto {
                name = auto.name
            } else {
                continue
            }
            let season = override?.season ?? auto?.season ?? 1
            let episode = override?.episode ?? auto?.episode ?? 0
            let id = SeriesStore.key(name)
            guard !id.isEmpty else { continue }
            buckets[id, default: []].append(SeriesEpisode(track: track, season: season, episode: episode))
            names[id, default: [:]][name, default: 0] += 1
            if manual { manualKeys.insert(id) }
        }
        var result: [SeriesGroup] = []
        for (id, episodes) in buckets {
            guard episodes.count >= 2 || manualKeys.contains(id) else { continue }
            let title = names[id]?.max { $0.value < $1.value }?.key ?? id
            let sorted = episodes.sorted { first, second in
                if first.season != second.season { return first.season < second.season }
                if first.episode != second.episode { return first.episode < second.episode }
                return first.track.fileURL.lastPathComponent.localizedStandardCompare(second.track.fileURL.lastPathComponent)
                    == .orderedAscending
            }
            result.append(SeriesGroup(id: id, name: title, episodes: sorted))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Écrans

/// Liste des séries (Bibliothèque › Séries).
struct SeriesView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = SeriesStore.shared

    var body: some View {
        let groups = store.groups(from: model.videos)
        ScrollView {
            if groups.isEmpty {
                EmptyState(icon: "rectangle.stack.badge.play", title: L("Aucune série"),
                           subtitle: L("Les vidéos nommées S01E01, S02E05… sont rangées toutes seules. Tu peux aussi choisir des vidéos et les ranger dans une série."))
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)],
                          alignment: .leading, spacing: 18) {
                    ForEach(groups) { group in
                        NavigationLink(value: LibraryRoute.seriesDetail(group.id)) {
                            SeriesCard(group: group)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
        }
        .dockClearance()
        .navigationTitle(L("Séries"))
    }
}

/// Affiche d'une série : image du premier épisode, nom, nombre de saisons et d'épisodes.
struct SeriesCard: View {
    let group: SeriesGroup

    private var summary: String {
        let seasons = group.seasons.count
        let episodes = group.episodes.count
        if seasons > 1 {
            return L("{seasons} saisons · {episodes} épisodes", ["seasons": "\(seasons)", "episodes": "\(episodes)"])
        }
        return L("{episodes} épisode(s)", ["episodes": "\(episodes)"])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let first = group.episodes.first {
                TrackArtwork(track: first.track, width: nil, height: 120, radius: 12)
            }
            Text(group.name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(summary)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
        }
    }
}

/// Bande de séries en haut de la liste des vidéos.
struct SeriesStrip: View {
    let groups: [SeriesGroup]
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                model.libraryPath.append(.series)
            } label: {
                HStack(spacing: 4) {
                    Text(L("Séries"))
                        .font(.system(size: 20, weight: .bold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.secondary)
                }
                .foregroundColor(.primary)
                .padding(.horizontal, 16)
            }
            .buttonStyle(.plain)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(groups) { group in
                        NavigationLink(value: LibraryRoute.seriesDetail(group.id)) {
                            SeriesCard(group: group)
                                .frame(width: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 10)
    }
}

/// Une série : lecture, saisons, épisodes (avec progression), réglages manuels.
struct SeriesDetailView: View {
    let id: String
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = SeriesStore.shared
    @ObservedObject private var library = MediaLibrary.shared
    @State private var season: Int?
    @State private var renaming = false
    @State private var newName = ""
    @State private var editing: SeriesEpisode?
    @State private var selectedID: String?
    @State private var searchingIntro = false
    @State private var introMessage: String?

    var body: some View {
        if let group = store.groups(from: model.videos).first(where: { $0.id == id }) {
            content(group)
        } else {
            EmptyState(icon: "rectangle.stack", title: L("Série introuvable"))
        }
    }

    private func positionFraction(_ track: Track) -> Double? {
        guard let position = VideoPlayerModel.savedPosition(forPath: track.path),
              let total = library.duration(track), total > 0 else { return nil }
        return min(1, position / total)
    }

    /// Le prochain épisode à regarder : celui en cours, sinon le premier pas encore vu.
    private func nextEpisode(_ group: SeriesGroup) -> Int {
        if let index = group.episodes.firstIndex(where: { positionFraction($0.track) != nil }) { return index }
        if let index = group.episodes.firstIndex(where: { !store.isWatched($0.track) }) { return index }
        return 0
    }

    private func content(_ group: SeriesGroup) -> some View {
        let seasons = group.seasons
        let selected = season.flatMap { seasons.contains($0) ? $0 : nil } ?? seasons.first ?? 1
        let shown = group.episodes(in: selected)
        // L'épisode mis en avant : celui qu'on a touché dans la liste, sinon le premier de la saison.
        let hero = shown.first(where: { $0.id == selectedID }) ?? shown.first ?? group.episodes[0]
        let heroIndex = group.episodes.firstIndex(where: { $0.id == hero.id }) ?? 0
        return List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    TrackArtwork(track: hero.track, width: nil, height: 190, radius: 14)
                        .id(hero.id)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(hero.episode > 0
                             ? L("Saison {s} · Épisode {n}", ["s": "\(hero.season)", "n": "\(hero.episode)"])
                             : L("Saison {n}", ["n": "\(hero.season)"]))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.secondary)
                        Text(library.title(hero.track))
                            .font(.system(size: 18, weight: .bold))
                            .lineLimit(3)
                    }
                    Button {
                        model.play(group.tracks, start: heroIndex)
                    } label: {
                        Label(positionFraction(hero.track) != nil ? L("Reprendre") : L("Lecture"),
                              systemImage: "play.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.brand))
                            .foregroundColor(.white)
                    }
                    .buttonStyle(.plain)
                    Text(L("{seasons} saison(s) · {episodes} épisode(s)",
                           ["seasons": "\(seasons.count)", "episodes": "\(group.episodes.count)"]))
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .listRowSeparator(.hidden)
            }
            if seasons.count > 1 {
                Section {
                    Picker(L("Saison"), selection: Binding(get: { selected }, set: { season = $0; selectedID = nil })) {
                        ForEach(seasons, id: \.self) { value in
                            Text(value == 0 ? L("Spéciaux") : L("Saison {n}", ["n": "\(value)"])).tag(value)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
            Section {
                ForEach(shown) { entry in
                    episodeRow(entry, group: group)
                }
            }
        }
        .dockClearance()
        .listStyle(.insetGrouped)
        .navigationTitle(group.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        newName = group.name
                        renaming = true
                    } label: {
                        Label(L("Renommer la série"), systemImage: "pencil")
                    }
                    Button {
                        findIntro(group)
                    } label: {
                        Label(L("Chercher l'intro automatiquement"), systemImage: "wand.and.stars")
                    }
                    .disabled(searchingIntro || group.episodes.count < 2)
                    if let intro = store.intro(for: group.name) {
                        Button(role: .destructive) {
                            store.forgetIntro(series: group.name)
                        } label: {
                            Label(L("Oublier l'intro ({a} → {b})",
                                    ["a": Fmt.clock(intro.start), "b": Fmt.clock(intro.end)]),
                                  systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: searchingIntro ? "hourglass" : "ellipsis.circle")
                }
            }
        }
        .alert(L("Intro de la série"), isPresented: Binding(
            get: { introMessage != nil },
            set: { if !$0 { introMessage = nil } }
        )) {
            Button(L("Fermer"), role: .cancel) { introMessage = nil }
        } message: {
            Text(introMessage ?? "")
        }
        .alert(L("Renommer la série"), isPresented: $renaming) {
            TextField(L("Nom de la série"), text: $newName)
            Button(L("Renommer")) { store.rename(group, to: newName) }
            Button(L("Annuler"), role: .cancel) {}
        }
        .sheet(item: $editing) { entry in
            EpisodeNumbersSheet(entry: entry)
        }
    }

    /// Compare deux épisodes pour retrouver le générique commun, sans rien demander à l'utilisateur.
    private func findIntro(_ group: SeriesGroup) {
        let files = group.episodes.map { $0.track.fileURL }
        guard files.count >= 2 else { return }
        searchingIntro = true
        let name = group.name
        DispatchQueue.global(qos: .userInitiated).async {
            var found: (start: Double, end: Double)?
            // On essaie quelques couples : si deux épisodes sont trop abîmés, les suivants prennent le relais.
            for pair in 0..<min(3, files.count - 1) {
                if let intro = IntroFinder.common(between: files[pair], and: files[pair + 1]) {
                    found = intro
                    break
                }
            }
            DispatchQueue.main.async {
                searchingIntro = false
                if let intro = found {
                    SeriesStore.shared.setIntro(series: name, start: intro.start, end: intro.end)
                    introMessage = L("Intro trouvée : de {a} à {b}. Le bouton « Passer l'intro » apparaîtra pendant la lecture.",
                                     ["a": Fmt.clock(intro.start), "b": Fmt.clock(intro.end)])
                } else {
                    introMessage = L("Aucune intro commune trouvée. Vous pouvez la marquer à la main pendant la lecture.")
                }
            }
        }
    }

    private func episodeRow(_ entry: SeriesEpisode, group: SeriesGroup) -> some View {
        let fraction = positionFraction(entry.track)
        let watched = store.isWatched(entry.track) && fraction == nil
        let isSelected = entry.id == selectedID
        return HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { selectedID = entry.id }
            } label: {
                HStack(spacing: 12) {
                    TrackArtwork(track: entry.track, width: 96, height: 54, radius: 8)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.episode > 0 ? L("Épisode {n}", ["n": "\(entry.episode)"]) : L("Épisode"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(isSelected ? Color.brand : .secondary)
                        Text(library.title(entry.track))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if let fraction = fraction {
                            ProgressView(value: fraction)
                                .tint(Color.brand)
                        } else {
                            let time = Fmt.duration(library.duration(entry.track))
                            if !time.isEmpty {
                                Text(time).font(.system(size: 12)).foregroundColor(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    if watched {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(Color.brand)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                if let index = group.episodes.firstIndex(where: { $0.id == entry.id }) {
                    model.play(group.tracks, start: index)
                }
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 30))
                    .foregroundColor(Color.brand)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Lecture"))
        }
        .listRowBackground(isSelected ? Color.brand.opacity(0.14) : nil)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu {
            Button {
                editing = entry
            } label: { Label(L("Saison et numéro…"), systemImage: "number") }
            Button(role: .destructive) {
                store.remove([entry.track])
            } label: { Label(L("Retirer de la série"), systemImage: "minus.circle") }
        }
    }
}

/// Corrige la saison et le numéro d'un épisode.
struct EpisodeNumbersSheet: View {
    let entry: SeriesEpisode
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = SeriesStore.shared
    @State private var season: Int
    @State private var episode: Int

    init(entry: SeriesEpisode) {
        self.entry = entry
        _season = State(initialValue: entry.season)
        _episode = State(initialValue: entry.episode)
    }

    var body: some View {
        NavigationStack {
            Form {
                Stepper(value: $season, in: 0...99) {
                    Text(L("Saison {n}", ["n": "\(season)"]))
                }
                Stepper(value: $episode, in: 0...999) {
                    Text(L("Épisode {n}", ["n": "\(episode)"]))
                }
            }
            .navigationTitle(L("Saison et numéro"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Annuler")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("OK")) {
                        store.setNumbers(entry.track, season: season, episode: episode)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.height(260)])
    }
}

/// Ranger des vidéos choisies dans une série existante ou nouvelle.
struct SeriesAssignSheet: View {
    let tracks: [Track]
    let done: () -> Void
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = SeriesStore.shared
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(L("Nouvelle série")) {
                    TextField(L("Nom de la série"), text: $name)
                    Button {
                        store.assign(tracks, to: name)
                        finish()
                    } label: { Label(L("Créer et ranger {count} vidéo(s)", ["count": "\(tracks.count)"]), systemImage: "plus.rectangle.on.folder") }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                let groups = store.groups(from: model.videos)
                if !groups.isEmpty {
                    Section(L("Séries existantes")) {
                        ForEach(groups) { group in
                            Button {
                                store.assign(tracks, to: group.name)
                                finish()
                            } label: {
                                HStack {
                                    Text(group.name).foregroundColor(.primary)
                                    Spacer()
                                    Text("\(group.episodes.count)").foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button(role: .destructive) {
                        store.remove(tracks)
                        finish()
                    } label: { Label(L("Retirer de leur série"), systemImage: "minus.circle") }
                }
            }
            .navigationTitle(L("Ranger dans une série"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Annuler")) { dismiss() } }
            }
        }
    }

    private func finish() {
        dismiss()
        done()
    }
}
