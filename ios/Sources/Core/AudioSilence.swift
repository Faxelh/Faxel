import AVFoundation
import Foundation

/// Carte du niveau sonore d'une vidéo, une valeur toutes les 250 ms.
/// Elle sert à couper les segments de transcription dans les silences (jamais au milieu
/// d'un mot) et à sauter les passages sans parole, ce qui accélère beaucoup un long film.
enum AudioSilence {

    /// Durée représentée par une valeur de la carte.
    static let step = 0.25

    /// Niveaux sonores de 0 à 1, une valeur toutes les 250 ms. Vide si la lecture échoue.
    /// `limit` en secondes (0 = tout le film) : utile pour ne lire que le début.
    static func levels(of asset: AVAsset, limit: Double = 0) -> [Float] {
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        if limit > 0 {
            reader.timeRange = CMTimeRange(start: .zero,
                                           duration: CMTime(seconds: limit, preferredTimescale: 600))
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 8_000,
            AVNumberOfChannelsKey: 1,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        let samplesPerSlot = Int(8_000 * step)
        var out: [Float] = []
        var sum = 0.0
        var counted = 0
        var leftover: [Int16] = []

        let maxSlots = limit > 0 ? Int(limit / step) + 1 : Int.max
        while reader.status == .reading, out.count < maxSlots,
              let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var bytes = [Int16](repeating: 0, count: length / 2)
            _ = bytes.withUnsafeMutableBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return 0 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
            }
            leftover.append(contentsOf: bytes)
            while leftover.count >= samplesPerSlot {
                sum = 0
                counted = 0
                for value in leftover[0..<samplesPerSlot] {
                    let v = Double(value) / 32_768.0
                    sum += v * v
                    counted += 1
                }
                out.append(Float((sum / Double(max(counted, 1))).squareRoot()))
                leftover.removeFirst(samplesPerSlot)
            }
        }
        if reader.status == .reading { reader.cancelReading() }
        return out
    }

    /// Seuil de silence : un peu au-dessus du bruit de fond du film.
    static func threshold(_ levels: [Float]) -> Float {
        guard !levels.isEmpty else { return 0.01 }
        let sorted = levels.sorted()
        // 15e centile : le fond sonore, musique douce comprise.
        let floorLevel = sorted[max(0, Int(Double(sorted.count) * 0.15) - 1)]
        return max(0.004, min(0.05, floorLevel * 1.6))
    }

    /// L'instant le plus silencieux autour de `time`, à `window` secondes près.
    /// Sert à couper un segment entre deux répliques plutôt qu'au milieu d'un mot.
    static func quietest(near time: Double, window: Double, levels: [Float]) -> Double {
        guard !levels.isEmpty else { return time }
        let center = Int(time / step)
        let span = Int(window / step)
        let from = max(0, center - span)
        let to = min(levels.count - 1, center + span)
        guard from < to else { return time }
        var bestIndex = center
        var bestValue = Float.greatestFiniteMagnitude
        for index in from...to {
            // À niveau égal, on préfère rester près du découpage prévu.
            let distance = Float(abs(index - center)) / Float(max(span, 1))
            let value = levels[index] + distance * 0.002
            if value < bestValue {
                bestValue = value
                bestIndex = index
            }
        }
        return Double(bestIndex) * step
    }

    /// Vrai si ce passage ne contient aucune parole : inutile de le transcrire.
    static func isSilent(from start: Double, length: Double, levels: [Float], threshold: Float) -> Bool {
        guard !levels.isEmpty, length > 0 else { return false }
        let from = max(0, Int(start / step))
        let to = min(levels.count - 1, Int((start + length) / step))
        guard from <= to else { return false }
        var loud = 0
        for index in from...to where levels[index] > threshold { loud += 1 }
        // Moins d'une seconde de son au-dessus du fond : rien à transcrire.
        return loud < Int(1.0 / step)
    }
}
