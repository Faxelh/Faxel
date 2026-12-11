import SwiftUI

/// Fait le ménage dans la bibliothèque : fichiers en double, fichiers vides ou
/// abîmés, et gros fichiers jamais ouverts. Rien n'est supprimé sans confirmation.
struct CleanupView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var library = MediaLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    @State private var confirming = false

    private struct Finding: Identifiable {
        let id: String
        let title: String
        let detail: String
        let tracks: [Track]
    }

    /// Fichiers qui portent le même nom et la même taille : très probablement le même contenu.
    private var duplicates: [Finding] {
        var groups: [String: [Track]] = [:]
        for track in model.tracks where track.exists && !track.isFolder {
            let name = (library.title(track)).lowercased().trimmingCharacters(in: .whitespaces)
            let size = Int((track.filesize ?? 0) / 1024)
            guard size > 0, !name.isEmpty else { continue }
            groups["\(name)|\(size)", default: []].append(track)
        }
        return groups.values.filter { $0.count > 1 }.map { list in
            let sorted = list.sorted { $0.addedDate < $1.addedDate }
            return Finding(id: "dup-" + (sorted.first?.id ?? UUID().uuidString),
                           title: library.title(sorted[0]),
                           detail: L("{count} copies · {size}", ["count": "\(sorted.count)",
                                                                 "size": Fmt.size(sorted[0].filesize ?? 0)]),
                           tracks: Array(sorted.dropFirst()))
        }
    }

    /// Fichiers vides ou que le lecteur n'arrive pas à ouvrir.
    private var broken: [Track] {
        model.tracks.filter { track in
            guard track.exists, !track.isFolder else { return false }
            let size = track.filesize ?? 0
            if size < 20_000 { return true }
            return track.isVideo && (library.duration(track) ?? 0) <= 0
        }
    }

    /// Gros fichiers jamais lus.
    private var neverWatched: [Track] {
        model.tracks.filter { track in
            guard track.exists, !track.isFolder, track.isVideo else { return false }
            guard (track.filesize ?? 0) > 200 * 1024 * 1024 else { return false }
            return VideoPlayerModel.savedPosition(forPath: track.path) == nil
        }
        .sorted { ($0.filesize ?? 0) > ($1.filesize ?? 0) }
    }

    private var selectedTracks: [Track] {
        let everything = duplicates.flatMap { $0.tracks } + broken + neverWatched
        var seen = Set<String>()
        return everything.filter { chosen.contains($0.id) && seen.insert($0.id).inserted }
    }

    private var freed: Double {
        selectedTracks.reduce(0) { $0 + ($1.filesize ?? 0) }
    }

    var body: some View {
        NavigationStack {
            List {
                if duplicates.isEmpty && broken.isEmpty && neverWatched.isEmpty {
                    Section {
                        Label(L("Rien à nettoyer : votre bibliothèque est propre."), systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    }
                }
                if !duplicates.isEmpty {
                    Section {
                        ForEach(duplicates) { finding in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(finding.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                Text(finding.detail).font(.caption).foregroundStyle(.secondary)
                                ForEach(finding.tracks) { track in
                                    row(track, label: L("Copie en trop"))
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text(L("Fichiers en double"))
                    } footer: {
                        Text(L("La plus ancienne copie est gardée ; seules les copies en trop sont proposées."))
                    }
                }
                if !broken.isEmpty {
                    Section(L("Fichiers vides ou abîmés")) {
                        ForEach(broken) { track in
                            row(track, label: Fmt.size(track.filesize ?? 0))
                        }
                    }
                }
                if !neverWatched.isEmpty {
                    Section {
                        ForEach(neverWatched.prefix(30)) { track in
                            row(track, label: Fmt.size(track.filesize ?? 0))
                        }
                    } header: {
                        Text(L("Gros fichiers jamais ouverts"))
                    } footer: {
                        Text(L("Plus de 200 Mo et jamais lus dans Cinevo. À vous de voir."))
                    }
                }
            }
            .navigationTitle(L("Nettoyer la bibliothèque"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Fermer")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .destructive) {
                        confirming = true
                    } label: {
                        Text(L("Supprimer ({count})", ["count": "\(selectedTracks.count)"]))
                    }
                    .disabled(selectedTracks.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !selectedTracks.isEmpty {
                    Text(L("{size} seront libérés.", ["size": Fmt.size(freed)]))
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(10)
                        .background(.ultraThinMaterial)
                }
            }
            .alert(L("Supprimer ces fichiers ?"), isPresented: $confirming) {
                Button(L("Supprimer"), role: .destructive) {
                    let list = selectedTracks
                    chosen = []
                    model.deleteMany(list)
                }
                Button(L("Annuler"), role: .cancel) {}
            } message: {
                Text(L("{count} fichier(s) seront effacés de l'iPhone. C'est définitif.",
                       ["count": "\(selectedTracks.count)"]))
            }
        }
    }

    private func row(_ track: Track, label: String) -> some View {
        Button {
            if chosen.contains(track.id) { chosen.remove(track.id) } else { chosen.insert(track.id) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: chosen.contains(track.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(chosen.contains(track.id) ? Color.brand : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(library.title(track)).font(.system(size: 14)).lineLimit(1)
                    Text(label).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
