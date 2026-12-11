import AVFoundation
import Foundation

/// Trouve automatiquement le générique d'une série, comme le « Passer l'intro » de Netflix.
///
/// Principe : deux épisodes d'une même série partagent exactement la même intro. On relève
/// la courbe du niveau sonore du début de deux épisodes, puis on cherche le plus long passage
/// où les deux courbes se ressemblent. Ce passage, c'est le générique : la musique est
/// identique d'un épisode à l'autre, alors que les dialogues, eux, sont tous différents.
enum IntroFinder {

    /// On ne regarde que le début : une intro ne se trouve jamais après 8 minutes.
    private static let lookahead: Double = 480

    /// Durées acceptables pour un générique.
    private static let shortest: Double = 12
    private static let longest: Double = 180

    /// Cherche l'intro commune à deux épisodes. Renvoie les secondes de début et de fin
    /// dans le premier épisode, ou `nil` si rien de convaincant n'a été trouvé.
    static func common(between first: URL, and second: URL) -> (start: Double, end: Double)? {
        let a = shape(of: first)
        let b = shape(of: second)
        guard a.count > 40, b.count > 40 else { return nil }
        return match(a, b)
    }

    /// Courbe du niveau sonore du début du film, mise à l'échelle pour que deux épisodes
    /// mixés à des volumes différents restent comparables.
    private static func shape(of url: URL) -> [Float] {
        let levels = AudioSilence.levels(of: AVURLAsset(url: url), limit: lookahead)
        guard !levels.isEmpty else { return [] }
        let average = levels.reduce(0, +) / Float(levels.count)
        guard average > 0.0005 else { return [] }
        return levels.map { min($0 / average, 4) }
    }

    /// Le plus long passage où les deux courbes se superposent, en essayant plusieurs décalages
    /// (le générique peut commencer quelques secondes plus tôt ou plus tard selon l'épisode).
    private static func match(_ a: [Float], _ b: [Float]) -> (start: Double, end: Double)? {
        let step = AudioSilence.step
        let slack = Int(20 / step)              // ± 20 secondes de décalage possible
        let minRun = Int(shortest / step)
        let maxRun = Int(longest / step)
        let tolerance: Float = 0.42             // écart toléré entre les deux courbes

        var bestStart = -1
        var bestLength = 0

        for offset in -slack...slack {
            var run = 0
            var runStart = 0
            for i in 0..<a.count {
                let j = i + offset
                guard j >= 0, j < b.count else {
                    run = 0
                    continue
                }
                if abs(a[i] - b[j]) <= tolerance {
                    if run == 0 { runStart = i }
                    run += 1
                    if run > bestLength, run <= maxRun {
                        bestLength = run
                        bestStart = runStart
                    }
                } else {
                    run = 0
                }
            }
        }

        guard bestLength >= minRun, bestStart >= 0 else { return nil }
        let start = Double(bestStart) * step
        let end = Double(bestStart + bestLength) * step
        // Une intro commence au début de l'épisode ou juste après une courte scène d'ouverture.
        guard start <= 300 else { return nil }
        return (start: max(0, start), end: min(end, lookahead))
    }
}
