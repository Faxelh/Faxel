import SwiftUI

/// Les raccourcis de l'écran d'accueil : l'utilisateur choisit lesquels afficher et dans quel ordre.
enum HomeShortcut: String, CaseIterable, Identifiable {
    case shuffle, favorites, resume, randomVideo, newest, series, compress, download, vault

    var id: String { rawValue }

    static let defaultRaw = "shuffle,favorites,resume,randomVideo"

    var title: String {
        switch self {
        case .shuffle: return L("Aléatoire")
        case .favorites: return L("Mes favoris")
        case .resume: return L("Reprendre")
        case .randomVideo: return L("Vidéo surprise")
        case .newest: return L("Dernier ajout")
        case .series: return L("Séries")
        case .compress: return L("Compresser")
        case .download: return L("Télécharger")
        case .vault: return L("Coffre")
        }
    }

    var detail: String {
        switch self {
        case .shuffle: return L("Mélange tous tes morceaux")
        case .favorites: return L("Mélange tes morceaux favoris")
        case .resume: return L("Reprend la dernière vidéo là où tu t'es arrêté")
        case .randomVideo: return L("Lance une vidéo au hasard")
        case .newest: return L("Lance le contenu ajouté en dernier")
        case .series: return L("Ouvre tes séries")
        case .compress: return L("Alléger une vidéo")
        case .download: return L("Ouvre l'écran de téléchargement")
        case .vault: return L("Ouvre le Coffre (Face ID)")
        }
    }

    var icon: String {
        switch self {
        case .shuffle: return "shuffle"
        case .favorites: return "heart.fill"
        case .resume: return "play.circle.fill"
        case .randomVideo: return "dice.fill"
        case .newest: return "sparkles"
        case .series: return "rectangle.stack.badge.play.fill"
        case .compress: return "arrow.down.right.and.arrow.up.left"
        case .download: return "arrow.down.circle.fill"
        case .vault: return "lock.fill"
        }
    }

    static func parse(_ raw: String) -> [HomeShortcut] {
        var seen = Set<HomeShortcut>()
        return raw.split(separator: ",").compactMap { HomeShortcut(rawValue: String($0)) }.filter { seen.insert($0).inserted }
    }

    static func encode(_ list: [HomeShortcut]) -> String {
        list.map { $0.rawValue }.joined(separator: ",")
    }
}

/// Réglages › Accueil › Raccourcis : afficher, masquer et réordonner.
struct HomeShortcutsEditor: View {
    @AppStorage("homeShortcuts") private var raw = HomeShortcut.defaultRaw

    private var shown: [HomeShortcut] { HomeShortcut.parse(raw) }
    private var hidden: [HomeShortcut] { HomeShortcut.allCases.filter { !shown.contains($0) } }

    var body: some View {
        List {
            Section {
                ForEach(shown) { item in
                    Label(item.title, systemImage: item.icon)
                }
                .onMove { source, destination in
                    var list = shown
                    list.move(fromOffsets: source, toOffset: destination)
                    raw = HomeShortcut.encode(list)
                }
                .onDelete { offsets in
                    var list = shown
                    list.remove(atOffsets: offsets)
                    raw = HomeShortcut.encode(list)
                }
                if shown.isEmpty {
                    Text(L("Aucun raccourci affiché."))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(L("Affichés"))
            } footer: {
                Text(L("Glisse les poignées pour changer l'ordre. Les raccourcis apparaissent sous le titre de l'accueil."))
            }
            if !hidden.isEmpty {
                Section(L("Disponibles")) {
                    ForEach(hidden) { item in
                        Button {
                            raw = HomeShortcut.encode(shown + [item])
                        } label: {
                            HStack {
                                Label(item.title, systemImage: item.icon)
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(Color.brand)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle(L("Raccourcis"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
