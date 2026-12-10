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
        guard let index = cues.firstIndex(where: { time >= $0.start - 0.05 && time < $0.end }) else { return }
        guard index != lastIndex else { return }
        lastIndex = index
        speak(cues[index])
    }

    private func speak(_ cue: SubtitleCue) {
        let text = cue.text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "♪", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        synth.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        let saved = UserDefaults.standard.string(forKey: "dubVoiceId") ?? ""
        utterance.voice = AVSpeechSynthesisVoice(identifier: saved)
            ?? Self.voices(for: languageCode).first
            ?? AVSpeechSynthesisVoice(language: languageCode)
        // La voix s'adapte à la durée du sous-titre : plus rapide si la phrase est longue.
        let duration = max(0.8, cue.end - cue.start)
        let needed = Double(text.count) / duration
        let factor = min(1.5, max(0.85, needed / 14))
        utterance.rate = Float(min(0.62, max(0.42, Double(AVSpeechUtteranceDefaultSpeechRate) * factor)))
        utterance.volume = 1
        synth.speak(utterance)
    }

    private func duck(_ player: AVPlayer, _ on: Bool) {
        if on, !ducking {
            savedVolume = player.volume
            player.volume = 0   // la voix d'origine est coupée : seule la voix française s'entend
            ducking = true
        } else if !on, ducking {
            player.volume = savedVolume
            ducking = false
        }
    }
}
