import AVFoundation
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// Demande de traduction envoyée au module de traduction d'iOS 18.
struct DubRequest: Equatable {
    let id = UUID()
    let source: String
    let target: String
    let cues: [SubtitleCue]
}

/// Doublage : transcrit la voix de la vidéo, traduit en français, puis lit la traduction
/// avec une voix de synthèse pendant que la voix d'origine est coupée.
struct DubbingView: View {
    @EnvironmentObject var video: VideoPlayerModel
    @Environment(\.dismiss) private var dismiss

    @AppStorage("videoSpeechLanguage") private var videoSpeechLanguage = "en-US"
    @AppStorage("dubVoiceId") private var voiceId = ""
    @AppStorage("dubOriginalVolume") private var originalVolume = 0.0
    @AppStorage("dubCloud") private var cloud = false
    @AppStorage("dubCloudVoice") private var cloudVoice = "onyx"
    @AppStorage("dubCloudVoice2") private var cloudVoice2 = "nova"
    @State private var keyText = ""
    @State private var hasKey = CloudVoice.apiKey != nil

    @State private var useCurrentSubtitles = false
    @State private var working = false
    @State private var stage = ""
    @State private var errorText: String?
    @State private var request: DubRequest?
    @State private var voices: [AVSpeechSynthesisVoice] = []

    /// Limites à connaître (affichées dans le panneau).
    private static let notes = [
        "La voix de synthèse n'imite pas les acteurs : ce n'est pas un vrai doublage de film comme sur Netflix, qui demande un service en ligne.",
        "iOS 18 ou plus est nécessaire pour la traduction sur l'iPhone. En dessous, seul un doublage à partir de sous-titres déjà en français est possible.",
        "Au premier usage, iOS télécharge les langues de traduction.",
        "La qualité dépend de la transcription : une vidéo avec de la musique ou du bruit sera moins bien reconnue.",
    ]

    private var sourceCode: String {
        if videoSpeechLanguage == "zh-CN" { return "zh-Hans" }
        return String(videoSpeechLanguage.split(separator: "-").first ?? "en")
    }

    var body: some View {
        NavigationStack {
            Form {
                if video.dubber.isActive {
                    Section {
                        Label(L("Le doublage en français est actif"), systemImage: "speaker.wave.2.fill")
                            .foregroundStyle(Color.brand)
                        Button(role: .destructive) {
                            video.dubber.stop(player: video.player)
                        } label: {
                            Label(L("Arrêter le doublage"), systemImage: "stop.circle")
                        }
                    }
                }
                Section {
                    Picker(L("Langue de la vidéo"), selection: $videoSpeechLanguage) {
                        Text("English").tag("en-US")
                        Text("한국어").tag("ko-KR")
                        Text("日本語").tag("ja-JP")
                        Text("中文").tag("zh-CN")
                        Text("Español").tag("es-ES")
                        Text("Deutsch").tag("de-DE")
                        Text("Русский").tag("ru-RU")
                        Text("Português").tag("pt-BR")
                        Text("Italiano").tag("it-IT")
                        Text("العربية").tag("ar-SA")
                        Text("Français").tag("fr-FR")
                    }
                    if !video.currentCues.isEmpty {
                        Toggle(L("Utiliser les sous-titres affichés"), isOn: $useCurrentSubtitles)
                    }
                } header: {
                    Text(L("Source"))
                }
                Section {
                    Toggle(L("Voix IA naturelles (en ligne)"), isOn: $cloud)
                    if cloud {
                        if hasKey {
                            HStack {
                                Label(L("Clé enregistrée"), systemImage: "key.fill").foregroundStyle(Color.brand)
                                Spacer()
                                Button(L("Retirer"), role: .destructive) {
                                    CloudVoice.apiKey = nil
                                    hasKey = false
                                }
                            }
                        } else {
                            SecureField(L("Clé OpenAI (sk-…)"), text: $keyText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button(L("Enregistrer la clé")) {
                                CloudVoice.apiKey = keyText
                                keyText = ""
                                hasKey = CloudVoice.apiKey != nil
                            }
                            .disabled(keyText.trimmingCharacters(in: .whitespaces).count < 20)
                            Link(L("Créer une clé sur platform.openai.com"),
                                 destination: URL(string: "https://platform.openai.com/api-keys")!)
                        }
                        Picker(L("Voix principale"), selection: $cloudVoice) {
                            ForEach(CloudVoice.voices, id: \.0) { Text($0.1).tag($0.0) }
                        }
                        Picker(L("Deuxième personne"), selection: $cloudVoice2) {
                            ForEach(CloudVoice.voices, id: \.0) { Text($0.1).tag($0.0) }
                        }
                    }
                    if let error = video.dubber.cloudError {
                        Text(error).font(.footnote).foregroundStyle(.orange)
                    }
                } header: {
                    Text(L("Voix IA"))
                }
                Section {
                    if !VoiceDubber.hasNaturalVoice(for: "fr-FR") {
                        Label(L("Pour une voix bien plus naturelle sans Internet, téléchargez une voix « Premium » : Réglages › Accessibilité › Contenu énoncé › Voix › Français."),
                              systemImage: "arrow.down.circle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    Picker(L("Voix française"), selection: $voiceId) {
                        Text(L("Automatique (la plus naturelle)")).tag("")
                        ForEach(voices, id: \.identifier) { voice in
                            Text(label(for: voice)).tag(voice.identifier)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L("Voix d'origine"))
                            Spacer()
                            Text(originalVolume < 0.03 ? L("Coupée")
                                 : L("{percent} %", ["percent": "\(Int(originalVolume * 100))"]))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $originalVolume, in: 0...0.5, step: 0.05)
                    }
                }
                Section {
                    if working {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(stage).font(.footnote)
                        }
                    }
                    if let errorText {
                        Text(errorText).font(.footnote).foregroundStyle(.red)
                    }
                    Button { start() } label: {
                        Label(L("Doubler en français"), systemImage: "person.wave.2.fill")
                    }
                    .disabled(working)
                }
                Section {
                    ForEach(Self.notes, id: \.self) { note in
                        Label(L(note), systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text(L("À savoir"))
                }
            }
            .navigationTitle(L("Doublage"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fermer")) { dismiss() }.disabled(working) } }
            .onAppear {
                voices = VoiceDubber.voices()
                useCurrentSubtitles = !video.currentCues.isEmpty
            }
            .background(translationHost)
        }
    }

    @ViewBuilder private var translationHost: some View {
        #if canImport(Translation)
        if #available(iOS 18.0, *), let request {
            DubTranslationHost(request: request, onDone: { cues in
                self.request = nil
                finish(cues)
            }, onFail: { message in
                self.request = nil
                fail(message)
            })
            .id(request.id)
        }
        #endif
    }

    private func label(for voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: return voice.name + " · " + L("Premium")
        case .enhanced: return voice.name + " · " + L("Améliorée")
        default: return voice.name
        }
    }

    // MARK: - Déroulé

    private func start() {
        guard let track = video.current else { return }
        errorText = nil
        working = true
        if useCurrentSubtitles, !video.currentCues.isEmpty {
            translateOrFinish(video.currentCues)
            return
        }
        stage = L("Transcription de la voix…")
        AISubtitleGenerator.generate(from: track.fileURL, localeIdentifier: videoSpeechLanguage, progress: { index, count in
            if index < 0 { return }
            stage = L("Transcription de la voix… {i}/{n}", ["i": "\(index + 1)", "n": "\(count)"])
        }) { result in
            switch result {
            case .success(let url):
                // Les sons de la scène ([Acclamations]…) ne sont pas lus par la voix de synthèse.
                let cues = SubtitleParser.load(url).compactMap { cue -> SubtitleCue? in
                    let lines = cue.text.components(separatedBy: "\n").filter {
                        let line = $0.trimmingCharacters(in: .whitespaces)
                        return !(line.hasPrefix("[") && line.hasSuffix("]"))
                    }
                    let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    return text.isEmpty ? nil : SubtitleCue(start: cue.start, end: cue.end, text: text)
                }
                try? FileManager.default.removeItem(at: url)
                guard !cues.isEmpty else { fail(L("Aucune parole n'a été reconnue dans cette vidéo.")); return }
                translateOrFinish(cues)
            case .failure(let error):
                fail(error.localizedDescription)
            }
        }
    }

    private func translateOrFinish(_ cues: [SubtitleCue]) {
        if sourceCode == "fr" {
            finish(cues)
            return
        }
        guard #available(iOS 18.0, *) else {
            fail(L("La traduction locale nécessite iOS 18 ou une version ultérieure."))
            return
        }
        stage = L("Traduction en français…")
        request = DubRequest(source: sourceCode, target: "fr", cues: cues)
    }

    private func finish(_ cues: [SubtitleCue]) {
        // Les sous-titres français sont aussi ajoutés au lecteur.
        if let url = Self.writeSRT(cues) {
            video.importSubtitle(url, tag: "fr.ia")
            try? FileManager.default.removeItem(at: url)
        }
        video.dubber.start(cues: cues, language: "fr-FR", player: video.player)
        working = false
        dismiss()
    }

    private func fail(_ message: String) {
        working = false
        errorText = message
    }

    static func writeSRT(_ cues: [SubtitleCue]) -> URL? {
        func stamp(_ t: Double) -> String {
            let ms = Int((max(0, t) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }
        let body = cues.enumerated().map { i, cue in
            "\(i + 1)\n\(stamp(cue.start)) --> \(stamp(cue.end))\n\(cue.text)"
        }.joined(separator: "\n\n") + "\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Faxel-doublage-\(UUID().uuidString).fr.srt")
        do { try body.write(to: url, atomically: true, encoding: .utf8) } catch { return nil }
        return url
    }
}

#if canImport(Translation)
/// Vue invisible qui exécute la traduction avec le module d'iOS 18.
@available(iOS 18.0, *)
private struct DubTranslationHost: View {
    let request: DubRequest
    let onDone: ([SubtitleCue]) -> Void
    let onFail: (String) -> Void
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                configuration = TranslationSession.Configuration(
                    source: Locale.Language(identifier: request.source),
                    target: Locale.Language(identifier: request.target))
            }
            .translationTask(configuration) { session in
                do {
                    var out: [SubtitleCue] = []
                    for cue in request.cues {
                        let text = cue.text.replacingOccurrences(of: "\n", with: " ")
                        let response = try await session.translate(text)
                        out.append(SubtitleCue(start: cue.start, end: cue.end, text: response.targetText))
                    }
                    await MainActor.run { onDone(out) }
                } catch {
                    await MainActor.run { onFail(error.localizedDescription) }
                }
            }
    }
}
#endif
