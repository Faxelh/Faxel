package com.faxel.app.data

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import com.google.mediapipe.tasks.audio.audioclassifier.AudioClassifier
import com.google.mediapipe.tasks.audio.core.RunningMode
import com.google.mediapipe.tasks.components.containers.AudioData
import com.google.mediapipe.tasks.core.BaseOptions
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Sous-titres « CC » : repère les sons de la scène (acclamations, applaudissements, rires,
 * musique…) avec le petit modèle YAMNet de Google (environ 4 Mo, téléchargé une fois),
 * puis les écrit entre crochets entre les répliques, dans la langue parlée de la vidéo.
 */
object SoundTags {
    private const val RATE = 16_000
    private const val WINDOW = 15_600   // 0,975 s : la fenêtre attendue par YAMNet
    private const val MODEL_URL =
        "https://storage.googleapis.com/mediapipe-models/audio_classifier/yamnet/float32/1/yamnet.tflite"

    /** Nom YAMNet → (clé, score minimal). */
    private val sounds = mapOf(
        "Applause" to ("applause" to 0.45f),
        "Clapping" to ("applause" to 0.5f),
        "Cheering" to ("cheering" to 0.45f),
        "Crowd" to ("crowd" to 0.6f),
        "Laughter" to ("laughter" to 0.45f),
        "Giggle" to ("laughter" to 0.5f),
        "Music" to ("music" to 0.7f),
        "Singing" to ("singing" to 0.6f),
        "Whistling" to ("whistle" to 0.5f),
        "Whistle" to ("whistle" to 0.5f),
        "Dog" to ("dog" to 0.55f),
        "Siren" to ("siren" to 0.55f),
        "Vehicle horn, car horn, honking" to ("horn" to 0.55f),
        "Gunshot, gunfire" to ("gunshot" to 0.5f),
        "Explosion" to ("explosion" to 0.5f),
        "Fireworks" to ("fireworks" to 0.5f),
        "Thunder" to ("thunder" to 0.55f),
        "Screaming" to ("scream" to 0.5f),
        "Shout" to ("shout" to 0.55f),
        "Crying, sobbing" to ("crying" to 0.5f),
        "Telephone bell ringing" to ("phone" to 0.55f),
        "Doorbell" to ("doorbell" to 0.55f),
        "Knock" to ("knock" to 0.55f),
        "Chant" to ("chant" to 0.5f),
    )

    private val labels = mapOf(
        "fr" to mapOf("applause" to "Applaudissements", "cheering" to "Acclamations", "crowd" to "Brouhaha de la foule",
            "laughter" to "Rires", "music" to "Musique", "singing" to "Chant", "whistle" to "Sifflements",
            "dog" to "Aboiements", "siren" to "Sirène", "horn" to "Klaxon", "gunshot" to "Coups de feu",
            "explosion" to "Explosion", "fireworks" to "Feux d'artifice", "thunder" to "Tonnerre", "scream" to "Cris",
            "shout" to "Cris", "crying" to "Pleurs", "phone" to "Sonnerie de téléphone", "doorbell" to "Sonnette",
            "knock" to "On frappe", "chant" to "Chants de supporters"),
        "en" to mapOf("applause" to "Applause", "cheering" to "Cheering", "crowd" to "Crowd murmuring",
            "laughter" to "Laughter", "music" to "Music", "singing" to "Singing", "whistle" to "Whistling",
            "dog" to "Dog barking", "siren" to "Siren", "horn" to "Car horn", "gunshot" to "Gunshots",
            "explosion" to "Explosion", "fireworks" to "Fireworks", "thunder" to "Thunder", "scream" to "Screaming",
            "shout" to "Shouting", "crying" to "Crying", "phone" to "Phone ringing", "doorbell" to "Doorbell",
            "knock" to "Knocking", "chant" to "Crowd chanting"),
        "es" to mapOf("applause" to "Aplausos", "cheering" to "Ovación", "crowd" to "Murmullo del público",
            "laughter" to "Risas", "music" to "Música", "singing" to "Canto", "whistle" to "Silbidos",
            "dog" to "Ladridos", "siren" to "Sirena", "horn" to "Claxon", "gunshot" to "Disparos",
            "explosion" to "Explosión", "fireworks" to "Fuegos artificiales", "thunder" to "Truenos", "scream" to "Gritos",
            "shout" to "Gritos", "crying" to "Llanto", "phone" to "Teléfono sonando", "doorbell" to "Timbre",
            "knock" to "Llaman a la puerta", "chant" to "Cánticos"),
        "de" to mapOf("applause" to "Applaus", "cheering" to "Jubel", "crowd" to "Gemurmel der Menge",
            "laughter" to "Gelächter", "music" to "Musik", "singing" to "Gesang", "whistle" to "Pfiffe",
            "dog" to "Hundegebell", "siren" to "Sirene", "horn" to "Hupe", "gunshot" to "Schüsse",
            "explosion" to "Explosion", "fireworks" to "Feuerwerk", "thunder" to "Donner", "scream" to "Schreie",
            "shout" to "Rufe", "crying" to "Weinen", "phone" to "Telefon klingelt", "doorbell" to "Türklingel",
            "knock" to "Klopfen", "chant" to "Fangesänge"),
        "ru" to mapOf("applause" to "Аплодисменты", "cheering" to "Ликование", "crowd" to "Гул толпы",
            "laughter" to "Смех", "music" to "Музыка", "singing" to "Пение", "whistle" to "Свист",
            "dog" to "Лай собаки", "siren" to "Сирена", "horn" to "Гудок", "gunshot" to "Выстрелы",
            "explosion" to "Взрыв", "fireworks" to "Фейерверк", "thunder" to "Гром", "scream" to "Крики",
            "shout" to "Крики", "crying" to "Плач", "phone" to "Звонит телефон", "doorbell" to "Дверной звонок",
            "knock" to "Стук", "chant" to "Скандирование"),
        "pt" to mapOf("applause" to "Aplausos", "cheering" to "Ovação", "crowd" to "Murmúrio da multidão",
            "laughter" to "Risos", "music" to "Música", "singing" to "Canto", "whistle" to "Assobios",
            "dog" to "Latidos", "siren" to "Sirene", "horn" to "Buzina", "gunshot" to "Tiros",
            "explosion" to "Explosão", "fireworks" to "Fogos de artifício", "thunder" to "Trovão", "scream" to "Gritos",
            "shout" to "Gritos", "crying" to "Choro", "phone" to "Telefone tocando", "doorbell" to "Campainha",
            "knock" to "Batidas na porta", "chant" to "Cânticos"),
        "it" to mapOf("applause" to "Applausi", "cheering" to "Ovazione", "crowd" to "Brusio della folla",
            "laughter" to "Risate", "music" to "Musica", "singing" to "Canto", "whistle" to "Fischi",
            "dog" to "Abbaiare", "siren" to "Sirena", "horn" to "Clacson", "gunshot" to "Spari",
            "explosion" to "Esplosione", "fireworks" to "Fuochi d'artificio", "thunder" to "Tuono", "scream" to "Urla",
            "shout" to "Urla", "crying" to "Pianto", "phone" to "Telefono che squilla", "doorbell" to "Campanello",
            "knock" to "Bussano", "chant" to "Cori"),
    )

    private class Event(val key: String, val start: Long, var end: Long, var score: Float)

    private fun modelFile(context: Context) = File(context.filesDir, "yamnet.tflite")

    /** Télécharge le modèle des sons s'il manque (4 Mo). Faux si impossible. */
    private fun ensureModel(context: Context): Boolean {
        val file = modelFile(context)
        if (file.length() > 100_000) return true
        return runCatching {
            val connection = URL(MODEL_URL).openConnection() as HttpURLConnection
            connection.connectTimeout = 20_000
            connection.readTimeout = 30_000
            if (connection.responseCode !in 200..299) return false
            val temp = File(context.cacheDir, "yamnet.part")
            connection.inputStream.use { input -> temp.outputStream().use { input.copyTo(it) } }
            temp.renameTo(file) && file.length() > 100_000
        }.getOrDefault(false)
    }

    /** Ajoute les sons au .srt (sur place). Hors du fil principal. Sans effet si quelque chose manque. */
    fun annotate(context: Context, srt: File, video: File, language: String, cancelled: () -> Boolean) {
        if (!ensureModel(context)) return
        val events = runCatching { detect(context, video, cancelled) }.getOrNull() ?: return
        if (events.isEmpty() || cancelled()) return
        val names = labels[language] ?: labels.getValue("en")
        val cues = SubtitleFormat.parse(srt.readText(Charsets.UTF_8)).map { it.copy() }.toMutableList()
        val added = mutableListOf<SubtitleFormat.Cue>()
        val reactions = setOf("applause", "cheering", "laughter", "chant")
        for (event in events) {
            val name = names[event.key] ?: continue
            val tag = "[$name]"
            val overlapping = cues.indices.filter { cues[it].start < event.end && cues[it].end > event.start }
            if (overlapping.isEmpty()) {
                added.add(SubtitleFormat.Cue(event.start, minOf(event.end, event.start + 4_000), tag))
            } else if (event.key in reactions && event.score >= 0.7f) {
                val first = overlapping.first()
                if (!cues[first].text.startsWith("[")) {
                    cues[first] = SubtitleFormat.Cue(cues[first].start, cues[first].end, tag + "\n" + cues[first].text)
                }
            }
        }
        val all = (cues + added).sortedBy { it.start }
        runCatching { srt.writeText(SubtitleFormat.write(all), Charsets.UTF_8) }
    }

    private fun detect(context: Context, video: File, cancelled: () -> Boolean): List<Event> {
        val bytes = modelFile(context).readBytes()
        val buffer = ByteBuffer.allocateDirect(bytes.size).order(ByteOrder.nativeOrder())
        buffer.put(bytes)
        buffer.rewind()
        val options = AudioClassifier.AudioClassifierOptions.builder()
            .setBaseOptions(BaseOptions.builder().setModelAssetBuffer(buffer).build())
            .setRunningMode(RunningMode.AUDIO_CLIPS)
            .setMaxResults(3)
            .build()
        val classifier = AudioClassifier.createFromOptions(context, options)
        val format = AudioData.AudioDataFormat.builder().setNumOfChannels(1).setSampleRate(RATE.toFloat()).build()
        val events = mutableListOf<Event>()
        val window = FloatArray(WINDOW)
        var filled = 0
        var windowIndex = 0L
        try {
            decode(video, cancelled) { value ->
                window[filled++] = value
                if (filled == WINDOW) {
                    val data = AudioData.create(format, WINDOW)
                    data.load(window)
                    val result = classifier.classify(data)
                    val start = windowIndex * WINDOW * 1000 / RATE
                    val end = start + WINDOW * 1000L / RATE
                    val categories = result.classificationResults().firstOrNull()
                        ?.classifications()?.firstOrNull()?.categories().orEmpty()
                    for (category in categories) {
                        val entry = sounds[category.categoryName()] ?: continue
                        if (category.score() < entry.second) continue
                        val last = events.lastOrNull()
                        if (last != null && last.key == entry.first && start - last.end < 1_000) {
                            last.end = end
                            last.score = maxOf(last.score, category.score())
                        } else {
                            events.add(Event(entry.first, start, end, category.score()))
                        }
                        break
                    }
                    filled = 0
                    windowIndex++
                }
            }
        } finally {
            runCatching { classifier.close() }
        }
        return events.filter { it.end - it.start >= if (it.key == "music") 3_000 else 1_200 }
    }

    /** Décode le son en 16 kHz mono et passe chaque échantillon (-1..1) à `sink`. */
    private fun decode(video: File, cancelled: () -> Boolean, sink: (Float) -> Unit) {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(video.absolutePath)
            var track: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                    extractor.selectTrack(i)
                    track = f
                    break
                }
            }
            val format = track ?: return
            val mime = format.getString(MediaFormat.KEY_MIME) ?: return
            val rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(format, null, null, 0)
            codec.start()
            val stride = rate.toDouble() / RATE
            var since = 0.0
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var guard = 0
            while (!cancelled() && guard++ < 4_000_000) {
                if (!inputDone) {
                    val index = codec.dequeueInputBuffer(10_000)
                    if (index >= 0) {
                        val input = codec.getInputBuffer(index)
                        val size = if (input != null) extractor.readSampleData(input, 0) else -1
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
                    val output = codec.getOutputBuffer(index)
                    if (output != null && info.size > 0) {
                        output.order(ByteOrder.nativeOrder())
                        val shorts = output.asShortBuffer()
                        var i = 0
                        while (i + channels <= shorts.limit()) {
                            since += 1.0
                            if (since >= stride) {
                                since -= stride
                                var sum = 0
                                for (c in 0 until channels) sum += shorts.get(i + c).toInt()
                                sink(sum.toFloat() / channels / 32_768f)
                            }
                            i += channels
                        }
                    }
                    codec.releaseOutputBuffer(index, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                }
            }
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { extractor.release() }
        }
    }
}
