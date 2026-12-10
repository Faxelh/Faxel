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
                let count = Int((duration / segmentLength).rounded(.up))
                process(asset: asset, recognizer: recognizer, total: duration, count: count, index: 0,
                        parts: [], lastError: nil, progress: progress, finish: finish)
            }
        }
    }

    /// Segments d'au plus 45 s (limite des requêtes Speech), traités un par un : on extrait le son
    /// du segment, on le transcrit, on le supprime, puis on passe au suivant. Rien ne s'accumule sur le disque.
    private static let segmentLength = 45.0

    private static func process(asset: AVAsset, recognizer: SFSpeechRecognizer, total: Double, count: Int, index: Int,
                                parts: [CuePart], lastError: Error?, progress: ((Int, Int) -> Void)?,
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
        let start = Double(index) * segmentLength
        let length = min(segmentLength, total - start)
        func next(_ more: [CuePart], _ error: Error?) {
            queue.async {
                process(asset: asset, recognizer: recognizer, total: total, count: count, index: index + 1,
                        parts: parts + more, lastError: error ?? lastError, progress: progress, finish: finish)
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
                next([], exporter.error ?? Failure.audioExtraction)
                return
            }
            transcribe(output, offset: start, recognizer: recognizer) { segmentParts, error in
                try? FileManager.default.removeItem(at: output)
                next(segmentParts, error)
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
        let content = groups.enumerated().map { index, group in
            let first = group[0]
            let last = group[group.count - 1]
            let text = group.map(\.text).joined(separator: " ")
            return "\(index + 1)\n\(time(first.start)) --> \(time(last.start + max(last.duration, 0.25)))\n\(text)"
        }.joined(separator: "\n\n") + "\n"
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

    private static func subtitleGroups(_ parts: [CuePart]) -> [[CuePart]] {
        var groups: [[CuePart]] = []
        var current: [CuePart] = []
        for part in parts {
            if let first = current.first {
                let previous = current.last!
                let textLength = current.reduce(0) { $0 + $1.text.count } + part.text.count
                let endsSentence = previous.text.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?…")) != nil
                let tooLong = part.start - first.start > 4.2 || textLength > 52
                if endsSentence || tooLong {
                    groups.append(current)
                    current = []
                }
            }
            current.append(part)
        }
        if !current.isEmpty { groups.append(current) }
        return groups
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
