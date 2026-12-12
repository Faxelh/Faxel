import AVFoundation
import Foundation
import SoundAnalysis

/// Sous-titres « CC » : ajoute les sons de la scène, comme [Acclamations], [Applaudissements],
/// [Rires], [Musique], entre les répliques. La détection se fait sur l'iPhone avec le
/// classifieur de sons d'Apple (SoundAnalysis), sans Internet.
/// Les étiquettes sont écrites dans la langue parlée de la vidéo : si les sous-titres sont
/// ensuite traduits, elles sont traduites avec le reste.
enum SoundTagger {
    /// Réglage : « Décrire les sons » (activé par défaut).
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "subtitleSounds") as? Bool ?? true
    }

    /// Sons retenus : identifiant Apple → (clé, confiance minimale).
    private static let sounds: [String: (String, Double)] = [
        "applause": ("applause", 0.6),
        "cheering": ("cheering", 0.6),
        "crowd": ("crowd", 0.75),
        "laughter": ("laughter", 0.6),
        "baby_laughter": ("laughter", 0.7),
        "giggling": ("laughter", 0.7),
        "music": ("music", 0.8),
        "singing": ("singing", 0.75),
        "choir_singing": ("singing", 0.75),
        "whistling": ("whistle", 0.7),
        "whistle": ("whistle", 0.7),
        "dog_bark": ("dog", 0.7),
        "siren": ("siren", 0.7),
        "car_horn": ("horn", 0.7),
        "gunshot_gunfire": ("gunshot", 0.6),
        "explosion": ("explosion", 0.6),
        "fireworks": ("fireworks", 0.65),
        "thunder": ("thunder", 0.7),
        "screaming": ("scream", 0.65),
        "shout": ("shout", 0.7),
        "crying_sobbing": ("crying", 0.65),
        "baby_crying": ("crying", 0.7),
        "telephone_bell_ringing": ("phone", 0.7),
        "door_bell": ("doorbell", 0.7),
        "knock": ("knock", 0.7),
        "glass_breaking": ("glass", 0.65),
        "chant": ("chant", 0.7),
    ]

    private static let labels: [String: [String: String]] = [
        "fr": ["applause": "Applaudissements", "cheering": "Acclamations", "crowd": "Brouhaha de la foule",
               "laughter": "Rires", "music": "Musique", "singing": "Chant", "whistle": "Sifflements",
               "dog": "Aboiements", "siren": "Sirène", "horn": "Klaxon", "gunshot": "Coups de feu",
               "explosion": "Explosion", "fireworks": "Feux d'artifice", "thunder": "Tonnerre",
               "scream": "Cris", "shout": "Cris", "crying": "Pleurs", "phone": "Sonnerie de téléphone",
               "doorbell": "Sonnette", "knock": "On frappe", "glass": "Verre brisé", "chant": "Chants de supporters"],
        "en": ["applause": "Applause", "cheering": "Cheering", "crowd": "Crowd murmuring",
               "laughter": "Laughter", "music": "Music", "singing": "Singing", "whistle": "Whistling",
               "dog": "Dog barking", "siren": "Siren", "horn": "Car horn", "gunshot": "Gunshots",
               "explosion": "Explosion", "fireworks": "Fireworks", "thunder": "Thunder",
               "scream": "Screaming", "shout": "Shouting", "crying": "Crying", "phone": "Phone ringing",
               "doorbell": "Doorbell", "knock": "Knocking", "glass": "Glass breaking", "chant": "Crowd chanting"],
        "es": ["applause": "Aplausos", "cheering": "Ovación", "crowd": "Murmullo del público",
               "laughter": "Risas", "music": "Música", "singing": "Canto", "whistle": "Silbidos",
               "dog": "Ladridos", "siren": "Sirena", "horn": "Claxon", "gunshot": "Disparos",
               "explosion": "Explosión", "fireworks": "Fuegos artificiales", "thunder": "Truenos",
               "scream": "Gritos", "shout": "Gritos", "crying": "Llanto", "phone": "Teléfono sonando",
               "doorbell": "Timbre", "knock": "Llaman a la puerta", "glass": "Cristales rotos", "chant": "Cánticos"],
        "de": ["applause": "Applaus", "cheering": "Jubel", "crowd": "Gemurmel der Menge",
               "laughter": "Gelächter", "music": "Musik", "singing": "Gesang", "whistle": "Pfiffe",
               "dog": "Hundegebell", "siren": "Sirene", "horn": "Hupe", "gunshot": "Schüsse",
               "explosion": "Explosion", "fireworks": "Feuerwerk", "thunder": "Donner",
               "scream": "Schreie", "shout": "Rufe", "crying": "Weinen", "phone": "Telefon klingelt",
               "doorbell": "Türklingel", "knock": "Klopfen", "glass": "Glas zerbricht", "chant": "Fangesänge"],
        "ru": ["applause": "Аплодисменты", "cheering": "Ликование", "crowd": "Гул толпы",
               "laughter": "Смех", "music": "Музыка", "singing": "Пение", "whistle": "Свист",
               "dog": "Лай собаки", "siren": "Сирена", "horn": "Гудок", "gunshot": "Выстрелы",
               "explosion": "Взрыв", "fireworks": "Фейерверк", "thunder": "Гром",
               "scream": "Крики", "shout": "Крики", "crying": "Плач", "phone": "Звонит телефон",
               "doorbell": "Дверной звонок", "knock": "Стук", "glass": "Звон разбитого стекла", "chant": "Скандирование"],
        "pt": ["applause": "Aplausos", "cheering": "Ovação", "crowd": "Murmúrio da multidão",
               "laughter": "Risos", "music": "Música", "singing": "Canto", "whistle": "Assobios",
               "dog": "Latidos", "siren": "Sirene", "horn": "Buzina", "gunshot": "Tiros",
               "explosion": "Explosão", "fireworks": "Fogos de artifício", "thunder": "Trovão",
               "scream": "Gritos", "shout": "Gritos", "crying": "Choro", "phone": "Telefone tocando",
               "doorbell": "Campainha", "knock": "Batidas na porta", "glass": "Vidro quebrando", "chant": "Cânticos"],
        "it": ["applause": "Applausi", "cheering": "Ovazione", "crowd": "Brusio della folla",
               "laughter": "Risate", "music": "Musica", "singing": "Canto", "whistle": "Fischi",
               "dog": "Abbaiare", "siren": "Sirena", "horn": "Clacson", "gunshot": "Spari",
               "explosion": "Esplosione", "fireworks": "Fuochi d'artificio", "thunder": "Tuono",
               "scream": "Urla", "shout": "Urla", "crying": "Pianto", "phone": "Telefono che squilla",
               "doorbell": "Campanello", "knock": "Bussano", "glass": "Vetri rotti", "chant": "Cori"],
    ]

    private struct Event { var key: String; var start: Double; var end: Double; var confidence: Double }

    private final class Collector: NSObject, SNResultsObserving {
        var events: [Event] = []
        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            let start = result.timeRange.start.seconds
            let end = start + result.timeRange.duration.seconds
            guard start.isFinite, end.isFinite else { return }
            // Le son le plus sûr de la fenêtre, s'il fait partie de ceux qu'on décrit.
            for item in result.classifications.prefix(3) {
                guard let entry = SoundTagger.sounds[item.identifier], item.confidence >= entry.1 else { continue }
                events.append(Event(key: entry.0, start: start, end: end, confidence: item.confidence))
                break
            }
        }
        func request(_ request: SNRequest, didFailWithError error: Error) {}
        func requestDidComplete(_ request: SNRequest) {}
    }

    /// Ajoute les sons au fichier .srt (sur place). À appeler hors du fil principal.
    static func annotate(_ srt: URL, video: URL, language: String) {
        guard enabled else { return }
        let code = String(language.split(separator: "-").first ?? "fr")
        let names = labels[code] ?? labels["en"]!
        let asset = AVURLAsset(url: video)
        let duration = asset.duration.seconds
        guard duration.isFinite, duration > 2, duration < 4 * 3600 else { return }

        // Le classifieur lit un fichier son : on extrait la piste audio en .m4a.
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("faxel-sounds-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: audio) }
        guard AudioPrep.fallbackClip(from: asset, start: 0, length: duration, to: audio) else { return }

        let collector = Collector()
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 48_000)
            request.overlapFactor = 0.5
            let analyzer = try SNAudioFileAnalyzer(url: audio)
            try analyzer.add(request, withObserver: collector)
            analyzer.analyze()
        } catch {
            return
        }

        // Fenêtres voisines du même son → un seul événement.
        var merged: [Event] = []
        for event in collector.events.sorted(by: { $0.start < $1.start }) {
            if var last = merged.last, last.key == event.key, event.start - last.end < 1.0 {
                last.end = max(last.end, event.end)
                last.confidence = max(last.confidence, event.confidence)
                merged[merged.count - 1] = last
            } else {
                merged.append(event)
            }
        }
        merged = merged.filter { $0.end - $0.start >= ($0.key == "music" ? 3.0 : 1.2) }
        guard !merged.isEmpty else { return }

        var cues = SubtitleParser.load(srt).map { (start: $0.start, end: $0.end, text: $0.text) }
        let reactions: Set<String> = ["applause", "cheering", "laughter", "chant"]
        var added: [(start: Double, end: Double, text: String)] = []
        for event in merged {
            guard let name = names[event.key] else { continue }
            let tag = "[" + name + "]"
            let overlapping = cues.indices.filter { cues[$0].start < event.end && cues[$0].end > event.start }
            if overlapping.isEmpty {
                // Entre deux répliques : le son a sa propre ligne, 4 secondes au plus.
                added.append((event.start, min(event.end, event.start + 4), tag))
            } else if reactions.contains(event.key), event.confidence >= 0.8, let first = overlapping.first,
                      !cues[first].text.hasPrefix("[") {
                // Réaction forte pendant que quelqu'un parle : en tête de la réplique.
                cues[first].text = tag + "\n" + cues[first].text
            }
        }
        cues.append(contentsOf: added)
        cues.sort { $0.start < $1.start }

        func time(_ seconds: Double) -> String {
            let ms = Int((max(0, seconds) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
        }
        let body = cues.enumerated().map { index, cue in
            "\(index + 1)\n\(time(cue.start)) --> \(time(cue.end))\n\(cue.text)"
        }.joined(separator: "\n\n") + "\n"
        try? Data(body.utf8).write(to: srt, options: .atomic)
    }
}
