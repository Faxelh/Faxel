package com.faxel.app.data

import com.faxel.app.R

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import java.io.File
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Génération des sous-titres à partir de la voix de la vidéo, sur le téléphone.
 *
 * Android ne sait pas transcrire un fichier directement : l'astuce est de décoder le son
 * nous-mêmes, de le découper en répliques (entre deux silences) et de donner chaque réplique
 * au moteur de reconnaissance du système par un tuyau (EXTRA_AUDIO_SOURCE, Android 12+).
 * Le minutage vient du découpage, pas du moteur : chaque réplique garde sa place exacte.
 */
object SpeechSubtitles {

    private const val RATE = 16_000            // le moteur de reconnaissance attend 16 kHz mono
    private const val MAX_SPEECH_MS = 14_000L  // une réplique plus longue est coupée
    private const val MIN_SPEECH_MS = 700L
    private const val SILENCE_MS = 450L        // silence qui sépare deux répliques
    private const val SLOT_MS = 50L            // pas d'analyse du niveau sonore

    /** Vrai si le moteur « sur l'appareil » d'Android existe (Android 13+, rarement fiable). */
    fun systemAvailable(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
        return runCatching { SpeechRecognizer.isOnDeviceRecognitionAvailable(context) }.getOrDefault(false)
    }

    /** Vrai si on peut transcrire cette langue maintenant (voix Vosk téléchargée, ou moteur système). */
    fun available(context: Context, language: String = "fr"): Boolean =
        VoskEngine.ready(context, language) || systemAvailable(context)

    /** Dossier « Sous-titres » : un double de chaque sous-titre fait par Cinevo. */
    fun folder(context: Context): File =
        File(com.faxel.app.engine.Storage.privateRoot(context), "Sous-titres").apply { mkdirs() }

    @Volatile
    private var cancelled = false

    /** Raison du dernier échec, à montrer à l'utilisateur (null si tout s'est bien passé). */
    @Volatile
    var lastReason: String? = null
        private set

    /** Dernier code d'erreur renvoyé par le moteur de reconnaissance. */
    @Volatile
    private var lastError: Int = -1

    fun stop() { cancelled = true }

    /**
     * Transcrit la vidéo et écrit un fichier .srt à côté d'elle. Appelez-la hors du fil principal.
     * `progress` reçoit l'avancement de 0 à 1.
     */
    fun generate(
        context: Context,
        video: File,
        language: String = "fr",
        progress: (Float) -> Unit = {},
    ): File? {
        cancelled = false
        lastReason = null
        lastError = -1
        val useVosk = VoskEngine.ready(context, language) && VoskEngine.open(context, language)
        if (!useVosk && !systemAvailable(context)) {
            lastReason = str(R.string.ai_need_model)
            return null
        }
        val speech = segments(video)
        if (speech == null) {
            lastReason = str(R.string.sp_no_audio)
            return null
        }
        if (speech.isEmpty()) {
            lastReason = str(R.string.sp_nothing)
            return null
        }
        val cues = mutableListOf<SubtitleFormat.Cue>()
        for ((index, segment) in speech.withIndex()) {
            if (cancelled) break
            // Son nettoyé avant la reconnaissance : graves de la musique coupés, souffle
            // coupé, niveau remonté. C'est ce qui change le plus la justesse du texte.
            val samples = clean(segment.samples)
            val text = if (useVosk) VoskEngine.recognize(samples, language) else recognize(context, samples, language)
            if (!text.isNullOrBlank()) {
                cues.add(SubtitleFormat.Cue(segment.start, segment.end, text.trim()))
            }
            progress((index + 1).toFloat() / speech.size)
        }
        if (cues.isEmpty()) {
            // ERROR_LANGUAGE_UNAVAILABLE (12) et ERROR_LANGUAGE_NOT_SUPPORTED (13) :
            // le modèle de la langue n'est pas téléchargé sur ce téléphone.
            lastReason = if (lastError == 12 || lastError == 13) str(R.string.sp_lang_missing)
            else str(R.string.sp_nothing)
            return null
        }
        val output = File(video.parentFile, video.nameWithoutExtension + "." + language + ".srt")
        val body = SubtitleFormat.polish(SubtitleFormat.write(cues), french = language.startsWith("fr"))
        val written = runCatching {
            output.writeText(body, Charsets.UTF_8)
            output
        }.getOrNull() ?: return null
        // Sons de la scène ([Acclamations], [Rires]…), puis un double dans « Sous-titres ».
        if (Prefs.subtitleSounds.value && !cancelled) {
            progress(1f)
            runCatching { SoundTags.annotate(context, written, video, language) { cancelled } }
        }
        runCatching { written.copyTo(File(folder(context), written.name), overwrite = true) }
        return written
    }

    // ---------- Découpage en répliques ----------

    private class Speech(val start: Long, val end: Long, val samples: ShortArray)

    /**
     * Décode tout le son en 16 kHz mono et le coupe en répliques : un passage parlé encadré
     * de silences. C'est ce découpage qui donne le minutage des sous-titres.
     */
    private fun segments(video: File): List<Speech>? {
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
            val samplesPerSlot = (RATE * SLOT_MS / 1000).toInt()
            val out = mutableListOf<Speech>()
            val slot = ShortArray(samplesPerSlot)
            var slotCount = 0
            var slotIndex = 0L
            var current = ArrayList<Short>(RATE * 8)
            var currentStart = 0L
            var silentSlots = 0
            var sinceLast = 0.0
            val levels = ArrayList<Double>(4096)
            var cachedThreshold = 0.0

            fun closeSegment() {
                val length = current.size.toLong() * 1000 / RATE
                if (length >= MIN_SPEECH_MS) {
                    val samples = ShortArray(current.size) { current[it] }
                    out.add(Speech(currentStart, currentStart + length, samples))
                }
                current = ArrayList(RATE * 8)
            }

            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var guard = 0
            while (!cancelled && guard++ < 2_000_000) {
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
                        buffer.order(ByteOrder.nativeOrder())
                        val shorts = buffer.asShortBuffer()
                        var i = 0
                        while (i + channels <= shorts.limit()) {
                            sinceLast += 1.0
                            if (sinceLast >= stride) {
                                sinceLast -= stride
                                var sum = 0
                                for (c in 0 until channels) sum += shorts.get(i + c).toInt()
                                val value = (sum / channels).toShort()
                                slot[slotCount++] = value
                                if (slotCount == samplesPerSlot) {
                                    // Un pas de 50 ms est prêt : parlé ou silencieux ?
                                    var energy = 0.0
                                    for (v in slot) energy += abs(v.toInt()).toDouble()
                                    energy /= samplesPerSlot
                                    levels.add(energy)
                                    if (levels.size % 40 == 0 || cachedThreshold <= 0) {
                                        cachedThreshold = speechThreshold(levels)
                                    }
                                    val threshold = cachedThreshold
                                    val loud = energy > threshold
                                    val at = slotIndex * SLOT_MS
                                    if (loud) {
                                        if (current.isEmpty()) currentStart = max(0L, at - SLOT_MS)
                                        silentSlots = 0
                                        for (v in slot) current.add(v)
                                    } else if (current.isNotEmpty()) {
                                        silentSlots++
                                        // On garde un peu de silence : la fin des mots n'est pas coupée.
                                        if (silentSlots * SLOT_MS <= 200) for (v in slot) current.add(v)
                                        if (silentSlots * SLOT_MS >= SILENCE_MS) {
                                            closeSegment()
                                            silentSlots = 0
                                        }
                                    }
                                    if (current.size.toLong() * 1000 / RATE >= MAX_SPEECH_MS) {
                                        closeSegment()
                                        silentSlots = 0
                                    }
                                    slotCount = 0
                                    slotIndex++
                                }
                            }
                            i += channels
                        }
                    }
                    codec.releaseOutputBuffer(index, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                }
            }
            if (current.isNotEmpty()) closeSegment()
            return out
        } catch (error: Throwable) {
            return null
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { extractor.release() }
        }
    }

    /** Seuil de parole : au-dessus du fond sonore du film, recalculé au fil de la lecture. */
    private fun speechThreshold(levels: List<Double>): Double {
        if (levels.size < 40) return 300.0
        val sample = if (levels.size > 4_000) levels.subList(levels.size - 4_000, levels.size) else levels
        val sorted = sample.sorted()
        val floorLevel = sorted[(sorted.size * 0.25).toInt().coerceAtMost(sorted.size - 1)]
        val high = sorted[(sorted.size * 0.9).toInt().coerceAtMost(sorted.size - 1)]
        return max(150.0, min(floorLevel * 2.2 + 60, high * 0.45))
    }

    /**
     * Passe-haut 120 Hz, passe-bas 6 kHz et remontée du niveau : la voix ressort de la
     * musique et des bruits, et la reconnaissance se trompe beaucoup moins.
     */
    private fun clean(samples: ShortArray): ShortArray {
        val n = samples.size
        if (n < 32) return samples
        val x = FloatArray(n) { samples[it] / 32_768f }
        // Passe-haut
        val dt = 1f / RATE
        var rc = (1.0 / (2 * Math.PI * 120)).toFloat()
        var alpha = rc / (rc + dt)
        var prevIn = x[0]
        var prevOut = 0f
        for (i in 0 until n) {
            val input = x[i]
            val out = alpha * (prevOut + input - prevIn)
            prevIn = input
            prevOut = out
            x[i] = out
        }
        // Passe-bas
        rc = (1.0 / (2 * Math.PI * 6_000)).toFloat()
        alpha = dt / (rc + dt)
        var prev = x[0]
        for (i in 0 until n) {
            prev += alpha * (x[i] - prev)
            x[i] = prev
        }
        // Niveau
        var sum = 0.0
        var peak = 0f
        for (v in x) {
            sum += (v * v).toDouble()
            if (abs(v) > peak) peak = abs(v)
        }
        val rms = Math.sqrt(sum / n).toFloat()
        if (rms > 0.00001f) {
            var gain = min(12f, 0.12f / rms)
            if (peak * gain > 0.97f) gain = 0.97f / max(peak, 0.0001f)
            if (gain > 1.02f || gain < 0.98f) for (i in 0 until n) x[i] *= gain
        }
        return ShortArray(n) { (max(-1f, min(1f, x[it])) * 32_767).toInt().toShort() }
    }

    // ---------- Reconnaissance d'une réplique ----------

    /**
     * Donne une réplique au moteur du système par un tuyau et attend son texte.
     * Le moteur doit être piloté depuis le fil principal : on y saute le temps de l'appel.
     */
    private fun recognize(context: Context, samples: ShortArray, language: String): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        val pipe = runCatching { ParcelFileDescriptor.createPipe() }.getOrNull() ?: return null
        val read = pipe[0]
        val write = pipe[1]
        val latch = CountDownLatch(1)
        var text: String? = null
        var recognizer: SpeechRecognizer? = null

        val main = Handler(Looper.getMainLooper())
        main.post {
            // Seul le moteur « sur l'appareil » accepte un fichier son par tuyau :
            // le moteur en ligne écoute le micro et ne donnerait jamais rien ici.
            recognizer = runCatching {
                SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
            }.getOrNull()
            if (recognizer == null) {
                latch.countDown()
                return@post
            }
            recognizer?.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() {}
                override fun onError(error: Int) {
                    lastError = error
                    latch.countDown()
                }
                override fun onPartialResults(partialResults: Bundle?) {}
                override fun onEvent(eventType: Int, params: Bundle?) {}
                override fun onResults(results: Bundle?) {
                    text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
                    latch.countDown()
                }
            })
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale(language).toLanguageTag())
                putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, read)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, RATE)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
            }
            runCatching { recognizer?.startListening(intent) }
        }

        // Le son part dans le tuyau pendant que le moteur écoute.
        val writer = Thread {
            runCatching {
                ParcelFileDescriptor.AutoCloseOutputStream(write).use { stream ->
                    val bytes = ByteArray(samples.size * 2)
                    var j = 0
                    for (value in samples) {
                        bytes[j++] = (value.toInt() and 0xFF).toByte()
                        bytes[j++] = ((value.toInt() shr 8) and 0xFF).toByte()
                    }
                    stream.write(bytes)
                    stream.flush()
                }
            }
        }
        writer.start()

        val finished = runCatching { latch.await(30, TimeUnit.SECONDS) }.getOrDefault(false)
        runCatching { writer.join(1_000) }
        main.post { runCatching { recognizer?.destroy() } }
        runCatching { read.close() }
        return if (finished) text else null
    }
}
