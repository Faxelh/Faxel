import AVFoundation
import Speech
import UIKit

/// Transcription locale du système, exécutée sur l'appareil quand iOS la prend en charge.
enum AISubtitleGenerator {
    private struct CuePart: Codable {
        let start: Double
        let duration: Double
        let text: String
    }

    /// Travail déjà fait sur une vidéo : on peut reprendre là où on s'était arrêté.
    private struct Saved: Codable {
        var nextIndex: Int
        var parts: [CuePart]
    }

    private static func storeURL(for url: URL) -> URL {
        var hash: UInt64 = 1469598103934665603
        for byte in Array(url.path.utf8) { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Faxel/subtitles", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(hash).json")
    }

    private static func loadSaved(_ url: URL) -> Saved {
        guard let data = try? Data(contentsOf: storeURL(for: url)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
            return Saved(nextIndex: 0, parts: [])
        }
        return saved
    }

    private static func save(_ saved: Saved, for url: URL) {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: storeURL(for: url), options: .atomic)
    }

    /// Oublie le travail en cours sur cette vidéo (pour tout refaire depuis le début).
    static func forget(_ url: URL) {
        try? FileManager.default.removeItem(at: storeURL(for: url))
    }

    /// Arrête la génération en cours ; ce qui est déjà transcrit est gardé.
    static func stop() {
        cancelled = true
    }

    private static var cancelled = false
    /// Langue de la transcription en cours (pour la typographie).
    private static var currentLanguage = "fr"
    /// Mots déjà reconnus juste avant : donnés en contexte pour la suite.
    private static var recent: [String] = []
    /// Mots du nom du fichier (titre, noms propres) : la reconnaissance les retrouve mieux.
    private static var titleWords: [String] = []
    /// Niveaux sonores du film (une valeur toutes les 250 ms) et seuil de silence.
    private static var levels: [Float] = []
    private static var silenceThreshold: Float = 0.01
    /// Débuts de segment, calés sur les silences quand c'est possible.
    private static var starts: [Double] = []

    /// Reconnaissance en ligne : bien plus précise et ponctuée, mais le son est envoyé à Apple.
    static var onlineRecognition: Bool {
        UserDefaults.standard.bool(forKey: "subtitlesOnline")
    }
    /// Vrai pendant une génération (pour ne pas en lancer deux).
    static var isRunning: Bool { running }
    private struct AudioChunk {
        let url: URL
        let offset: Double
    }
    enum Failure: LocalizedError {
        case unsupportedLanguage
        case permissionDenied
        case audioExtraction
        case noSpeech
        case tooQuiet

        var errorDescription: String? {
            switch self {
            case .unsupportedLanguage: return L("Le modèle de reconnaissance hors ligne n'est pas disponible pour cette langue sur cet iPhone.")
            case .permissionDenied: return L("Autorisez la reconnaissance vocale de Cinevo dans Réglages pour générer les sous-titres.")
            case .audioExtraction: return L("Cinevo n'a pas pu lire le son de cette vidéo. Essayez une autre piste audio dans le lecteur.")
            case .noSpeech: return L("Aucune parole n'a été reconnue. Vérifiez la langue choisie, et essayez « Transcription plus précise (Internet) » dans les réglages.")
            case .tooQuiet: return L("Le son de cette vidéo a été pris pour de la musique ou du silence. Essayez « Transcription plus précise (Internet) » dans les réglages.")
            }
        }
    }

    /// Segments écartés parce qu'ils semblaient sans parole : sert à expliquer un résultat vide.
    private static var skippedSilent = 0

    /// Une seule génération à la fois (un second appui ne doit pas écraser la première).
    private static var running = false
    private static let queue = DispatchQueue(label: "faxel.ai-subtitles", qos: .userInitiated)

    /// `progress` reçoit (segment traité, nombre de segments). Le résultat arrive toujours sur le fil principal.
    static func generate(from videoURL: URL, localeIdentifier: String,
                         progress: ((Int, Int) -> Void)? = nil,
                         completion: @escaping (Result<URL, Error>) -> Void) {
        currentLanguage = localeIdentifier
        skippedSilent = 0
        recent = []
        titleWords = videoURL.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .map(String.init)
            .filter { $0.count > 2 && Int($0) == nil }
        guard !running else { return }
        running = true
        cancelled = false
        // L'écran peut rester allumé et l'app continue un moment en arrière-plan :
        // une transcription de film dure longtemps, elle ne doit pas s'arrêter toute seule.
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        var task = UIBackgroundTaskIdentifier.invalid
        DispatchQueue.main.async {
            task = UIApplication.shared.beginBackgroundTask(withName: "faxel-subtitles") {
                AISubtitleGenerator.stop()
            }
        }
        let finish: (Result<URL, Error>) -> Void = { result in
            // Sons de la scène ([Acclamations], [Rires]…) ajoutés avant de rendre le fichier.
            let deliver = {
                DispatchQueue.main.async {
                    running = false
                    UIApplication.shared.isIdleTimerDisabled = false
                    if task != .invalid {
                        UIApplication.shared.endBackgroundTask(task)
                        task = .invalid
                    }
                    completion(result)
                }
            }
            if case .success(let srt) = result, SoundTagger.enabled, !cancelled {
                DispatchQueue.global(qos: .userInitiated).async {
                    DispatchQueue.main.async { progress?(-1, 0) }
                    SoundTagger.annotate(srt, video: videoURL, language: localeIdentifier)
                    deliver()
                }
            } else {
                deliver()
            }
        }
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else {
                finish(.failure(Failure.permissionDenied))
                return
            }
            queue.async {
                guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)),
                      recognizer.isAvailable else {
                    finish(.failure(Failure.unsupportedLanguage))
                    return
                }
                // Hors ligne par défaut ; en ligne seulement si l'utilisateur l'a demandé,
                // car le son part alors chez Apple pour être reconnu.
                if !onlineRecognition && !recognizer.supportsOnDeviceRecognition {
                    finish(.failure(Failure.unsupportedLanguage))
                    return
                }
                let asset = AVURLAsset(url: videoURL)
                let duration = CMTimeGetSeconds(asset.duration)
                guard duration.isFinite, duration > 0, !asset.tracks(withMediaType: .audio).isEmpty else {
                    finish(.failure(Failure.audioExtraction))
                    return
                }
                // Carte du son : on coupe les segments dans les silences, jamais au milieu
                // d'un mot, et on saute les passages sans parole.
                // Au-delà de 45 minutes, relever la carte du son coûterait une longue attente
                // avant la première ligne : on garde alors le découpage régulier.
                levels = duration <= 2_700 ? AudioSilence.levels(of: asset) : []
                silenceThreshold = AudioSilence.threshold(levels)
                starts = boundaries(duration: duration)
                let count = starts.count
                // Reprise : on repart du segment où la dernière tentative s'était arrêtée.
                let saved = loadSaved(videoURL)
                let start = saved.nextIndex < count ? saved.nextIndex : 0
                process(asset: asset, source: videoURL, recognizer: recognizer, total: duration, count: count,
                        index: start, parts: start > 0 ? saved.parts : [], lastError: nil, retried: false,
                        progress: progress, finish: finish)
            }
        }
    }

    /// Segments d'au plus 45 s (limite des requêtes Speech), traités un par un : on extrait le son
    /// du segment, on le transcrit, on le supprime, puis on passe au suivant. Rien ne s'accumule sur le disque.
    private static let segmentLength = 45.0
    /// Les segments se chevauchent : un mot coupé en deux à la jointure est quand même reconnu.
    private static let overlap = 3.0

    /// Débuts de segment : la grille habituelle, recalée sur le silence le plus proche
    /// (à 4 secondes près) quand la carte du son est disponible.
    private static func boundaries(duration: Double) -> [Double] {
        let step = segmentLength - overlap
        var out: [Double] = [0]
        var time = step
        while time < duration - 1 {
            let placed = levels.isEmpty ? time : AudioSilence.quietest(near: time, window: 4.0, levels: levels)
            // On garde l'ordre et une taille de segment raisonnable.
            let safe = min(max(placed, (out.last ?? 0) + 10), (out.last ?? 0) + segmentLength - 1)
            out.append(safe)
            time = safe + step
        }
        return out
    }

    private static func process(asset: AVAsset, source: URL, recognizer: SFSpeechRecognizer, total: Double,
                                count: Int, index: Int, parts: [CuePart], lastError: Error?, retried: Bool,
                                progress: ((Int, Int) -> Void)?,
                                finish: @escaping (Result<URL, Error>) -> Void) {
        // Arrêt demandé : on garde ce qui est déjà transcrit et on écrit les sous-titres.
        if cancelled, !parts.isEmpty {
            save(Saved(nextIndex: index, parts: parts), for: source)
            writeSubtitles(parts, chunks: [], completion: finish)
            return
        }
        guard index < count else {
            if parts.isEmpty {
                // « Aucune parole détectée » (code 1110 de Speech) : message clair plutôt que l'erreur système.
                let code = (lastError as NSError?)?.code
                if skippedSilent >= max(2, count / 2) {
                    finish(.failure(Failure.tooQuiet))
                } else {
                    finish(.failure(lastError == nil || code == 1110 ? Failure.noSpeech : lastError!))
                }
            } else {
                // Terminé : on efface la reprise, le fichier de sous-titres suffit.
                forget(source)
                writeSubtitles(parts, chunks: [], completion: finish)
            }
            return
        }
        DispatchQueue.main.async { progress?(index, count) }
        let start = starts.indices.contains(index) ? starts[index] : Double(index) * (segmentLength - overlap)
        let nextStart = starts.indices.contains(index + 1) ? starts[index + 1] : total
        let length = min(segmentLength, max(0, min(total, nextStart + overlap) - start))
        /// On ignore ce qui a déjà été entendu dans le segment précédent (moitié du recouvrement).
        let keepFrom = index == 0 ? 0 : start + overlap / 2
        func next(_ more: [CuePart], _ error: Error?) {
            let kept = more.filter { $0.start >= keepFrom && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            let all = parts + kept
            // On note l'avancement après chaque segment : rien n'est perdu si on coupe.
            save(Saved(nextIndex: index + 1, parts: all), for: source)
            queue.async {
                process(asset: asset, source: source, recognizer: recognizer, total: total, count: count,
                        index: index + 1, parts: all, lastError: error ?? lastError, retried: false,
                        progress: progress, finish: finish)
            }
        }
        /// Un segment qui échoue (sauf s'il est muet) est retenté une fois avant d'être abandonné.
        func retryOrSkip(_ error: Error?) {
            let code = (error as NSError?)?.code
            if !retried, error != nil, code != 1110 {
                queue.asyncAfter(deadline: .now() + 0.6) {
                    process(asset: asset, source: source, recognizer: recognizer, total: total, count: count,
                            index: index, parts: parts, lastError: lastError, retried: true,
                            progress: progress, finish: finish)
                }
            } else {
                next([], error)
            }
        }
        guard length > 0.5 else {
            next([], nil)
            return
        }
        // Passage sans parole (musique seule, silence) : inutile de l'extraire et de le transcrire.
        if AudioSilence.isSilent(from: start, length: length, levels: levels, threshold: silenceThreshold) {
            skippedSilent += 1
            next([], nil)
            return
        }
        // Le son est ramené en 16 kHz mono, débarrassé des graves de la musique et du souffle,
        // puis remonté au bon niveau : la reconnaissance comprend bien mieux.
        var output = FileManager.default.temporaryDirectory.appendingPathComponent("faxel-audio-\(UUID().uuidString).wav")
        if !AudioPrep.speechClip(from: asset, start: start, length: length, to: output) {
            // Ce fichier résiste à la lecture directe : on repasse par l'extraction classique.
            try? FileManager.default.removeItem(at: output)
            let backup = FileManager.default.temporaryDirectory.appendingPathComponent("faxel-audio-\(UUID().uuidString).m4a")
            guard AudioPrep.fallbackClip(from: asset, start: start, length: length, to: backup) else {
                try? FileManager.default.removeItem(at: backup)
                retryOrSkip(Failure.audioExtraction)
                return
            }
            output = backup
        }
        transcribe(output, offset: start, recognizer: recognizer) { segmentParts, error in
            try? FileManager.default.removeItem(at: output)
            if segmentParts.isEmpty, error != nil {
                retryOrSkip(error)
            } else {
                // Les derniers mots servent de contexte au segment suivant.
                recent = (recent + segmentParts.map(\.text)).suffix(18).map { $0 }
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
        request.requiresOnDeviceRecognition = !onlineRecognition
        // Ponctuation : des phrases qui se terminent vraiment, donc des sous-titres mieux coupés.
        request.addsPunctuation = true
        request.taskHint = .dictation
        // Contexte : le titre du film et les mots qui viennent d'être dits. La reconnaissance
        // s'en sert pour les noms propres et pour ne pas repartir de zéro à chaque segment.
        let context = (titleWords + recent).filter { !$0.isEmpty }
        if !context.isEmpty { request.contextualStrings = Array(context.suffix(60)) }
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
                // Plusieurs transcriptions sont proposées : on garde celle dont les mots
                // sont les plus sûrs, pas simplement la première.
                let best = result.transcriptions.max { left, right in
                    func score(_ t: SFTranscription) -> Float {
                        let known = t.segments.filter { $0.confidence > 0 }
                        guard !known.isEmpty else { return 0 }
                        return known.reduce(0) { $0 + $1.confidence } / Float(known.count)
                    }
                    return score(left) < score(right)
                } ?? result.bestTranscription
                // On écarte les mots dont la reconnaissance doute vraiment (confiance connue
                // et très basse) : mieux vaut un mot manquant qu'un contresens à l'écran.
                let parts = best.segments
                    .filter { $0.confidence == 0 || $0.confidence >= 0.2 }
                    .map { CuePart(start: offset + $0.timestamp, duration: $0.duration, text: $0.substring) }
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
        let ordered = punctuate(clean(parts.sorted { $0.start < $1.start }))
        let groups = merged(subtitleGroups(ordered))
        var blocks: [String] = []
        var previousEnd = -1.0
        for (index, group) in groups.enumerated() {
            let first = group[0]
            let last = group[group.count - 1]
            var line = group.map(\.text).joined(separator: " ")
            // Un long silence avant cette réplique : très souvent, c'est quelqu'un d'autre
            // qui parle. On met un tiret, comme dans les sous-titres de cinéma.
            if index > 0 {
                let previous = groups[index - 1]
                let last = previous[previous.count - 1]
                if first.start - (last.start + last.duration) > 1.2 { line = "- " + line }
            }
            let text = SubtitleStyle.wrap(SubtitleStyle.typography(line, french: currentLanguage.hasPrefix("fr")))
            guard !text.isEmpty else { continue }
            // Vitesse de lecture : environ 17 caractères par seconde, entre 1,2 et 7 secondes,
            // comme dans le sous-titrage professionnel. On s'arrête avant le sous-titre suivant.
            let letters = Double(text.replacingOccurrences(of: "\n", with: " ").count)
            let readable = min(7.0, max(1.2, 0.5 + letters / 17))
            var start = first.start
            if start <= previousEnd { start = previousEnd + 0.08 }
            var end = max(last.start + max(last.duration, 0.3), start + readable)
            if index + 1 < groups.count {
                end = min(end, groups[index + 1][0].start - 0.08)
            }
            // Trop court pour être lu : on garde quand même un minimum lisible.
            if end - start < 0.9 { end = start + 0.9 }
            previousEnd = end
            blocks.append("\(blocks.count + 1)\n\(time(start)) --> \(time(end))\n\(text)")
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

    /// Retire les hésitations et les mots répétés deux fois de suite, qui viennent souvent
    /// des jointures entre deux morceaux de son.
    private static func clean(_ parts: [CuePart]) -> [CuePart] {
        let fillers: Set<String> = ["euh", "heu", "hum", "uh", "um", "eh", "ben"]
        var out: [CuePart] = []
        for part in parts {
            let word = part.text.trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty else { continue }
            let simple = word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,!?…"))
            if fillers.contains(simple) { continue }
            if let previous = out.last {
                let before = previous.text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,!?…"))
                // Même mot répété à moins d'une demi-seconde : c'est un doublon de jointure.
                if before == simple, part.start - previous.start < 0.5 { continue }
            }
            out.append(part)
        }
        return out
    }

    /// Ajoute la ponctuation quand la reconnaissance n'en met pas (c'est le cas hors ligne
    /// dans plusieurs langues) : point après un vrai silence, virgule après une courte pause,
    /// et majuscule en début de phrase.
    private static func punctuate(_ parts: [CuePart]) -> [CuePart] {
        // La reconnaissance ponctue parfois sans mettre les majuscules : on les remet toujours.
        func capitalized(_ list: [CuePart]) -> [CuePart] {
            var out: [CuePart] = []
            var newSentence = true
            for part in list {
                var text = part.text
                if newSentence, let first = text.first, first.isLowercase {
                    text = first.uppercased() + text.dropFirst()
                }
                newSentence = text.range(of: "[.!?…]\\s*$", options: .regularExpression) != nil
                out.append(CuePart(start: part.start, duration: part.duration, text: text))
            }
            return out
        }
        let already = parts.contains { $0.text.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?,")) != nil }
        if already { return capitalized(parts) }
        var out: [CuePart] = []
        var startsSentence = true
        for (index, part) in parts.enumerated() {
            var text = part.text
            if startsSentence, let first = text.first {
                text = first.uppercased() + text.dropFirst()
            }
            startsSentence = false
            if index + 1 < parts.count {
                let gap = parts[index + 1].start - (part.start + part.duration)
                if gap > 0.75 {
                    text += "."
                    startsSentence = true
                } else if gap > 0.35 {
                    text += ","
                }
            } else {
                text += "."
            }
            out.append(CuePart(start: part.start, duration: part.duration, text: text))
        }
        return out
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

    /// Réunit les sous-titres trop courts avec le suivant : un mot seul qui clignote
    /// une demi-seconde est illisible, et c'est la marque d'un sous-titrage bâclé.
    private static func merged(_ groups: [[CuePart]]) -> [[CuePart]] {
        var out: [[CuePart]] = []
        for group in groups {
            let letters = group.reduce(0) { $0 + $1.text.count + 1 }
            if letters < 16, var previous = out.last {
                let span = (group.last.map { $0.start + $0.duration } ?? 0) - (previous.first?.start ?? 0)
                let together = previous.reduce(0) { $0 + $1.text.count + 1 } + letters
                // On ne réunit que si la ligne reste lisible et courte dans le temps.
                if together <= 84, span <= 6.5 {
                    previous.append(contentsOf: group)
                    out[out.count - 1] = previous
                    continue
                }
            }
            out.append(group)
        }
        return out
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
                var output = FileManager.default.temporaryDirectory
                    .appendingPathComponent("faxel-lang-\(UUID().uuidString).wav")
                if !AudioPrep.speechClip(from: asset, start: start, length: length, to: output) {
                    try? FileManager.default.removeItem(at: output)
                    let backup = FileManager.default.temporaryDirectory
                        .appendingPathComponent("faxel-lang-\(UUID().uuidString).m4a")
                    guard AudioPrep.fallbackClip(from: asset, start: start, length: length, to: backup) else {
                        try? FileManager.default.removeItem(at: backup)
                        DispatchQueue.main.async { completion(nil) }
                        return
                    }
                    output = backup
                }
                let clip = output
                score(clip, candidates: candidates, index: 0, best: nil, bestScore: 0) { winner in
                    try? FileManager.default.removeItem(at: clip)
                    DispatchQueue.main.async { completion(winner) }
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
