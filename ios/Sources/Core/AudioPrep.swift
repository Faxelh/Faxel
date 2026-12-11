import AVFoundation
import Foundation

/// Prépare le son pour la reconnaissance vocale : un extrait de la vidéo, ramené en
/// 16 kHz mono, nettoyé des graves et des aigus qui gênent, et remonté au bon niveau.
/// C'est ce qui fait la différence entre « on entend mal » et une transcription juste.
enum AudioPrep {

    /// Fréquence attendue par la reconnaissance vocale.
    static let rate: Double = 16_000

    /// Écrit un fichier WAV prêt pour la reconnaissance. Renvoie nil si l'extrait est illisible.
    static func speechClip(from asset: AVAsset, start: Double, length: Double, to url: URL) -> Bool {
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return false }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: length, preferredTimescale: 600))
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        // Copie garantie : sans elle, certains fichiers renvoient un bloc non contigu et illisible.
        output.alwaysCopiesSampleData = true
        guard reader.canAdd(output) else { return false }
        reader.add(output)
        guard reader.startReading() else { return false }

        var samples: [Float] = []
        samples.reserveCapacity(Int(rate * min(length, 60)))
        while reader.status == .reading, let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            guard bytes >= 2 else { continue }
            var chunk = [Int16](repeating: 0, count: bytes / 2)
            let copied = chunk.withUnsafeMutableBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: base)
            }
            guard copied == noErr else { continue }
            samples.append(contentsOf: chunk.map { Float($0) / 32_768.0 })
        }
        if reader.status == .reading { reader.cancelReading() }
        guard samples.count > Int(rate / 4) else { return false }

        clean(&samples)
        return writeWav(samples, to: url)
    }

    /// Extrait de secours, sans nettoyage : l'ancien chemin, au cas où la lecture directe
    /// du son échoue sur un fichier particulier. Mieux vaut une transcription moyenne que rien.
    static func fallbackClip(from asset: AVAsset, start: Double, length: Double, to url: URL) -> Bool {
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return false }
        export.outputURL = url
        export.outputFileType = .m4a
        export.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: length, preferredTimescale: 600))
        let wait = DispatchSemaphore(value: 0)
        export.exportAsynchronously { wait.signal() }
        _ = wait.wait(timeout: .now() + 60)
        return export.status == .completed
    }

    /// Passe-haut 120 Hz (coupe les basses de la musique), passe-bas 6 kHz (coupe le souffle),
    /// puis remontée du niveau pour que les dialogues faibles soient bien entendus.
    static func clean(_ samples: inout [Float]) {
        highPass(&samples, cutoff: 120)
        lowPass(&samples, cutoff: 6_000)
        normalise(&samples)
    }

    private static func highPass(_ x: inout [Float], cutoff: Double) {
        let dt = 1.0 / rate
        let rc = 1.0 / (2 * Double.pi * cutoff)
        let alpha = Float(rc / (rc + dt))
        var previousIn: Float = x.first ?? 0
        var previousOut: Float = 0
        for i in x.indices {
            let input = x[i]
            let out = alpha * (previousOut + input - previousIn)
            previousIn = input
            previousOut = out
            x[i] = out
        }
    }

    private static func lowPass(_ x: inout [Float], cutoff: Double) {
        let dt = 1.0 / rate
        let rc = 1.0 / (2 * Double.pi * cutoff)
        let alpha = Float(dt / (rc + dt))
        var previous: Float = x.first ?? 0
        for i in x.indices {
            previous += alpha * (x[i] - previous)
            x[i] = previous
        }
    }

    /// Niveau remonté vers une cible, sans saturer : la voix basse devient audible.
    private static func normalise(_ x: inout [Float]) {
        var sum: Double = 0
        for value in x { sum += Double(value * value) }
        let rms = (sum / Double(max(x.count, 1))).squareRoot()
        guard rms > 0.00001 else { return }
        let target = 0.12
        var gain = Float(min(12.0, target / rms))
        // On ne dépasse jamais le maximum : sinon la voix se déforme et la machine comprend moins bien.
        let peak = x.reduce(Float(0)) { max($0, abs($1)) }
        if peak * gain > 0.97 { gain = 0.97 / max(peak, 0.0001) }
        guard gain > 1.02 || gain < 0.98 else { return }
        for i in x.indices { x[i] *= gain }
    }

    /// Écrit un WAV 16 bits mono (le format que la reconnaissance avale le mieux).
    private static func writeWav(_ samples: [Float], to url: URL) -> Bool {
        var data = Data()
        let count = samples.count
        let byteCount = count * 2
        func append(_ string: String) { data.append(contentsOf: Array(string.utf8)) }
        func append32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append("RIFF"); append32(UInt32(36 + byteCount)); append("WAVE")
        append("fmt "); append32(16); append16(1); append16(1)
        append32(UInt32(rate)); append32(UInt32(rate) * 2); append16(2); append16(16)
        append("data"); append32(UInt32(byteCount))
        var pcm = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let clipped = max(-1, min(1, samples[i]))
            pcm[i] = Int16(clipped * 32_767)
        }
        pcm.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: $0.baseAddress, count: $0.count)) }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}
