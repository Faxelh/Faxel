package com.faxel.app.data

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.File
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.min

/**
 * Trouve automatiquement le générique d'une série, comme le « Passer l'intro » de Netflix.
 *
 * Deux épisodes d'une même série partagent exactement la même intro. On relève la courbe du
 * niveau sonore du début de deux épisodes, puis on cherche le plus long passage où les deux
 * courbes se ressemblent : la musique du générique est identique d'un épisode à l'autre,
 * alors que les dialogues, eux, sont tous différents.
 */
object IntroFinder {

    private const val RATE = 8_000          // suffisant pour une courbe de niveau
    private const val STEP_MS = 250L        // une valeur toutes les 250 ms
    private const val LOOKAHEAD_MS = 480_000L   // une intro n'est jamais après 8 minutes
    private const val SHORTEST_MS = 12_000L
    private const val LONGEST_MS = 180_000L
    private const val TOLERANCE = 0.42

    /** Début et fin de l'intro en millisecondes, ou null si rien de convaincant. */
    fun common(first: File, second: File): LongArray? {
        val a = shape(first) ?: return null
        val b = shape(second) ?: return null
        if (a.size < 40 || b.size < 40) return null
        return match(a, b)
    }

    /** Courbe du niveau sonore du début, mise à l'échelle pour comparer deux mixages. */
    private fun shape(video: File): DoubleArray? {
        val levels = levels(video) ?: return null
        if (levels.isEmpty()) return null
        val average = levels.average()
        if (average <= 0.0005) return null
        return DoubleArray(levels.size) { min(levels[it] / average, 4.0) }
    }

    /** Niveau sonore moyen par tranche de 250 ms, sur les 8 premières minutes. */
    private fun levels(video: File): DoubleArray? {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(video.absolutePath)
            var trackIndex = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                    trackIndex = i
                    format = f
                    break
                }
            }
            val track = format ?: return null
            extractor.selectTrack(trackIndex)
            val mime = track.getString(MediaFormat.KEY_MIME) ?: return null
            val rate = track.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val channels = track.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(track, null, null, 0)
            codec.start()

            val stride = rate.toDouble() / RATE
            val perSlot = (RATE * STEP_MS / 1000).toInt()
            val maxSlots = (LOOKAHEAD_MS / STEP_MS).toInt()
            val out = ArrayList<Double>(maxSlots)
            var sum = 0.0
            var counted = 0
            var sinceLast = 0.0
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false

            while (!outputDone && out.size < maxSlots) {
                if (!inputDone) {
                    val index = codec.dequeueInputBuffer(10_000)
                    if (index >= 0) {
                        val buffer = codec.getInputBuffer(index)
                        val size = if (buffer != null) extractor.readSampleData(buffer, 0) else -1
                        if (size < 0) {
                            codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val index = codec.dequeueOutputBuffer(info, 10_000)
                if (index >= 0) {
                    val buffer = codec.getOutputBuffer(index)
                    if (buffer != null && info.size > 0) {
                        val shorts = buffer.order(ByteOrder.nativeOrder()).asShortBuffer()
                        val total = info.size / 2
                        var i = 0
                        while (i < total) {
                            var mixed = 0.0
                            for (c in 0 until channels) {
                                if (i + c < total) mixed += shorts.get(i + c) / 32_768.0
                            }
                            mixed /= channels
                            sinceLast += 1.0
                            if (sinceLast >= stride) {
                                sinceLast -= stride
                                sum += mixed * mixed
                                counted++
                                if (counted >= perSlot) {
                                    out.add(Math.sqrt(sum / counted))
                                    sum = 0.0
                                    counted = 0
                                    if (out.size >= maxSlots) break
                                }
                            }
                            i += channels
                        }
                    }
                    codec.releaseOutputBuffer(index, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                }
            }
            return out.toDoubleArray()
        } catch (_: Exception) {
            return null
        } finally {
            try { codec?.stop() } catch (_: Exception) {}
            try { codec?.release() } catch (_: Exception) {}
            try { extractor.release() } catch (_: Exception) {}
        }
    }

    /** Le plus long passage commun, en essayant plusieurs décalages entre les deux épisodes. */
    private fun match(a: DoubleArray, b: DoubleArray): LongArray? {
        val slack = (20_000L / STEP_MS).toInt()
        val minRun = (SHORTEST_MS / STEP_MS).toInt()
        val maxRun = (LONGEST_MS / STEP_MS).toInt()
        var bestStart = -1
        var bestLength = 0

        for (offset in -slack..slack) {
            var run = 0
            var runStart = 0
            for (i in a.indices) {
                val j = i + offset
                if (j < 0 || j >= b.size) {
                    run = 0
                    continue
                }
                if (abs(a[i] - b[j]) <= TOLERANCE) {
                    if (run == 0) runStart = i
                    run++
                    if (run > bestLength && run <= maxRun) {
                        bestLength = run
                        bestStart = runStart
                    }
                } else {
                    run = 0
                }
            }
        }

        if (bestLength < minRun || bestStart < 0) return null
        val start = bestStart * STEP_MS
        val end = (bestStart + bestLength) * STEP_MS
        if (start > 300_000L) return null
        return longArrayOf(start, min(end, LOOKAHEAD_MS))
    }
}
