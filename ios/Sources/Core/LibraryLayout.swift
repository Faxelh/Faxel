import SwiftUI

/// Les entrées de la Bibliothèque : l'utilisateur peut en masquer, les réordonner, et créer de nouveaux éléments.
enum LibraryItem: String, CaseIterable, Identifiable {
    case playlists, artists, albums, songs, videos, series, virtualFolders, downloads, favorites, files, vault

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playlists: return L("Playlists")
        case .artists: return L("Artistes")
        case .albums: return L("Albums")
        case .songs: return L("Morceaux")
        case .videos: return L("Vidéos")
        case .series: return L("Séries")
        case .virtualFolders: return L("Dossiers virtuels")
        case .downloads: return L("Téléchargés")
        case .favorites: return L("Favoris")
        case .files: return L("Fichiers")
        case .vault: return L("Coffre")
        }
    }

    var icon: String {
        switch self {
        case .playlists: return "music.note.list"
        case .artists: return "music.mic"
        case .albums: return "square.stack.fill"
        case .songs: return "music.note"
        case .videos: return "film.fill"
        case .series: return "rectangle.stack.badge.play.fill"
        case .virtualFolders: return "folder.fill.badge.gearshape"
        case .downloads: return "arrow.down.circle.fill"
        case .favorites: return "heart.fill"
        case .files: return "folder.fill"
        case .vault: return "lock.fill"
        }
    }

    /// Ordre enregistré (« playlists,songs,… »), les entrées nouvelles venant à la fin.
    static func ordered(_ raw: String) -> [LibraryItem] {
        var seen = Set<LibraryItem>()
        var list = raw.split(separator: ",").compactMap { LibraryItem(rawValue: String($0)) }.filter { seen.insert($0).inserted }
        for item in allCases where !seen.contains(item) { list.append(item) }
        return list
    }

    static func hidden(_ raw: String) -> Set<LibraryItem> {
        Set(raw.split(separator: ",").compactMap { LibraryItem(rawValue: String($0)) })
    }

    static func encode(_ items: [LibraryItem]) -> String {
        items.map { $0.rawValue }.joined(separator: ",")
    }
}

/// Personnaliser la Bibliothèque : afficher / masquer, déplacer, et créer playlists et dossiers.
struct LibraryCustomizeView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("libraryOrder") private var orderRaw = ""
    @AppStorage("libraryHidden") private var hiddenRaw = ""
    @ObservedObject private var virtualFolders = VirtualFolderStore.shared
    @State private var creatingPlaylist = false
    @State private var creatingFolder = false
    @State private var newName = ""

    private var order: [LibraryItem] { LibraryItem.ordered(orderRaw) }
    private var hidden: Set<LibraryItem> { LibraryItem.hidden(hiddenRaw) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(order) { item in
                        HStack {
                            Label(item.title, systemImage: item.icon)
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { !hidden.contains(item) },
                                set: { visible in
                                    var set = hidden
                                    if visible { set.remove(item) } else { set.insert(item) }
                                    hiddenRaw = LibraryItem.encode(Array(set))
                                }
                            ))
                            .labelsHidden()
                        }
                    }
                    .onMove { source, destination in
                        var list = order
                        list.move(fromOffsets: source, toOffset: destination)
                        orderRaw = LibraryItem.encode(list)
                    }
                } header: {
                    Text(L("Éléments de la bibliothèque"))
                } footer: {
                    Text(L("Masquer un élément ne supprime aucun fichier. Glisse les poignées pour changer l'ordre."))
                }
                Section(L("Créer")) {
                    Button {
                        newName = ""
                        creatingPlaylist = true
                    } label: { Label(L("Nouvelle playlist"), systemImage: "music.note.list") }
                    Button {
                        newName = ""
                        creatingFolder = true
                    } label: { Label(L("Nouveau dossier virtuel"), systemImage: "folder.badge.plus") }
                }
                Section {
                    Button(role: .destructive) {
                        orderRaw = ""
                        hiddenRaw = ""
                    } label: { Label(L("Rétablir la disposition d'origine"), systemImage: "arrow.counterclockwise") }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(L("Personnaliser"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("OK")) { dismiss() } } }
            .alert(L("Nouvelle playlist"), isPresented: $creatingPlaylist) {
                TextField(L("Nom de la playlist"), text: $newName)
                Button(L("Annuler"), role: .cancel) {}
                Button(L("Créer")) {
                    model.createPlaylist(newName) { uid in
                        dismiss()
                        model.libraryPath = [.playlist(uid)]
                    }
                }
            }
            .alert(L("Nouveau dossier virtuel"), isPresented: $creatingFolder) {
                TextField(L("Nom du dossier"), text: $newName)
                Button(L("Annuler"), role: .cancel) {}
                Button(L("Créer")) {
                    let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        let folder = virtualFolders.create(clean)
                        dismiss()
                        model.libraryPath = [.virtualFolder(folder.id)]
                    }
                }
            }
        }
    }
}
