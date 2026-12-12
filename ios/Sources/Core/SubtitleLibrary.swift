import Foundation
import SwiftUI

/// Dossier « Sous-titres » : tous les sous-titres générés ou traduits par Cinevo, rangés au même
/// endroit. Il est dans les Documents de l'app, donc visible dans l'app Fichiers
/// (Sur mon iPhone › Cinevo › Sous-titres).
enum SubtitleLibrary {
    static var folder: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = documents.appendingPathComponent("Sous-titres", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Range un double du fichier : « Film.es.ia.srt ». Remplace l'ancien de même nom.
    @discardableResult
    static func keep(_ url: URL, video: URL, tag: String) -> URL? {
        let ext = url.pathExtension.isEmpty ? "srt" : url.pathExtension.lowercased()
        let name = video.deletingPathExtension().lastPathComponent + "." + tag + "." + ext
        let target = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        do {
            try FileManager.default.copyItem(at: url, to: target)
            return target
        } catch {
            return nil
        }
    }

    struct Entry: Identifiable, Hashable {
        let url: URL
        let date: Date
        let size: Int
        var id: URL { url }
        /// Nom de la vidéo (sans la langue ni l'extension).
        var title: String {
            var stem = url.deletingPathExtension().lastPathComponent
            for suffix in [".ia"] where stem.lowercased().hasSuffix(suffix) { stem.removeLast(suffix.count) }
            if let dot = stem.lastIndex(of: "."), stem.distance(from: dot, to: stem.endIndex) <= 4 {
                stem = String(stem[..<dot])
            }
            return stem
        }
        var language: String { SubtitleParser.displayName(url) }
    }

    static func entries() -> [Entry] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return urls
            .filter { ["srt", "vtt", "ass", "ssa"].contains($0.pathExtension.lowercased()) }
            .map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                return Entry(url: url, date: values?.contentModificationDate ?? .distantPast, size: values?.fileSize ?? 0)
            }
            .sorted { $0.date > $1.date }
    }
}

/// Écran « Mes sous-titres » : liste, partage, suppression, et ajout à la vidéo en cours.
struct SubtitleLibraryView: View {
    var onUse: ((URL) -> Void)? = nil
    @State private var entries: [SubtitleLibrary.Entry] = []
    @State private var preview: SubtitleLibrary.Entry?

    var body: some View {
        List {
            if entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "captions.bubble").font(.system(size: 34)).foregroundStyle(Color.brand)
                    Text(L("Aucun sous-titre généré pour l'instant.")).font(.headline)
                    Text(L("Les sous-titres créés par l'IA ou traduits sont rangés ici, et dans l'app Fichiers : Sur mon iPhone › Cinevo › Sous-titres."))
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .listRowBackground(Color.clear)
            }
            ForEach(entries) { entry in
                HStack(spacing: 12) {
                    Image(systemName: "captions.bubble.fill")
                        .foregroundStyle(Color.brand)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.title).lineLimit(2)
                        Text(entry.language + " · " + entry.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ShareLink(item: entry.url) { Image(systemName: "square.and.arrow.up") }
                        .buttonStyle(.borderless)
                }
                .contentShape(Rectangle())
                .onTapGesture { preview = entry }
                .swipeActions {
                    Button(role: .destructive) {
                        try? FileManager.default.removeItem(at: entry.url)
                        reload()
                    } label: { Label(L("Supprimer"), systemImage: "trash") }
                }
            }
        }
        .navigationTitle(L("Mes sous-titres"))
        .onAppear(perform: reload)
        .sheet(item: $preview) { entry in
            NavigationStack {
                ScrollView {
                    Text((try? String(contentsOf: entry.url, encoding: .utf8)) ?? "")
                        .font(.system(.footnote, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
                .navigationTitle(entry.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L("Fermer")) { preview = nil }
                    }
                    if let onUse = onUse {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L("Utiliser")) {
                                onUse(entry.url)
                                preview = nil
                            }
                        }
                    }
                }
            }
        }
    }

    private func reload() { entries = SubtitleLibrary.entries() }
}
