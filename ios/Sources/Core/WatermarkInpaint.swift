import Foundation

/// « Effacer » : reconstruit le fond sous un logo ou un texte.
///
/// Méthode (mesurée sur des images de test, bien meilleure que flou ou copie d'une bande voisine) :
/// 1. on estime le fond lisse sous la zone en interpolant ses quatre bords (patch de Coons) ;
/// 2. un pixel est « logo » s'il s'écarte de cette estimation de plus d'un seuil, qui s'adapte au
///    grain de l'image autour de la zone ; on épaissit ce masque de quelques pixels ;
/// 3. chaque pixel « logo » est remplacé par la moyenne pondérée des pixels « propres » voisins,
///    ce qui garde la texture au lieu de la lisser.
enum WatermarkInpaint {
    /// Pixels à garder autour de la zone pour que l'algorithme voie le fond.
    static let margin = 8

    private static let radius = 6
    private static let spread: Float = 3.0
    private static let lambda: Float = 0.02
    private static let kernel: [Float] = {
        let r = WatermarkInpaint.radius
        let sp = WatermarkInpaint.spread
        var table = [Float](repeating: 0, count: (2 * r + 1) * (2 * r + 1))
        for dy in -r...r {
            for dx in -r...r {
                let d2 = Float(dx * dx + dy * dy)
                table[(dy + r) * (2 * r + 1) + dx + r] = d2 > Float(r * r) ? 0 : exp(-d2 / (2 * sp * sp))
            }
        }
        return table
    }()

    /// `px` : image RGBA 8 bits (lignes de haut en bas), la zone à effacer est [x0, x1) × [y0, y1).
    /// `strength` (0…1) : plus c'est haut, plus on retire de restes du logo (au risque de lisser davantage).
    static func erase(_ px: inout [UInt8], width W: Int, height H: Int,
                      x0: Int, y0: Int, x1: Int, y1: Int, strength: Double) {
        let bw = x1 - x0
        let bh = y1 - y0
        guard bw >= 2, bh >= 2, W >= bw, H >= bh, x0 >= 0, y0 >= 0, x1 <= W, y1 <= H,
              px.count >= W * H * 4 else { return }
        let src = px
        let s = Float(min(1, max(0, strength)))
        let k: Float = 4.0 - 1.5 * s
        let grow = 2 + Int((2 * s).rounded())

        func at(_ x: Int, _ y: Int, _ c: Int) -> Float {
            let xx = min(max(x, 0), W - 1)
            let yy = min(max(y, 0), H - 1)
            return Float(src[(yy * W + xx) * 4 + c])
        }

        // 1. Estimation du fond : les quatre bords de la zone (3 px juste à l'extérieur).
        let t = 3
        var left = [Float](repeating: 0, count: bh * 3)
        var right = left
        var top = [Float](repeating: 0, count: bw * 3)
        var bottom = top
        for c in 0..<3 {
            for y in 0..<bh {
                var a: Float = 0
                var b: Float = 0
                for i in 1...t {
                    a += at(x0 - i, y0 + y, c)
                    b += at(x1 - 1 + i, y0 + y, c)
                }
                left[y * 3 + c] = a / Float(t)
                right[y * 3 + c] = b / Float(t)
            }
            for x in 0..<bw {
                var a: Float = 0
                var b: Float = 0
                for i in 1...t {
                    a += at(x0 + x, y0 - i, c)
                    b += at(x0 + x, y1 - 1 + i, c)
                }
                top[x * 3 + c] = a / Float(t)
                bottom[x * 3 + c] = b / Float(t)
            }
        }
        func corner(_ cx: Int, _ cy: Int, _ c: Int) -> Float {
            var sum: Float = 0
            for j in 1...t {
                for i in 1...t {
                    sum += at(cx + i, cy + j, c)
                }
            }
            return sum / Float(t * t)
        }
        var cLT = [Float](repeating: 0, count: 3)
        var cRT = cLT
        var cLB = cLT
        var cRB = cLT
        for c in 0..<3 {
            cLT[c] = corner(x0 - t - 1, y0 - t - 1, c)
            cRT[c] = corner(x1 - 1, y0 - t - 1, c)
            cLB[c] = corner(x0 - t - 1, y1 - 1, c)
            cRB[c] = corner(x1 - 1, y1 - 1, c)
        }
        func smooth(_ a: [Float], count: Int) -> [Float] {
            var out = a
            for i in 0..<count {
                for c in 0..<3 {
                    var sum: Float = 0
                    for j in -2...2 {
                        sum += a[min(max(i + j, 0), count - 1) * 3 + c]
                    }
                    out[i * 3 + c] = sum / 5
                }
            }
            return out
        }
        left = smooth(left, count: bh)
        right = smooth(right, count: bh)
        top = smooth(top, count: bw)
        bottom = smooth(bottom, count: bw)

        var estimate = [Float](repeating: 0, count: bw * bh * 3)
        for y in 0..<bh {
            let v = (Float(y) + 0.5) / Float(bh)
            for x in 0..<bw {
                let u = (Float(x) + 0.5) / Float(bw)
                let iu: Float = 1 - u
                let iv: Float = 1 - v
                for c in 0..<3 {
                    let upper: Float = iu * iv * cLT[c] + u * iv * cRT[c]
                    let lower: Float = iu * v * cLB[c] + u * v * cRB[c]
                    let horizontal: Float = iu * left[y * 3 + c] + u * right[y * 3 + c]
                    let vertical: Float = iv * top[x * 3 + c] + v * bottom[x * 3 + c]
                    estimate[(y * bw + x) * 3 + c] = horizontal + vertical - (upper + lower)
                }
            }
        }

        // 2. Seuil adapté au grain de l'image autour de la zone (écart-type du détail fin sur 6 px).
        let binomial: [Float] = [1, 4, 6, 4, 1]
        var sum: Float = 0
        var sumSquares: Float = 0
        var count: Float = 0
        let ring = 6
        for y in (y0 - ring)..<(y1 + ring) {
            for x in (x0 - ring)..<(x1 + ring) {
                if x >= x0 && x < x1 && y >= y0 && y < y1 { continue }
                if x < 0 || x >= W || y < 0 || y >= H { continue }
                for c in 0..<3 {
                    var blurred: Float = 0
                    for dy in -2...2 {
                        for dx in -2...2 {
                            blurred += binomial[dy + 2] * binomial[dx + 2] * at(x + dx, y + dy, c)
                        }
                    }
                    let detail = at(x, y, c) - blurred / 256
                    sum += detail
                    sumSquares += detail * detail
                    count += 1
                }
            }
        }
        var sigma: Float = 0
        if count > 0 {
            let mean = sum / count
            sigma = max(0, sumSquares / count - mean * mean).squareRoot()
        }
        let tau = min(90, max(12, k * sigma))

        func difference(_ qx: Int, _ qy: Int, _ index: Int) -> Float {
            var worst: Float = 0
            for c in 0..<3 {
                worst = max(worst, abs(at(qx, qy, c) - estimate[index + c]))
            }
            return worst
        }

        // 3. Masque « logo » épaissi, puis remplissage par les voisins propres.
        let side = 2 * radius + 1
        for y in 0..<bh {
            for x in 0..<bw {
                let index = (y * bw + x) * 3
                var isLogo = false
                search: for dy in -grow...grow {
                    for dx in -grow...grow where dx * dx + dy * dy <= grow * grow + 1 {
                        if difference(x0 + x + dx, y0 + y + dy, index) > tau {
                            isLogo = true
                            break search
                        }
                    }
                }
                guard isLogo else { continue }
                var numerator: (Float, Float, Float) = (0, 0, 0)
                var denominator: Float = 0
                for dy in -radius...radius {
                    for dx in -radius...radius {
                        let weight = kernel[(dy + radius) * side + dx + radius]
                        if weight == 0 { continue }
                        let qx = x0 + x + dx
                        let qy = y0 + y + dy
                        if difference(qx, qy, index) > tau { continue }
                        numerator.0 += weight * at(qx, qy, 0)
                        numerator.1 += weight * at(qx, qy, 1)
                        numerator.2 += weight * at(qx, qy, 2)
                        denominator += weight
                    }
                }
                let target = ((y0 + y) * W + x0 + x) * 4
                let denom = denominator + lambda
                px[target] = clamp((numerator.0 + lambda * estimate[index]) / denom)
                px[target + 1] = clamp((numerator.1 + lambda * estimate[index + 1]) / denom)
                px[target + 2] = clamp((numerator.2 + lambda * estimate[index + 2]) / denom)
            }
        }
    }

    private static func clamp(_ value: Float) -> UInt8 {
        UInt8(min(255, max(0, value.rounded())))
    }
}
