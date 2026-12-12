package com.faxel.app.data

import android.content.Context
import com.faxel.app.R
import org.json.JSONObject
import org.vosk.LibVosk
import org.vosk.LogLevel
import org.vosk.Model
import org.vosk.Recognizer
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.zip.ZipInputStream

/**
 * Moteur de reconnaissance vocale embarqué (Vosk), qui marche sur tous les Android, sans
 * Google ni Internet une fois la langue téléchargée (environ 40 à 50 Mo par langue).
 * C'est lui qui rend la génération de sous-titres possible sur les téléphones où le moteur
 * « sur l'appareil » d'Android n'existe pas ou refuse un fichier son.
 */
object VoskEngine {

    /** Langue → (dossier du modèle, taille approximative en Mo). */
    private val models = mapOf(
        "fr" to ("vosk-model-small-fr-0.22" to 41),
        "en" to ("vosk-model-small-en-us-0.15" to 40),
        "es" to ("vosk-model-small-es-0.42" to 39),
        "de" to ("vosk-model-small-de-0.15" to 45),
        "ru" to ("vosk-model-small-ru-0.22" to 45),
        "pt" to ("vosk-model-small-pt-0.3" to 31),
        "it" to ("vosk-model-small-it-0.22" to 48),
        "ko" to ("vosk-model-small-ko-0.22" to 82),
        "ja" to ("vosk-model-small-ja-0.22" to 48),
        "zh" to ("vosk-model-small-cn-0.22" to 42),
        "nl" to ("vosk-model-small-nl-0.22" to 39),
    )

    val languages: List<String> get() = models.keys.toList()

    fun supports(language: String): Boolean = models.containsKey(language)

    fun sizeMb(language: String): Int = models[language]?.second ?: 45

    private fun folder(context: Context, language: String) = File(context.filesDir, "vosk/$language")

    /** Vrai si la langue est déjà téléchargée sur ce téléphone. */
    fun ready(context: Context, language: String): Boolean =
        File(folder(context, language), "am").isDirectory || File(folder(context, language), "conf").isDirectory

    @Volatile
    private var cancelled = false

    fun cancelDownload() { cancelled = true }

    /**
     * Télécharge et décompresse la langue. `progress` reçoit 0..1. Appelez-la hors du fil principal.
     * Renvoie null si tout va bien, sinon le message d'erreur.
     */
    fun download(context: Context, language: String, progress: (Float) -> Unit): String? {
        val name = models[language]?.first ?: return str(R.string.ai_lang_unsupported)
        cancelled = false
        val target = folder(context, language)
        val temp = File(context.cacheDir, "$name.zip")
        return try {
            val connection = URL("https://alphacephei.com/vosk/models/$name.zip").openConnection() as HttpURLConnection
            connection.connectTimeout = 20_000
            connection.readTimeout = 30_000
            connection.connect()
            if (connection.responseCode !in 200..299) return str(R.string.ai_download_failed)
            val total = connection.contentLengthLong.takeIf { it > 0 } ?: (sizeMb(language) * 1_048_576L)
            var done = 0L
            connection.inputStream.use { input ->
                temp.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        if (cancelled) return str(R.string.ai_download_cancelled)
                        val read = input.read(buffer)
                        if (read < 0) break
                        output.write(buffer, 0, read)
                        done += read
                        progress((done.toFloat() / total).coerceIn(0f, 0.98f))
                    }
                }
            }
            // Décompression : on retire le dossier de tête du zip (« vosk-model-small-fr-0.22/… »).
            target.deleteRecursively()
            target.mkdirs()
            ZipInputStream(temp.inputStream().buffered()).use { zip ->
                while (true) {
                    val entry = zip.nextEntry ?: break
                    val relative = entry.name.substringAfter('/', "")
                    if (relative.isEmpty() || relative.contains("..")) continue
                    val file = File(target, relative)
                    if (entry.isDirectory) {
                        file.mkdirs()
                    } else {
                        file.parentFile?.mkdirs()
                        file.outputStream().use { zip.copyTo(it) }
                    }
                }
            }
            progress(1f)
            if (ready(context, language)) null else str(R.string.ai_download_failed)
        } catch (error: Throwable) {
            target.deleteRecursively()
            str(R.string.ai_download_failed)
        } finally {
            temp.delete()
        }
    }

    fun delete(context: Context, language: String) { folder(context, language).deleteRecursively() }

    private var model: Model? = null
    private var modelLanguage: String? = null

    /** Ouvre le modèle (gardé en mémoire tant que la langue ne change pas). */
    @Synchronized
    fun open(context: Context, language: String): Boolean {
        if (model != null && modelLanguage == language) return true
        close()
        if (!ready(context, language)) return false
        return runCatching {
            LibVosk.setLogLevel(LogLevel.WARNINGS)
            model = Model(folder(context, language).absolutePath)
            modelLanguage = language
            true
        }.getOrDefault(false)
    }

    @Synchronized
    fun close() {
        runCatching { model?.close() }
        model = null
        modelLanguage = null
    }

    /** Transcrit une réplique (16 kHz mono). Renvoie le texte, ponctué simplement. */
    fun recognize(samples: ShortArray, language: String): String? {
        val current = model ?: return null
        return runCatching {
            val recognizer = Recognizer(current, 16_000f)
            try {
                var offset = 0
                val step = 8_000
                while (offset < samples.size) {
                    val count = minOf(step, samples.size - offset)
                    recognizer.acceptWaveForm(samples.copyOfRange(offset, offset + count), count)
                    offset += count
                }
                val text = JSONObject(recognizer.finalResult).optString("text").trim()
                punctuate(text, language)
            } finally {
                recognizer.close()
            }
        }.getOrNull()
    }

    /** Vosk rend des mots en minuscules sans ponctuation : majuscule, point ou point d'interrogation. */
    private fun punctuate(text: String, language: String): String? {
        if (text.isBlank()) return null
        var line = text.replace(Regex("\\s+"), " ")
        val lower = line.lowercase()
        val questions = mapOf(
            "fr" to listOf("est-ce que", "est ce que", "pourquoi", "comment", "où ", "quand", "qui ", "quoi", "quel", "quelle", "combien"),
            "en" to listOf("why", "how", "what", "where", "when", "who", "is it", "are you", "do you", "did you", "can you"),
            "es" to listOf("por qué", "porque", "cómo", "como", "qué", "dónde", "cuándo", "quién", "cuál"),
            "de" to listOf("warum", "wie", "was", "wo ", "wann", "wer", "welche"),
            "it" to listOf("perché", "come", "cosa", "dove", "quando", "chi"),
            "pt" to listOf("por que", "como", "o que", "onde", "quando", "quem"),
        )
        val question = questions[language]?.any { lower.startsWith(it) } == true
        line = line.replaceFirstChar { it.titlecase() }
        if (language == "en") line = line.replace(Regex("\\bi\\b"), "I")
        if (line.last() !in ".!?…") {
            line += when {
                !question -> "."
                language == "fr" -> " ?"
                else -> "?"
            }
        }
        return line
    }
}
