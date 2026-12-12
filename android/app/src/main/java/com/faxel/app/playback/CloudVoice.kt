package com.faxel.app.playback

import com.faxel.app.R
import com.faxel.app.data.Prefs
import com.faxel.app.data.str
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * Voix IA en ligne pour le doublage (OpenAI, modèle gpt-4o-mini-tts) : voix neuronales très
 * naturelles, dans toutes les langues. Il faut une clé du service ; elle reste dans les
 * réglages privés de l'app. Le texte des sous-titres est envoyé au service, l'audio revient en MP3.
 */
object CloudVoice {
    val voices = listOf(
        "onyx" to "Onyx (homme, grave)", "ash" to "Ash (homme)", "echo" to "Echo (homme, clair)",
        "ballad" to "Ballad (homme, doux)", "nova" to "Nova (femme)", "coral" to "Coral (femme, chaleureuse)",
        "shimmer" to "Shimmer (femme, claire)", "sage" to "Sage (femme, posée)", "alloy" to "Alloy (neutre)",
        "fable" to "Fable (conteur)",
    )

    private val prefs get() = Prefs.prefs

    var apiKey: String?
        get() = prefs.getString("dubCloudKey", null)?.takeIf { it.isNotBlank() }
        set(value) { prefs.edit().putString("dubCloudKey", value?.trim()?.takeIf { it.isNotEmpty() }).apply() }

    var wanted: Boolean
        get() = prefs.getBoolean("dubCloud", false)
        set(value) { prefs.edit().putBoolean("dubCloud", value).apply() }

    var mainVoice: String
        get() = prefs.getString("dubCloudVoice", "onyx") ?: "onyx"
        set(value) { prefs.edit().putString("dubCloudVoice", value).apply() }

    var otherVoice: String
        get() = prefs.getString("dubCloudVoice2", "nova") ?: "nova"
        set(value) { prefs.edit().putString("dubCloudVoice2", value).apply() }

    val enabled: Boolean get() = wanted && apiKey != null

    class Refused(val code: Int) : Exception(
        when (code) {
            401 -> str(R.string.cv_key_refused)
            429 -> str(R.string.cv_quota)
            else -> str(R.string.cv_error, code)
        }
    )

    /** Fabrique (ou reprend du cache) l'audio d'une réplique. Hors du fil principal. */
    fun audio(cache: File, text: String, voice: String, language: String): File {
        val key = apiKey ?: throw Refused(401)
        cache.mkdirs()
        val target = File(cache, Integer.toHexString((voice + "|" + text).hashCode()) + ".mp3")
        if (target.length() > 200) return target
        val connection = URL("https://api.openai.com/v1/audio/speech").openConnection() as HttpURLConnection
        connection.requestMethod = "POST"
        connection.connectTimeout = 20_000
        connection.readTimeout = 30_000
        connection.doOutput = true
        connection.setRequestProperty("Authorization", "Bearer $key")
        connection.setRequestProperty("Content-Type", "application/json")
        val body = JSONObject()
            .put("model", "gpt-4o-mini-tts")
            .put("voice", voice)
            .put("input", text)
            .put("response_format", "mp3")
            .put("instructions", "You are a professional film dubbing actor. Speak naturally in $language, " +
                "with the emotion of the scene, never robotic, at a natural conversational pace.")
        connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
        val code = connection.responseCode
        if (code != 200) throw Refused(code)
        val temp = File(cache, target.name + ".part")
        connection.inputStream.use { input -> temp.outputStream().use { input.copyTo(it) } }
        if (temp.length() <= 200 || !temp.renameTo(target)) throw Refused(0)
        return target
    }
}
