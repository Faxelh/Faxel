import Foundation

/// Mise en forme des sous-titres, partagée par la génération, la traduction et la lecture :
/// typographie et découpe en deux lignes équilibrées, comme dans le sous-titrage professionnel.
enum SubtitleStyle {

    /// Typographie : espace fine avant ? ! ; :, pas d'espace avant . et ,,
    /// et apostrophe courbe, comme dans un sous-titre soigné.
    static func typography(_ text: String, french: Bool) -> String {
        var out = text
        out = out.replacingOccurrences(of: " +([,.])", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: " +", with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: "'", with: "\u{2019}")
        if french {
            // Espace fine insécable avant les ponctuations doubles.
            out = out.replacingOccurrences(of: "\\s*([;:?!])", with: "\u{202F}$1", options: .regularExpression)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// Met le texte sur deux lignes d'environ 42 caractères, comme à la télévision.
    static func wrap(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > 42 else { return clean }
        let words = clean.split(separator: " ").map(String.init)
        guard words.count > 1 else { return clean }
        // Coupure équilibrée : on cherche le point où les deux lignes sont les plus proches
        // en longueur, en préférant une fin de proposition (virgule, point…).
        var best = 1
        var bestScore = Double.greatestFiniteMagnitude
        for cut in 1..<words.count {
            let left = words[0..<cut].joined(separator: " ")
            let right = words[cut...].joined(separator: " ")
            if left.count > 42 || right.count > 42 { continue }
            var score = Double(abs(left.count - right.count))
            if left.hasSuffix(",") || left.hasSuffix(";") || left.hasSuffix(":") { score -= 12 }
            if left.hasSuffix(".") || left.hasSuffix("!") || left.hasSuffix("?") { score -= 16 }
            // On évite de séparer un mot de l'article ou de la préposition qui le précède.
            let attachés = ["le", "la", "les", "un", "une", "des", "de", "du", "à", "au", "aux", "et", "ou",
                     "mon", "ma", "mes", "ton", "ta", "tes", "son", "sa", "ses", "ce", "cet", "cette"]
            if let lastWord = words[0..<cut].last?.lowercased(), attachés.contains(lastWord) { score += 20 }
            if score < bestScore { bestScore = score; best = cut }
        }
        if bestScore == Double.greatestFiniteMagnitude {
            // Aucune coupure ne tient en deux lignes de 42 : on coupe au milieu des mots.
            best = max(1, words.count / 2)
        }
        let first = words[0..<best].joined(separator: " ")
        let second = words[best...].joined(separator: " ")
        return first + "\n" + second
    }
}
