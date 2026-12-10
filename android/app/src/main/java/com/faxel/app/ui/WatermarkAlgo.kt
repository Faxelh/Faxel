package com.faxel.app.ui

import android.graphics.Bitmap
import android.graphics.RectF
import android.media.MediaMetadataRetriever
import java.io.File
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** Une zone à traiter, en proportions de l'image (0…1, origine en haut à gauche), éventuellement limitée dans le temps. */
data class WmZone(
    val id: Long = System.nanoTime(),
    val rect: RectF,
    val startMs: Long? = null,
    val endMs: Long? = null,
) {
    fun isActive(timeMs: Long): Boolean = (startMs ?: Long.MIN_VALUE) <= timeMs && timeMs <= (endMs ?: Long.MAX_VALUE)
}

/**
 * « Effacer » : reconstruit le fond sous un logo ou un texte.
 * 1. On estime le fond lisse sous la zone en interpolant ses quatre bords (patch de Coons).
 * 2. Un pixel est « logo » s'il s'écarte de cette estimation de plus d'un seuil, qui s'adapte au grain
 *    de l'image autour de la zone ; on épaissit ce masque de quelques pixels.
 * 3. Chaque pixel « logo » est remplacé par la moyenne pondérée des pixels « propres » voisins.
 *
 * Même calcul que le shader GPU de l'export : l'aperçu montre ce que donnera la copie.
 */
object WatermarkInpaint {
    /** Pixels à garder autour de la zone pour que l'algorithme voie le fond. */
    const val MARGIN = 8
    private const val RADIUS = 6
    private const val SPREAD = 3f
    private const val LAMBDA = 0.02f
    private const val GRAIN_SCALE = 1.4f
    const val GRAIN_SAMPLES = 32
    const val GRAIN_OFFSET = 4

    private val KERNEL = FloatArray((2 * RADIUS + 1) * (2 * RADIUS + 1)).also { table ->
        for (dy in -RADIUS..RADIUS) for (dx in -RADIUS..RADIUS) {
            val d2 = (dx * dx + dy * dy).toFloat()
            table[(dy + RADIUS) * (2 * RADIUS + 1) + dx + RADIUS] =
                if (d2 > RADIUS * RADIUS) 0f else exp(-d2 / (2 * SPREAD * SPREAD))
        }
    }

    /** px : pixels ARGB (lignes de haut en bas). La zone à effacer est [x0, x1) × [y0, y1). */
    fun erase(px: IntArray, w: Int, h: Int, x0: Int, y0: Int, x1: Int, y1: Int, strength: Float) {
        val bw = x1 - x0
        val bh = y1 - y0
        if (bw < 2 || bh < 2 || x0 < 0 || y0 < 0 || x1 > w || y1 > h || px.size < w * h) return
        val src = px.copyOf()
        val s = strength.coerceIn(0f, 1f)
        val k = 4f - 1.5f * s
        val grow = 2 + (2 * s).roundToInt()

        fun at(x: Int, y: Int, c: Int): Float {
            val v = src[y.coerceIn(0, h - 1) * w + x.coerceIn(0, w - 1)]
            return when (c) {
                0 -> ((v shr 16) and 255).toFloat()
                1 -> ((v shr 8) and 255).toFloat()
                else -> (v and 255).toFloat()
            }
        }

        // 1. Estimation du fond : quatre bords (3 px juste à l'extérieur), lissés sur 5 px.
        val t = 3
        var left = FloatArray(bh * 3)
        var right = FloatArray(bh * 3)
        var top = FloatArray(bw * 3)
        var bottom = FloatArray(bw * 3)
        for (c in 0 until 3) {
            for (y in 0 until bh) {
                var a = 0f
                var b = 0f
                for (i in 1..t) {
                    a += at(x0 - i, y0 + y, c)
                    b += at(x1 - 1 + i, y0 + y, c)
                }
                left[y * 3 + c] = a / t
                right[y * 3 + c] = b / t
            }
            for (x in 0 until bw) {
                var a = 0f
                var b = 0f
                for (i in 1..t) {
                    a += at(x0 + x, y0 - i, c)
                    b += at(x0 + x, y1 - 1 + i, c)
                }
                top[x * 3 + c] = a / t
                bottom[x * 3 + c] = b / t
            }
        }
        fun corner(cx: Int, cy: Int, c: Int): Float {
            var sum = 0f
            for (j in 1..t) for (i in 1..t) sum += at(cx + i, cy + j, c)
            return sum / (t * t)
        }
        val cLT = FloatArray(3) { corner(x0 - t - 1, y0 - t - 1, it) }
        val cRT = FloatArray(3) { corner(x1 - 1, y0 - t - 1, it) }
        val cLB = FloatArray(3) { corner(x0 - t - 1, y1 - 1, it) }
        val cRB = FloatArray(3) { corner(x1 - 1, y1 - 1, it) }
        fun smooth(a: FloatArray, count: Int): FloatArray {
            val out = a.copyOf()
            for (i in 0 until count) for (c in 0 until 3) {
                var sum = 0f
                for (j in -2..2) sum += a[(i + j).coerceIn(0, count - 1) * 3 + c]
                out[i * 3 + c] = sum / 5f
            }
            return out
        }
        left = smooth(left, bh)
        right = smooth(right, bh)
        top = smooth(top, bw)
        bottom = smooth(bottom, bw)

        val estimate = FloatArray(bw * bh * 3)
        for (y in 0 until bh) {
            val v = (y + 0.5f) / bh
            for (x in 0 until bw) {
                val u = (x + 0.5f) / bw
                for (c in 0 until 3) {
                    val bilinear = (1 - u) * (1 - v) * cLT[c] + u * (1 - v) * cRT[c] + (1 - u) * v * cLB[c] + u * v * cRB[c]
                    estimate[(y * bw + x) * 3 + c] =
                        (1 - u) * left[y * 3 + c] + u * right[y * 3 + c] + (1 - v) * top[x * 3 + c] + v * bottom[x * 3 + c] - bilinear
                }
            }
        }

        // 2. Seuil adapté au grain de l'image autour de la zone : 32 points sur le contour, à 4 px de la zone.
        val w2 = (bw + 2 * GRAIN_OFFSET).toFloat()
        val h2 = (bh + 2 * GRAIN_OFFSET).toFloat()
        val perimeter = 2f * (w2 + h2)
        var acc = 0f
        for (i in 0 until GRAIN_SAMPLES) {
            val d = (i + 0.5f) / GRAIN_SAMPLES * perimeter
            val fx: Float
            val fy: Float
            when {
                d < w2 -> { fx = x0 - GRAIN_OFFSET + d; fy = (y0 - GRAIN_OFFSET).toFloat() }
                d < w2 + h2 -> { fx = (x1 + GRAIN_OFFSET - 1).toFloat(); fy = y0 - GRAIN_OFFSET + (d - w2) }
                d < 2 * w2 + h2 -> { fx = x1 + GRAIN_OFFSET - 1 - (d - w2 - h2); fy = (y1 + GRAIN_OFFSET - 1).toFloat() }
                else -> { fx = (x0 - GRAIN_OFFSET).toFloat(); fy = y1 + GRAIN_OFFSET - 1 - (d - 2 * w2 - h2) }
            }
            val sx = fx.toInt()
            val sy = fy.toInt()
            for (c in 0 until 3) {
                val centre = at(sx, sy, c)
                val mean = (at(sx - 1, sy, c) + at(sx + 1, sy, c) + at(sx, sy - 1, c) + at(sx, sy + 1, c)) / 4f
                acc += (centre - mean) * (centre - mean) / 3f
            }
        }
        val sigma = sqrt(acc / GRAIN_SAMPLES)
        val tau = (k * GRAIN_SCALE * sigma).coerceIn(12f, 90f)

        fun difference(qx: Int, qy: Int, index: Int): Float {
            var worst = 0f
            for (c in 0 until 3) worst = max(worst, abs(at(qx, qy, c) - estimate[index + c]))
            return worst
        }

        // 3. Masque « logo » épaissi, puis remplissage par les voisins propres.
        val side = 2 * RADIUS + 1
        for (y in 0 until bh) {
            for (x in 0 until bw) {
                val index = (y * bw + x) * 3
                var isLogo = false
                search@ for (dy in -grow..grow) {
                    for (dx in -grow..grow) {
                        if (dx * dx + dy * dy > grow * grow + 1) continue
                        if (difference(x0 + x + dx, y0 + y + dy, index) > tau) {
                            isLogo = true
                            break@search
                        }
                    }
                }
                if (!isLogo) continue
                var nr = 0f
                var ng = 0f
                var nb = 0f
                var den = 0f
                for (dy in -RADIUS..RADIUS) {
                    for (dx in -RADIUS..RADIUS) {
                        val weight = KERNEL[(dy + RADIUS) * side + dx + RADIUS]
                        if (weight == 0f) continue
                        val qx = x0 + x + dx
                        val qy = y0 + y + dy
                        if (difference(qx, qy, index) > tau) continue
                        nr += weight * at(qx, qy, 0)
                        ng += weight * at(qx, qy, 1)
                        nb += weight * at(qx, qy, 2)
                        den += weight
                    }
                }
                val denom = den + LAMBDA
                val r = ((nr + LAMBDA * estimate[index]) / denom).roundToInt().coerceIn(0, 255)
                val g = ((ng + LAMBDA * estimate[index + 1]) / denom).roundToInt().coerceIn(0, 255)
                val b = ((nb + LAMBDA * estimate[index + 2]) / denom).roundToInt().coerceIn(0, 255)
                px[(y0 + y) * w + x0 + x] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
            }
        }
    }
}

/** Détection automatique des logos fixes, et sélection d'un logo touché. */
object WatermarkDetector {
    private const val AW = 128

    data class Detection(val zones: List<WmZone>, val tooStatic: Boolean)

    /** Images en gris à largeur fixe, lues dans la vidéo. */
    private class Grabber(file: File) : java.io.Closeable {
        private val retriever = MediaMetadataRetriever().apply { setDataSource(file.absolutePath) }
        val w = AW
        var h = 0
            private set

        fun gray(ms: Long): IntArray? {
            val full = runCatching { retriever.getFrameAtTime(ms * 1000, MediaMetadataRetriever.OPTION_CLOSEST) }.getOrNull() ?: return null
            if (h == 0) h = max(8, (AW * full.height.toDouble() / max(full.width, 1)).roundToInt())
            val small = Bitmap.createScaledBitmap(full, w, h, true)
            if (small !== full) full.recycle()
            val px = IntArray(w * h)
            small.getPixels(px, 0, w, 0, 0, w, h)
            small.recycle()
            return IntArray(w * h) {
                val v = px[it]
                (((v shr 16) and 255) * 299 + ((v shr 8) and 255) * 587 + (v and 255) * 114) / 1000
            }
        }

        override fun close() {
            runCatching { retriever.release() }
        }
    }

    fun detect(file: File, durationMs: Long, sensitivity: Float): Detection {
        if (durationMs <= 500) return Detection(emptyList(), false)
        val grabber = runCatching { Grabber(file) }.getOrNull() ?: return Detection(emptyList(), false)
        grabber.use { g ->
            val windows = max(1, min(5, (durationMs / 3000).toInt()))
            val found = ArrayList<WmZone>()
            var previous = listOf<Pair<RectF, Int>>()
            var staticWindows = 0
            var analysed = 0
            for (wi in 0 until windows) {
                val t0 = durationMs * wi / windows
                val t1 = durationMs * (wi + 1) / windows
                val frames = ArrayList<IntArray>()
                for (k in 0 until 8) {
                    val t = min(t0 + (t1 - t0) * (k + 0.5) / 8, max(0L, durationMs - 50).toDouble()).toLong()
                    g.gray(t)?.let { frames.add(it) }
                }
                if (frames.size < 4 || g.h == 0) {
                    previous = emptyList()
                    continue
                }
                analysed++
                val result = analyse(frames, g.w, g.h, sensitivity)
                if (result.second) staticWindows++
                val current = ArrayList<Pair<RectF, Int>>()
                for (rect in result.first) {
                    val match = previous.firstOrNull { overlap(it.first, rect) > 0.5 }
                    if (match != null) {
                        val old = found[match.second]
                        found[match.second] = old.copy(endMs = t1)
                        current.add(rect to match.second)
                    } else {
                        found.add(WmZone(rect = rect, startMs = t0, endMs = t1))
                        current.add(rect to found.lastIndex)
                    }
                }
                previous = current
            }
            val margin = 300L
            val zones = found.take(8).map { zone ->
                val s = zone.startMs ?: 0L
                val e = zone.endMs ?: durationMs
                if (s <= 10 && e >= durationMs - 10) zone.copy(startMs = null, endMs = null)
                else zone.copy(startMs = max(0L, s - margin), endMs = min(durationMs, e + margin))
            }
            return Detection(zones, analysed > 0 && staticWindows == analysed && zones.isEmpty())
        }
    }

    private fun deviation(frames: List<IntArray>, n: Int): Pair<FloatArray, FloatArray> {
        val count = frames.size.toFloat()
        val mean = FloatArray(n)
        for (f in frames) for (i in 0 until n) mean[i] += f[i].toFloat()
        for (i in 0 until n) mean[i] /= count
        val dev = FloatArray(n)
        for (f in frames) for (i in 0 until n) {
            val d = f[i] - mean[i]
            dev[i] += d * d
        }
        for (i in 0 until n) dev[i] = sqrt(dev[i] / count)
        return mean to dev
    }

    private fun dilate(mask: BooleanArray, w: Int, h: Int): BooleanArray {
        val out = mask.copyOf()
        for (y in 0 until h) for (x in 0 until w) if (mask[y * w + x]) {
            for (dy in -1..1) for (dx in -1..1) {
                val nx = x + dx
                val ny = y + dy
                if (nx in 0 until w && ny in 0 until h) out[ny * w + nx] = true
            }
        }
        return out
    }

    private fun overlap(a: RectF, b: RectF): Float {
        val l = max(a.left, b.left)
        val t = max(a.top, b.top)
        val r = min(a.right, b.right)
        val bo = min(a.bottom, b.bottom)
        if (r <= l || bo <= t) return 0f
        val inter = (r - l) * (bo - t)
        val union = a.width() * a.height() + b.width() * b.height() - inter
        return if (union > 0f) inter / union else 0f
    }

    /** Zones candidates d'une tranche (proportions). Sur toute l'image : un logo n'est retenu que si son entourage bouge. */
    private fun analyse(frames: List<IntArray>, w: Int, h: Int, sensitivity: Float): Pair<List<RectF>, Boolean> {
        val n = w * h
        val sens = max(0.4f, sensitivity)
        val (mean, dev) = deviation(frames, n)
        val sorted = dev.sortedArray()
        val p75 = sorted[min(n - 1, n * 3 / 4)]
        if (p75 < 6f / sens) return emptyList<RectF>() to true

        val steady = (0.2f * p75).coerceIn(3f, 9f)
        val edge = 9f / sens
        val candidate = BooleanArray(n)
        if (w > 3 && h > 3) {
            for (y in 1 until h - 1) for (x in 1 until w - 1) {
                val i = y * w + x
                if (dev[i] >= steady) continue
                val gradient = abs(mean[i + 1] - mean[i - 1]) + abs(mean[i + w] - mean[i - w])
                if (gradient > edge) candidate[i] = true
            }
        }
        var grown = candidate
        repeat(max(2, (w / 40.0).roundToInt())) { grown = dilate(grown, w, h) }

        val seen = BooleanArray(n)
        val boxes = ArrayList<Pair<RectF, Int>>()
        val ring = max(3, (w / 20.0).roundToInt())
        val stack = ArrayList<Int>()
        for (start in 0 until n) {
            if (!grown[start] || seen[start]) continue
            stack.clear()
            stack.add(start)
            seen[start] = true
            var minX = w
            var maxX = 0
            var minY = h
            var maxY = 0
            var weight = 0
            while (stack.isNotEmpty()) {
                val i = stack.removeAt(stack.lastIndex)
                val x = i % w
                val y = i / w
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
                if (candidate[i]) weight++
                if (x + 1 < w && grown[i + 1] && !seen[i + 1]) { seen[i + 1] = true; stack.add(i + 1) }
                if (x - 1 >= 0 && grown[i - 1] && !seen[i - 1]) { seen[i - 1] = true; stack.add(i - 1) }
                if (y + 1 < h && grown[i + w] && !seen[i + w]) { seen[i + w] = true; stack.add(i + w) }
                if (y - 1 >= 0 && grown[i - w] && !seen[i - w]) { seen[i - w] = true; stack.add(i - w) }
            }
            val bw = (maxX - minX + 1).toFloat() / w
            val bh = (maxY - minY + 1).toFloat() / h
            if (weight < max(8, n / 1500) || bw > 0.6f || bh > 0.35f) continue

            // Test de l'entourage : autour d'un vrai logo, l'image bouge.
            var ringCount = 0
            var moving = 0
            for (y in max(0, minY - ring)..min(h - 1, maxY + ring)) {
                for (x in max(0, minX - ring)..min(w - 1, maxX + ring)) {
                    if (x in minX..maxX && y in minY..maxY) continue
                    ringCount++
                    if (dev[y * w + x] > 2 * steady) moving++
                }
            }
            if (ringCount > 0 && moving.toFloat() / ringCount < 0.5f) continue
            boxes.add(RectF(minX.toFloat() / w, minY.toFloat() / h, (maxX + 1).toFloat() / w, (maxY + 1).toFloat() / h) to weight)
        }
        boxes.sortByDescending { it.second }
        return boxes.take(3).map { it.first } to false
    }

    /**
     * Retrouve le logo touché : on cherche autour du doigt les détails fins qui ne bougent pas pendant
     * quelques secondes (ce qui retrouve aussi les logos translucides ou au centre). Null si rien de net.
     */
    fun select(file: File, durationMs: Long, timeMs: Long, tapX: Float, tapY: Float): RectF? {
        val grabber = runCatching { Grabber(file) }.getOrNull() ?: return null
        grabber.use { g ->
            val last = max(0L, durationMs - 50)
            val from = min(last, max(0L, timeMs - 1200))
            val to = min(last, max(from, timeMs + 1200))
            val frames = ArrayList<IntArray>()
            var nearest: IntArray? = null
            var gap = Long.MAX_VALUE
            for (k in 0 until 8) {
                val t = from + (to - from) * k / 7
                val gray = g.gray(t) ?: continue
                frames.add(gray)
                if (abs(t - timeMs) < gap) {
                    gap = abs(t - timeMs)
                    nearest = gray
                }
            }
            val frame = nearest ?: return null
            if (frames.isEmpty() || g.h == 0) return null
            val (_, dev) = deviation(frames, g.w * g.h)
            return pick(frame, dev, g.w, g.h, tapX, tapY)
        }
    }

    private fun median(values: List<Float>): Float = if (values.isEmpty()) 0f else values.sorted()[values.size / 2]

    private fun pick(frame: IntArray, dev: FloatArray, w: Int, h: Int, tapX: Float, tapY: Float): RectF? {
        val n = w * h
        val cx = tapX * w
        val cy = tapY * h
        val detail = FloatArray(n)
        for (y in 0 until h) for (x in 0 until w) {
            var sum = 0f
            for (dy in -2..2) for (dx in -2..2) sum += frame[(y + dy).coerceIn(0, h - 1) * w + (x + dx).coerceIn(0, w - 1)]
            detail[y * w + x] = abs(frame[y * w + x] - sum / 25f)
        }
        val reach = 0.22f * w
        val near = BooleanArray(n)
        val nearDetail = ArrayList<Float>()
        val nearDev = ArrayList<Float>()
        for (y in 0 until h) for (x in 0 until w) {
            val dx = x - cx
            val dy = y - cy
            if (dx * dx + dy * dy < reach * reach) {
                near[y * w + x] = true
                nearDetail.add(detail[y * w + x])
                nearDev.add(dev[y * w + x])
            }
        }
        if (nearDetail.isEmpty()) return null
        val threshold = max(6f, 2.5f * median(nearDetail))
        val local = median(nearDev)
        val useMotion = local > 6f
        val candidate = BooleanArray(n)
        for (i in 0 until n) {
            if (!near[i] || detail[i] <= threshold) continue
            if (useMotion && dev[i] >= 0.75f * local) continue
            candidate[i] = true
        }
        var grown = candidate
        repeat(max(2, (w / 45.0).roundToInt())) { grown = dilate(grown, w, h) }

        class Group(val minX: Int, val maxX: Int, val minY: Int, val maxY: Int, val distance: Float)
        val seen = BooleanArray(n)
        val groups = ArrayList<Group>()
        val stack = ArrayList<Int>()
        for (start in 0 until n) {
            if (!grown[start] || seen[start]) continue
            stack.clear()
            stack.add(start)
            seen[start] = true
            var minX = w
            var maxX = 0
            var minY = h
            var maxY = 0
            var best = Float.MAX_VALUE
            while (stack.isNotEmpty()) {
                val i = stack.removeAt(stack.lastIndex)
                val x = i % w
                val y = i / w
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
                val dx = x - cx
                val dy = y - cy
                best = min(best, sqrt(dx * dx + dy * dy))
                if (x + 1 < w && grown[i + 1] && !seen[i + 1]) { seen[i + 1] = true; stack.add(i + 1) }
                if (x - 1 >= 0 && grown[i - 1] && !seen[i - 1]) { seen[i - 1] = true; stack.add(i - 1) }
                if (y + 1 < h && grown[i + w] && !seen[i + w]) { seen[i + w] = true; stack.add(i + w) }
                if (y - 1 >= 0 && grown[i - w] && !seen[i - w]) { seen[i - w] = true; stack.add(i - w) }
            }
            groups.add(Group(minX, maxX, minY, maxY, best))
        }
        if (groups.isEmpty()) return null
        var chosen = groups.filter { it.distance < 0.05f * w }
        if (chosen.isEmpty()) {
            val closest = groups.minByOrNull { it.distance }
            if (closest != null && closest.distance <= 0.12f * w) chosen = listOf(closest)
        }
        if (chosen.isEmpty()) return null
        val minX = chosen.minOf { it.minX }
        val maxX = chosen.maxOf { it.maxX }
        val minY = chosen.minOf { it.minY }
        val maxY = chosen.maxOf { it.maxY }
        val bw = (maxX - minX + 1).toFloat() / w
        val bh = (maxY - minY + 1).toFloat() / h
        if (bw > 0.7f || bh > 0.4f) return null
        return RectF(minX.toFloat() / w, minY.toFloat() / h, (maxX + 1).toFloat() / w, (maxY + 1).toFloat() / h)
    }
}

/** Modes de traitement (même numérotation que dans le shader). */
object WmMode {
    const val BLUR = 0
    const val PIXELS = 1
    const val ERASE = 2
}

/** Boîte en pixels (origine en haut à gauche) d'une zone, avec une petite marge, bornée à l'image. */
fun wmPixelBox(rect: RectF, w: Int, h: Int): IntArray? {
    val margin = max(w, h) * 0.008f
    val x0 = kotlin.math.floor(rect.left * w - margin).toInt().coerceIn(0, w)
    val y0 = kotlin.math.floor(rect.top * h - margin).toInt().coerceIn(0, h)
    val x1 = kotlin.math.ceil(rect.right * w + margin).toInt().coerceIn(0, w)
    val y1 = kotlin.math.ceil(rect.bottom * h + margin).toInt().coerceIn(0, h)
    if (x1 - x0 < 3 || y1 - y0 < 3) return null
    return intArrayOf(x0, y0, x1, y1)
}

/** Largeur du bord adouci (flou et pixels), en pixels. */
fun wmFeather(boxW: Int, boxH: Int, w: Int, h: Int): Float =
    max(2f, min(min(boxW, boxH) * 0.15f, max(w, h) * 0.02f))

/** Aperçu du résultat sur une image : même traitement que l'export (le flou et les pixels sont approchés). */
object WatermarkPreview {
    fun render(source: Bitmap, zones: List<WmZone>, timeMs: Long, mode: Int, strength: Float): Bitmap {
        val w = source.width
        val h = source.height
        val out = source.copy(Bitmap.Config.ARGB_8888, true)
        val active = zones.filter { it.isActive(timeMs) }
        if (active.isEmpty()) return out
        val px = IntArray(w * h)
        out.getPixels(px, 0, w, 0, 0, w, h)
        val original = px.copyOf()
        for (zone in active) {
            val box = wmPixelBox(zone.rect, w, h) ?: continue
            val (x0, y0, x1, y1) = box.toList()
            when (mode) {
                WmMode.ERASE -> {
                    val m = WatermarkInpaint.MARGIN
                    val cx0 = max(0, x0 - m)
                    val cy0 = max(0, y0 - m)
                    val cx1 = min(w, x1 + m)
                    val cy1 = min(h, y1 + m)
                    val cw = cx1 - cx0
                    val ch = cy1 - cy0
                    val crop = IntArray(cw * ch)
                    for (y in 0 until ch) System.arraycopy(original, (cy0 + y) * w + cx0, crop, y * cw, cw)
                    WatermarkInpaint.erase(crop, cw, ch, x0 - cx0, y0 - cy0, x1 - cx0, y1 - cy0, strength)
                    for (y in y0 until y1) System.arraycopy(crop, (y - cy0) * cw + (x0 - cx0), px, y * w + x0, x1 - x0)
                }
                else -> {
                    val scale = max(w, h) / 720f
                    val radius = (4f + strength * 16f) * scale
                    val feather = wmFeather(x1 - x0, y1 - y0, w, h)
                    for (y in y0 until y1) for (x in x0 until x1) {
                        val i = y * w + x
                        val r: Float
                        val g: Float
                        val b: Float
                        if (mode == WmMode.PIXELS) {
                            val cell = max(1f, radius * 1.5f)
                            val qx = ((kotlin.math.floor(x / cell) + 0.5f) * cell).toInt().coerceIn(0, w - 1)
                            val qy = ((kotlin.math.floor(y / cell) + 0.5f) * cell).toInt().coerceIn(0, h - 1)
                            val v = original[qy * w + qx]
                            r = ((v shr 16) and 255).toFloat(); g = ((v shr 8) and 255).toFloat(); b = (v and 255).toFloat()
                        } else {
                            var sr = 0f
                            var sg = 0f
                            var sb = 0f
                            for (j in -4..4) for (k in -4..4) {
                                val qx = (x + k * radius * 0.5f).toInt().coerceIn(0, w - 1)
                                val qy = (y + j * radius * 0.5f).toInt().coerceIn(0, h - 1)
                                val v = original[qy * w + qx]
                                sr += (v shr 16) and 255; sg += (v shr 8) and 255; sb += v and 255
                            }
                            r = sr / 81f; g = sg / 81f; b = sb / 81f
                        }
                        val d = min(min(x - x0, x1 - 1 - x), min(y - y0, y1 - 1 - y)).toFloat()
                        val a = ((d + 1f) / feather).coerceIn(0f, 1f)
                        val v = original[i]
                        val nr = (((v shr 16) and 255) * (1 - a) + r * a).roundToInt().coerceIn(0, 255)
                        val ng = (((v shr 8) and 255) * (1 - a) + g * a).roundToInt().coerceIn(0, 255)
                        val nb = ((v and 255) * (1 - a) + b * a).roundToInt().coerceIn(0, 255)
                        px[i] = (0xFF shl 24) or (nr shl 16) or (ng shl 8) or nb
                    }
                }
            }
        }
        out.setPixels(px, 0, w, 0, 0, w, h)
        return out
    }
}
