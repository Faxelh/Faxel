import Foundation
import Security

/// Voix IA en ligne pour le doublage (OpenAI, modèle gpt-4o-mini-tts) : voix neuronales très
/// naturelles, dans toutes les langues. Il faut une clé du service, gardée dans le trousseau
/// de l'iPhone. Le texte des sous-titres est envoyé au service ; l'audio revient en MP3.
enum CloudVoice {
    /// Voix proposées : (identifiant, nom affiché).
    static let voices: [(String, String)] = [
        ("onyx", "Onyx (homme, grave)"), ("ash", "Ash (homme)"), ("echo", "Echo (homme, clair)"),
        ("ballad", "Ballad (homme, doux)"), ("nova", "Nova (femme)"), ("coral", "Coral (femme, chaleureuse)"),
        ("shimmer", "Shimmer (femme, claire)"), ("sage", "Sage (femme, posée)"), ("alloy", "Alloy (neutre)"),
        ("fable", "Fable (conteur)"),
    ]

    private static let account = "openai-tts"

    static var apiKey: String? {
        get {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
            return key
        }
        set {
            let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
            SecItemDelete(base as CFDictionary)
            guard let value = newValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
            var add = base
            add[kSecValueData as String] = Data(value.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    /// Doublage par voix IA demandé et possible.
    static var enabled: Bool {
        (UserDefaults.standard.object(forKey: "dubCloud") as? Bool ?? false) && apiKey != nil
    }

    static var mainVoice: String { UserDefaults.standard.string(forKey: "dubCloudVoice") ?? "onyx" }
    static var otherVoice: String { UserDefaults.standard.string(forKey: "dubCloudVoice2") ?? "nova" }

    private static var folder: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("faxel-dub", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func clearCache() { try? FileManager.default.removeItem(at: folder) }

    enum Failure: LocalizedError {
        case noKey, refused(Int), empty
        var errorDescription: String? {
            switch self {
            case .noKey: return L("Ajoutez votre clé dans les réglages du doublage.")
            case .refused(let code) where code == 401: return L("Clé refusée par le service. Vérifiez-la.")
            case .refused(let code) where code == 429: return L("Quota du service atteint. Réessayez plus tard.")
            case .refused(let code): return L("Le service de voix a répondu {code}.", ["code": "\(code)"])
            case .empty: return L("Le service de voix n'a rien renvoyé.")
            }
        }
    }

    /// Fabrique (ou reprend du cache) l'audio d'une réplique. Renvoie un fichier MP3.
    static func audio(for text: String, voice: String, language: String) async throws -> URL {
        guard let key = apiKey else { throw Failure.noKey }
        let name = String(format: "%08x", (voice + "|" + text).hashValue & 0x7fffffff) + ".mp3"
        let target = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/speech")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": "gpt-4o-mini-tts",
            "voice": voice,
            "input": text,
            "response_format": "mp3",
            "instructions": "You are a professional film dubbing actor. Speak naturally in \(language), "
                + "with the emotion of the scene, never robotic, at a natural conversational pace.",
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure.refused(code) }
        guard data.count > 200 else { throw Failure.empty }
        try data.write(to: target, options: .atomic)
        return target
    }
}
