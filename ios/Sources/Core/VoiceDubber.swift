import AVFoundation
import Foundation

/// Doublage : lit à voix haute les sous-titres traduits (voix de synthèse d'iOS) pendant que
/// la voix d'origine est coupée. La voix suit la lecture : pause, reprise et avance dans la vidéo.
final class VoiceDubber: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var languageCode = "fr-FR"

    private let synth = AVSpeechSynthesizer()
    private var cues: [SubtitleCue] = []
    private var lastIndex = -1
    private var lastTime = 0.0
    private var savedVolume: Float = 1
    private var ducking = false
    /// Fin prévue de la phrase en cours de lecture (pour enchaîner sans couper).
    private var speakingUntil = 0.0
    /// Niveau de la voix d'origine sous le doublage : 0 = coupée.
    static var originalVolume: Float {
        Float(UserDefaults.standard.object(forKey: "dubOriginalVolume") as? Double ?? 0)
    }

    /// Voix françaises installées, les plus naturelles d'abord.
    static func voices(for language: String = "fr-FR") -> [AVSpeechSynthesisVoice] {
        let prefix = String(language.prefix(2))
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(prefix) }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }

    func start(cues: [SubtitleCue], language: String = "fr-FR", player: AVPlayer) {
        stop(player: player)
        guard !cues.isEmpty else { return }
        self.cues = cues.sorted { $0.start < $1.start }
        languageCode = language
        lastIndex = -1
        lastTime = 0
        isActive = true
        duck(player, true)
    }

    func stop(player: AVPlayer) {
        synth.stopSpeaking(at: .immediate)
        duck(player, false)
        cues = []
        lastIndex = -1
        speakingUntil = 0
        isActive = false
    }

    /// Appelé à chaque pas de lecture (environ 5 fois par seconde).
    func tick(time: Double, playing: Bool, player: AVPlayer) {
        guard isActive else { return }
        defer { lastTime = time }

        if !playing {
            if synth.isSpeaking && !synth.isPaused { synth.pauseSpeaking(at: .word) }
            return
        }
        if synth.isPaused { synth.continueSpeaking() }

        // Saut dans la vidéo : on coupe la voix en cours et on repart de là.
        if abs(time - lastTime) > 1.5 {
            synth.stopSpeaking(at: .immediate)
            lastIndex = -1
        }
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
        speak(cue, at: time, player: player)
    }

    private func speak(_ cue: SubtitleCue, at time: Double, player: AVPlayer) {
        let text = cue.text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "♪", with: "")
            .replacingOccurrences(of: "- ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // La phrase précédente se termine juste : on enchaîne au lieu de la couper au milieu d'un mot.
        if synth.isSpeaking && time > speakingUntil + 0.35 {
            synth.stopSpeaking(at: .word)
        }
        let utterance = AVSpeechUtterance(string: text)
        let saved = UserDefaults.standard.string(forKey: "dubVoiceId") ?? ""
        let main = AVSpeechSynthesisVoice(identifier: saved)
            ?? Self.voices(for: languageCode).first
            ?? AVSpeechSynthesisVoice(language: languageCode)
        // Deux voix : un sous-titre qui commence par un tiret est une autre personne qui parle,
        // comme au cinéma. On alterne alors vers une deuxième voix pour suivre le dialogue.
        let other = cue.text.hasPrefix("-") || cue.text.hasPrefix("–")
        if other, UserDefaults.standard.object(forKey: "dubTwoVoices") as? Bool ?? true {
            let all = Self.voices(for: languageCode)
            utterance.voice = all.first { $0.identifier != main?.identifier } ?? main
            // Même voix de secours : on la distingue par la hauteur.
            utterance.pitchMultiplier = utterance.voice?.identifier == main?.identifier ? 1.18 : 1.05
        } else {
            utterance.voice = main
            utterance.pitchMultiplier = 1
        }
        // La voix s'adapte à la durée du sous-titre, et suit la vitesse de la vidéo.
        let duration = max(0.8, cue.end - cue.start)
        let needed = Double(text.count) / duration
        let speed = Double(player.rate > 0 ? player.rate : 1)
        let factor = min(1.6, max(0.85, needed / 14)) * min(2, max(0.5, speed))
        utterance.rate = Float(min(0.68, max(0.40, Double(AVSpeechUtteranceDefaultSpeechRate) * factor)))
        utterance.volume = 1
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0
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
