import AVFoundation
import Foundation

/// Doublage : lit à voix haute les sous-titres traduits pendant que la voix d'origine est coupée.
/// Deux moteurs : les voix IA en ligne (très naturelles, clé du service requise), préparées
/// à l'avance réplique par réplique ; sinon les meilleures voix de l'iPhone (Premium, Améliorées).
/// La voix suit la lecture : pause, reprise et avance dans la vidéo.
final class VoiceDubber: NSObject, ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var languageCode = "fr-FR"
    /// Dernière erreur du service en ligne (le doublage continue alors avec la voix de l'iPhone).
    @Published private(set) var cloudError: String?

    private let synth = AVSpeechSynthesizer()
    private var cues: [SubtitleCue] = []
    private var lastIndex = -1
    private var lastTime = 0.0
    private var savedVolume: Float = 1
    private var ducking = false
    /// Fin prévue de la phrase en cours de lecture (pour enchaîner sans couper).
    private var speakingUntil = 0.0

    // Voix IA en ligne
    private var useCloud = false
    private var ready: [Int: URL] = [:]
    private var pending: Set<Int> = []
    private var audioPlayer: AVAudioPlayer?
    private var generation = 0

    /// Niveau de la voix d'origine sous le doublage : 0 = coupée.
    static var originalVolume: Float {
        Float(UserDefaults.standard.object(forKey: "dubOriginalVolume") as? Double ?? 0)
    }

    /// Voix installées pour la langue, les plus naturelles d'abord : Premium, puis Améliorées,
    /// la région exacte (fr-FR avant fr-CA), sans les voix « fantaisie » ni Eloquence.
    static func voices(for language: String = "fr-FR") -> [AVSpeechSynthesisVoice] {
        let prefix = String(language.prefix(2))
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(prefix) }
            .filter { voice in
                let id = voice.identifier.lowercased()
                return !id.contains("eloquence") && !id.contains("speech.synthesis.voice")
            }
            .sorted { a, b in
                if a.quality.rawValue != b.quality.rawValue { return a.quality.rawValue > b.quality.rawValue }
                return (a.language == language ? 1 : 0) > (b.language == language ? 1 : 0)
            }
    }

    /// Vrai si une voix Premium ou Améliorée est installée pour cette langue.
    static func hasNaturalVoice(for language: String) -> Bool {
        voices(for: language).contains { $0.quality != .default }
    }

    func start(cues: [SubtitleCue], language: String = "fr-FR", player: AVPlayer) {
        stop(player: player)
        guard !cues.isEmpty else { return }
        self.cues = cues.sorted { $0.start < $1.start }
        languageCode = language
        lastIndex = -1
        lastTime = 0
        cloudError = nil
        useCloud = CloudVoice.enabled
        ready = [:]
        pending = []
        generation += 1
        isActive = true
        duck(player, true)
        if useCloud { prefetch(from: player.currentTime().seconds) }
    }

    func stop(player: AVPlayer) {
        synth.stopSpeaking(at: .immediate)
        audioPlayer?.stop()
        audioPlayer = nil
        duck(player, false)
        cues = []
        lastIndex = -1
        speakingUntil = 0
        generation += 1
        isActive = false
    }

    /// Appelé à chaque pas de lecture (environ 5 fois par seconde).
    func tick(time: Double, playing: Bool, player: AVPlayer) {
        guard isActive else { return }
        defer { lastTime = time }

        if !playing {
            if synth.isSpeaking && !synth.isPaused { synth.pauseSpeaking(at: .word) }
            if audioPlayer?.isPlaying == true { audioPlayer?.pause() }
            return
        }
        if synth.isPaused { synth.continueSpeaking() }
        if let audio = audioPlayer, !audio.isPlaying, time < speakingUntil { audio.play() }

        // Saut dans la vidéo : on coupe la voix en cours et on repart de là.
        if abs(time - lastTime) > 1.5 {
            synth.stopSpeaking(at: .immediate)
            audioPlayer?.stop()
            audioPlayer = nil
            lastIndex = -1
        }
        if useCloud { prefetch(from: time) }
        // On démarre la phrase un peu avant son sous-titre : la voix tombe en même temps que l'image.
        guard let index = cues.firstIndex(where: { time >= $0.start - 0.25 && time < $0.end }) else { return }
        guard index != lastIndex else { return }
        let cue = cues[index]
        // Phrase déjà presque passée (on vient d'arriver dedans) : on la saute plutôt que de parler en retard.
        let span = max(0.4, cue.end - cue.start)
        if time > cue.start + span * 0.6 {
            lastIndex = index
            return
        }
        lastIndex = index
        if useCloud, let url = ready[index], playCloud(url, cue: cue, player: player) { return }
        speak(cue, at: time, player: player)
    }

    // MARK: - Voix IA en ligne

    private static func spoken(_ cue: SubtitleCue) -> String {
        cue.text.components(separatedBy: "\n")
            .filter { line in
                let l = line.trimmingCharacters(in: .whitespaces)
                return !(l.hasPrefix("[") && l.hasSuffix("]"))   // sons de la scène : pas lus
            }
            .joined(separator: " ")
            .replacingOccurrences(of: "♪", with: "")
            .replacingOccurrences(of: "- ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isOtherSpeaker(_ cue: SubtitleCue) -> Bool {
        cue.text.hasPrefix("-") || cue.text.hasPrefix("–")
    }

    /// Prépare l'audio des prochaines répliques (au plus 3 en même temps, 25 répliques d'avance).
    private func prefetch(from time: Double) {
        guard let first = cues.firstIndex(where: { $0.end > time }) else { return }
        let window = first..<min(cues.count, first + 25)
        let language = Locale(identifier: "fr").localizedString(forIdentifier: languageCode) ?? languageCode
        let current = generation
        for index in window where ready[index] == nil && !pending.contains(index) {
            guard pending.count < 3 else { break }
            let cue = cues[index]
            let text = Self.spoken(cue)
            guard !text.isEmpty else { continue }
            pending.insert(index)
            let voice = Self.isOtherSpeaker(cue) ? CloudVoice.otherVoice : CloudVoice.mainVoice
            Task { [weak self] in
                do {
                    let url = try await CloudVoice.audio(for: text, voice: voice, language: language)
                    await MainActor.run {
                        guard let self = self, self.generation == current else { return }
                        self.pending.remove(index)
                        self.ready[index] = url
                    }
                } catch {
                    await MainActor.run {
                        guard let self = self, self.generation == current else { return }
                        self.pending.remove(index)
                        self.cloudError = error.localizedDescription
                        // Clé refusée ou quota : on passe à la voix de l'iPhone pour la suite.
                        if case CloudVoice.Failure.refused(let code) = error, code == 401 || code == 429 {
                            self.useCloud = false
                        }
                    }
                }
            }
        }
    }

    private func playCloud(_ url: URL, cue: SubtitleCue, player: AVPlayer) -> Bool {
        guard let audio = try? AVAudioPlayer(contentsOf: url) else { return false }
        synth.stopSpeaking(at: .immediate)
        audioPlayer?.stop()
        // La réplique tient dans son sous-titre : un peu plus rapide si elle déborde (jusqu'à 1,3×).
        let slot = max(0.8, cue.end - cue.start + 0.4)
        let speed = Double(player.rate > 0 ? player.rate : 1)
        audio.enableRate = true
        audio.rate = Float(min(1.3, max(1.0, audio.duration / slot)) * min(2, max(0.5, speed)))
        audio.volume = 1
        audio.prepareToPlay()
        audio.play()
        audioPlayer = audio
        speakingUntil = cue.start + audio.duration / Double(audio.rate)
        return true
    }

    // MARK: - Voix de l'iPhone

    private func speak(_ cue: SubtitleCue, at time: Double, player: AVPlayer) {
        let text = Self.spoken(cue)
        guard !text.isEmpty else { return }
        // La phrase précédente se termine juste : on enchaîne au lieu de la couper au milieu d'un mot.
        if synth.isSpeaking && time > speakingUntil + 0.35 {
            synth.stopSpeaking(at: .word)
        }
        let utterance = AVSpeechUtterance(string: text)
        let all = Self.voices(for: languageCode)
        let saved = UserDefaults.standard.string(forKey: "dubVoiceId") ?? ""
        let main = AVSpeechSynthesisVoice(identifier: saved) ?? all.first ?? AVSpeechSynthesisVoice(language: languageCode)
        // Deux voix : un sous-titre qui commence par un tiret est une autre personne qui parle,
        // comme au cinéma. On prend alors une voix de l'autre genre, la meilleure disponible.
        if Self.isOtherSpeaker(cue), UserDefaults.standard.object(forKey: "dubTwoVoices") as? Bool ?? true {
            let otherGender = all.first { $0.identifier != main?.identifier && $0.gender != main?.gender && $0.gender != .unspecified }
            let other = otherGender ?? all.first { $0.identifier != main?.identifier }
            utterance.voice = other ?? main
            utterance.pitchMultiplier = other == nil ? 1.15 : 1
        } else {
            utterance.voice = main
            utterance.pitchMultiplier = 1
        }
        // La voix s'adapte à la durée du sous-titre, et suit la vitesse de la vidéo. Les voix
        // Premium sonnent mieux près de leur vitesse normale : on accélère moins.
        let duration = max(0.8, cue.end - cue.start)
        let needed = Double(text.count) / duration
        let speed = Double(player.rate > 0 ? player.rate : 1)
        let natural = utterance.voice.map { $0.quality != .default } ?? false
        let factor = min(natural ? 1.3 : 1.6, max(0.9, needed / 14)) * min(2, max(0.5, speed))
        utterance.rate = Float(min(0.62, max(0.44, Double(AVSpeechUtteranceDefaultSpeechRate) * factor)))
        utterance.volume = 1
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0.05
        speakingUntil = cue.end
        synth.speak(utterance)
    }

    private func duck(_ player: AVPlayer, _ on: Bool) {
        if on, !ducking {
            savedVolume = player.volume
            // Voix d'origine coupée par défaut ; un réglage permet de la garder très basse.
            player.volume = max(0, min(1, VoiceDubber.originalVolume))
            ducking = true
        } else if !on, ducking {
            player.volume = savedVolume
            ducking = false
        }
    }
}
