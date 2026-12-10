import AVFoundation
import Speech

/// Transcription locale du système, exécutée sur l'appareil quand iOS la prend en charge.
enum AISubtitleGenerator {
    private struct CuePart {
        let start: Double
        let duration: Double
        let text: String
    }
    private struct AudioChunk {
        let url: URL
        let offset: Double
    }
    enum Failure: LocalizedError {
        case unsupportedLanguage
        case permissionDenied
        case audioExtraction
        case noSpeech

        var errorDescription: String? {
            switch self {
            case .unsupportedLanguage: return "Le modèle de reconnaissance hors ligne n'est pas disponible pour cette langue sur cet iPhone."
            case .permissionDenied: return "Autorisez la reconnaissance vocale de Cinevo dans Réglages pour générer les sous-titres."
            case .audioExtraction: return "Cinevo n'a pas pu extraire le son de cette vidéo."
            case .noSpeech: return "Aucune parole n'a été reconnue dans cette vidéo."
            }
        }
    }

    /// Une seule génération à la fois (un second appui ne doit pas écraser la première).
    private static var running = false
    private static let queue = DispatchQueue(label: "faxel.ai-subtitles", qos: .userInitiated)

    /// `progress` reçoit (segment traité, nombre de segments). Le résultat arrive toujours sur le fil principal.
    static func generate(from videoURL: URL, localeIdentifier: String,
                         progress: ((Int, Int) -> Void)? = nil,
                         completion: @escaping (Result<URL, Error>) -> Void) {
        guard !running else { return }
        running = true
        let finish: (Result<URL, Error>) -> Void = { result in
            DispatchQueue.main.async {
                running = false
                completion(result)
            }
        }
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else {
                finish(.failure(Failure.permissionDenied))
                return
            }
            queue.async {
                guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)),
                      recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
                    finish(.failure(Failure.unsupportedLanguage))
                    return
                }
                let asset = AVURLAsset(url: videoURL)
                let duration = CMTimeGetSeconds(asset.duration)
                guard duration.isFinite, duration > 0, !asset.tracks(withMediaType: .audio).isEmpty else {
                    finish(.failure(Failure.audioExtraction))
                    return
                }
                let step = segmentLength - overlap
                let count = max(1, Int(((duration - overlap) / step).rounded(.up)))
                process(asset: asset, recognizer: recognizer, total: duration, count: count, index: 0,
                        parts: [], lastError: nil, retried: false, progress: progress, finish: finish)
            }
        }
    }

    /// Segments d'au plus 45 s (limite des requêtes Speech), traités un par un : on extrait le son
    /// du segment, on le transcrit, on le supprime, puis on passe au suivant. Rien ne s'accumule sur le disque.
    private static let segmentLength = 45.0
    /// Les segments se chevauchent : un mot coupé en deux à la jointure est quand même reconnu.
    private static let overlap = 3.0

    private static func process(asset: AVAsset, recognizer: SFSpeechRecognizer, total: Double, count: Int, index: Int,
                                parts: [CuePart], lastError: Error?, retried: Bool, progress: ((Int, Int) -> Void)?,
                                finish: @escaping (Result<URL, Error>) -> Void) {
        guard index < count else {
            if parts.isEmpty {
                // « Aucune parole détectée » (code 1110 de Speech) : message clair plutôt que l'erreur système.
                let code = (lastError as NSError?)?.code
                finish(.failure(lastError == nil || code == 1110 ? Failure.noSpeech : lastError!))
            } else {
                writeSubtitles(parts, chunks: [], completion: finish)
            }
            return
        }
        DispatchQueue.main.async { progress?(index, count) }
        let start = Double(index) * (segmentLength - overlap)
        let length = min(segmentLength, total - start)
        /// On ignore ce qui a déjà été entendu dans le segment précédent (moitié du recouvrement).
        let keepFrom = index == 0 ? 0 : start + overlap / 2
        func next(_ more: [CuePart], _ error: Error?) {
            let kept = more.filter { $0.start >= keepFrom && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            queue.async {
                process(asset: asset, recognizer: recognizer, total: total, count: count, index: index + 1,
                        parts: parts + kept, lastError: error ?? lastError, retried: false, progress: progress, finish: finish)
            }
        }
        /// Un segment qui échoue (sauf s'il est muet) est retenté une fois avant d'être abandonné.
        func retryOrSkip(_ error: Error?) {
            let code = (error as NSError?)?.code
            if !retried, error != nil, code != 1110 {
                queue.asyncAfter(deadline: .now() + 0.6) {
                    process(asset: asset, recognizer: recognizer, total: total, count: count, index: index,
                            parts: parts, lastError: lastError, retried: true, progress: progress, finish: finish)
                }
            } else {
                next([], error)
            }
        }
        guard length > 0.5 else {
            next([], nil)
            return
        }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("faxel-audio-\(UUID().uuidString).m4a")
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            finish(.failure(Failure.audioExtraction))
            return
        }
        exporter.outputURL = output
        exporter.outputFileType = .m4a
        exporter.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                         duration: CMTime(seconds: length, preferredTimescale: 600))
        exporter.exportAsynchronously {
            guard exporter.status == .completed else {
                try? FileManager.default.removeItem(at: output)
                // Un segment illisible ne doit pas faire échouer tout le film.
                retryOrSkip(exporter.error ?? Failure.audioExtraction)
                return
            }
            transcribe(output, offset: start, recognizer: recognizer) { segmentParts, error in
                try? FileManager.default.removeItem(at: output)
                if segmentParts.isEmpty, error != nil {
                    retryOrSkip(error)
                } else {
                    next(segmentParts, error)
                }
            }
        }
    }

    /// Transcrit un segment. Un segment muet (erreur « aucune parole ») est simplement ignoré, et la
    /// reconnaissance qui ne répond pas au bout de 90 s est abandonnée pour ne pas bloquer la suite.
    private static func transcribe(_ url: URL, offset: Double, recognizer: SFSpeechRecognizer,
                                   done: @escaping ([CuePart], Error?) -> Void) {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.requiresOnDeviceRecognition = true
        // Ponctuation : des phrases qui se terminent vraiment, donc des sous-titres mieux coupés.
        request.addsPunctuation = true
        request.taskHint = .dictation
        let lock = NSLock()
        var finished = false
        var task: SFSpeechRecognitionTask?
        func complete(_ parts: [CuePart], _ error: Error?) {
            lock.lock()
            if finished { lock.unlock(); return }
            finished = true
            lock.unlock()
            task?.cancel()
            done(parts, error)
        }
        task = recognizer.recognitionTask(with: request) { result, error in
            if let result = result, result.isFinal {
                let parts = result.bestTranscription.segments.map {
                    CuePart(start: offset + $0.timestamp, duration: $0.duration, text: $0.substring)
                }
                complete(parts, nil)
            } else if let error = error {
                complete([], error)
            }
        }
        queue.asyncAfter(deadline: .now() + 90) {
            complete([], Failure.noSpeech)
        }
    }

    private static func writeSubtitles(_ parts: [CuePart], chunks: [AudioChunk], completion: @escaping (Result<URL, Error>) -> Void) {
        let ordered = parts.sorted { $0.start < $1.start }
        let groups = subtitleGroups(ordered)
        var blocks: [String] = []
        for (index, group) in groups.enumerated() {
            let first = group[0]
            let last = group[group.count - 1]
            let text = wrap(group.map(\.text).joined(separator: " "))
            guard !text.isEmpty else { continue }
            // Au moins 1 seconde à l'écran, et jamais par-dessus le sous-titre suivant.
            var end = max(last.start + max(last.duration, 0.3), first.start + 1.0)
            if index + 1 < groups.count {
                end = min(end, groups[index + 1][0].start - 0.05)
            }
            end = max(end, first.start + 0.4)
            blocks.append("\(blocks.count + 1)\n\(time(first.start)) --> \(time(end))\n\(text)")
        }
        let content = blocks.joined(separator: "\n\n") + "\n"
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("faxel-\(UUID().uuidString).srt")
        do {
            try Data(content.utf8).write(to: output, options: .atomic)
            cleanup(chunks)
            DispatchQueue.main.async { completion(.success(output)) }
        } catch {
            cleanup(chunks)
            DispatchQueue.main.async { completion(.failure(error)) }
        }
    }

    /// Coupe à la fin des phrases, aux silences, et avant que la ligne ne devienne trop longue.
    private static func subtitleGroups(_ parts: [CuePart]) -> [[CuePart]] {
        var groups: [[CuePart]] = []
        var current: [CuePart] = []
        for part in parts {
            if let first = current.first, let previous = current.last {
                let textLength = current.reduce(0) { $0 + $1.text.count + 1 } + part.text.count
                let endsSentence = previous.text.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?…")) != nil
                let endsClause = previous.text.hasSuffix(",") || previous.text.hasSuffix(";") || previous.text.hasSuffix(":")
                let silence = part.start - (previous.start + previous.duration)
                let span = part.start - first.start
                if endsSentence || silence > 0.55 || span > 5.2 || textLength > 84
                    || (endsClause && textLength > 50) {
                    groups.append(current)
                    current = []
                }
            }
            current.append(part)
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// Met le texte sur deux lignes d'environ 42 caractères, comme à la télévision.
    private static func wrap(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > 42 else { return clean }
        let words = clean.split(separator: " ")
        var lines: [String] = []
        var line = ""
        for word in words {
            if line.isEmpty {
                line = String(word)
            } else if line.count + word.count + 1 <= 42 {
                line += " " + word
            } else {
                lines.append(line)
                line = String(word)
            }
        }
        if !line.isEmpty { lines.append(line) }
        // Trois lignes ou plus : on remet le surplus sur la deuxième, ce sera un peu long mais lisible.
        if lines.count > 2 {
            let rest = lines.dropFirst().joined(separator: " ")
            lines = [lines[0], rest]
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Langue parlée

    /// Écoute un court extrait et dit laquelle des langues proposées correspond le mieux.
    /// Renvoie nil quand aucune ne ressort (silence, musique seule…).
    static func detectLanguage(in videoURL: URL, candidates: [String],
                               completion: @escaping (String?) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            queue.async {
                let asset = AVURLAsset(url: videoURL)
                let duration = CMTimeGetSeconds(asset.duration)
                guard duration.isFinite, duration > 5, !asset.tracks(withMediaType: .audio).isEmpty else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                // Un extrait pris au tiers de la vidéo : le générique du début est souvent muet.
                let start = min(max(0, duration / 3), max(0, duration - 25))
                let length = min(25, duration - start)
                let output = FileManager.default.temporaryDirectory
                    .appendingPathComponent("faxel-lang-\(UUID().uuidString).m4a")
                guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                exporter.outputURL = output
                exporter.outputFileType = .m4a
                exporter.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                                 duration: CMTime(seconds: length, preferredTimescale: 600))
                exporter.exportAsynchronously {
                    guard exporter.status == .completed else {
                        try? FileManager.default.removeItem(at: output)
                        DispatchQueue.main.async { completion(nil) }
                        return
                    }
                    score(output, candidates: candidates, index: 0, best: nil, bestScore: 0) { winner in
                        try? FileManager.default.removeItem(at: output)
                        DispatchQueue.main.async { completion(winner) }
                    }
                }
            }
        }
    }

    /// Essaie chaque langue à tour de rôle et garde celle qui comprend le mieux l'extrait.
    private static func score(_ url: URL, candidates: [String], index: Int, best: String?, bestScore: Double,
                              done: @escaping (String?) -> Void) {
        guard index < candidates.count else {
            // Trop peu de mots reconnus : on préfère ne rien affirmer.
            done(bestScore >= 4 ? best : nil)
            return
        }
        let language = candidates[index]
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            score(url, candidates: candidates, index: index + 1, best: best, bestScore: bestScore, done: done)
            return
        }
        transcribe(url, offset: 0, recognizer: recognizer) { parts, _ in
            var total = 0.0
            for part in parts where !part.text.trimmingCharacters(in: .whitespaces).isEmpty {
                total += 1
            }
            let value = total
            if value > bestScore {
                score(url, candidates: candidates, index: index + 1, best: language, bestScore: value, done: done)
            } else {
                score(url, candidates: candidates, index: index + 1, best: best, bestScore: bestScore, done: done)
            }
        }
    }

    private static func cleanup(_ chunks: [AudioChunk]) {
        chunks.forEach { try? FileManager.default.removeItem(at: $0.url) }
    }

    private static func time(_ seconds: Double) -> String {
        let milliseconds = max(0, Int((seconds * 1000).rounded()))
        let hours = milliseconds / 3_600_000
        let minutes = (milliseconds / 60_000) % 60
        let secs = (milliseconds / 1_000) % 60
        let millis = milliseconds % 1_000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, secs, millis)
    }
}
