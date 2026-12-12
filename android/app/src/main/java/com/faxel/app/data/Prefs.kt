package com.faxel.app.data

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.mutableStateOf
import org.json.JSONArray
import org.json.JSONObject

class StringPref(private val key: String, default: String) {
    private val state = mutableStateOf(default)
    var value: String
        get() = state.value
        set(v) {
            state.value = v
            Prefs.prefs.edit().putString(key, v).apply()
        }

    fun load(p: SharedPreferences) {
        state.value = p.getString(key, state.value) ?: state.value
    }
}

class FloatPref(private val key: String, default: Float) {
    private val state = mutableStateOf(default)
    var value: Float
        get() = state.value
        set(v) {
            state.value = v
            Prefs.prefs.edit().putFloat(key, v).apply()
        }

    fun load(p: SharedPreferences) {
        state.value = p.getFloat(key, state.value)
    }
}

class BoolPref(private val key: String, default: Boolean) {
    private val state = mutableStateOf(default)
    var value: Boolean
        get() = state.value
        set(v) {
            state.value = v
            Prefs.prefs.edit().putBoolean(key, v).apply()
        }

    fun load(p: SharedPreferences) {
        state.value = p.getBoolean(key, state.value)
    }
}

data class WebLink(val url: String, val title: String)

/** Réglages de l'interface (ceux du moteur restent en Python : op_settings). */
object Prefs {
    lateinit var prefs: SharedPreferences

    /** Contexte de l'app : sert à lire les textes traduits hors des écrans Compose. */
    lateinit var appContext: Context

    val defaultMedia = StringPref("defaultMedia", "video")
    val defaultQuality = StringPref("defaultQuality", "Meilleure")
    val accent = StringPref("accent", "0EA5E9")
    val askDownload = BoolPref("askDownload", true)
    val oneTapShare = BoolPref("oneTapShare", false)
    val autoSubtitles = BoolPref("autoSubtitles", true)
    /** Sous-titres IA : décrire les sons de la scène ([Acclamations], [Rires]…). */
    val subtitleSounds = BoolPref("subtitleSounds", true)
    val autoPip = BoolPref("autoPip", true)
    val askedStorage = BoolPref("askedStorage", false)
    val homePage = StringPref("homePage", "")
    val searchEngine = StringPref("searchEngine", "google")
    val playerCover = StringPref("playerCover", "cassette")
    val playerBackground = StringPref("playerBackground", "artwork")
    val playerBackgroundPhoto = StringPref("playerBackgroundPhoto", "")
    val visualizerStyle = StringPref("visualizerStyle", "bars")
    val profilePhoto = StringPref("profilePhoto", "")
    val profileName = StringPref("profileName", "Faxel")
    val playerAnimations = BoolPref("playerAnimations", true)
    val dimPlayerBackground = BoolPref("dimPlayerBackground", true)
    /** Mise en forme soignée des sous-titres (deux lignes, typographie, minutage). */
    val subtitlePolish = BoolPref("subtitlePolish", true)
    val visualizerPermissionAsked = BoolPref("visualizerPermissionAsked", false)
    /** Taille du titre de l'accueil, réglable comme sur iPhone. */
    val homeTitleSize = FloatPref("homeTitleSize", 22f)

    /** Mode nuit du lecteur vidéo : 0 = normal, jusqu'à 0,85 = très sombre. */
    fun videoNight(): Float = prefs.getFloat("videoNight", 0f)

    fun setVideoNight(value: Float) {
        prefs.edit().putFloat("videoNight", value).apply()
    }

    val bookmarks = mutableStateOf<List<WebLink>>(emptyList())
    val history = mutableStateOf<List<WebLink>>(emptyList())

    val accents = listOf("0EA5E9", "2563EB", "FF2D60", "FF9500", "FFCC00", "34C759", "00C7BE", "A855F7")

    fun init(context: Context) {
        appContext = context.applicationContext
        prefs = context.getSharedPreferences("faxel", Context.MODE_PRIVATE)
        // Bleu ciel par défaut : les anciennes couleurs par défaut (violets, bleu foncé) sont remplacées.
        if (prefs.getString("accent", null)?.uppercase()?.let { it in setOf("7C5CFF", "BF5AF2", "5E5CE6", "1D4ED8") } == true) {
            prefs.edit().putString("accent", "0EA5E9").apply()
        }
        listOf(defaultMedia, defaultQuality, accent, homePage, searchEngine, playerCover, playerBackground,
            playerBackgroundPhoto, visualizerStyle, profilePhoto, profileName).forEach { it.load(prefs) }
        homeTitleSize.load(prefs)
        listOf(askDownload, oneTapShare, autoSubtitles, subtitleSounds, autoPip, askedStorage, playerAnimations, dimPlayerBackground, visualizerPermissionAsked).forEach { it.load(prefs) }
        bookmarks.value = readLinks("bookmarks")
        history.value = readLinks("history")
    }

    private fun readLinks(key: String): List<WebLink> = runCatching {
        JSONArray(prefs.getString(key, "[]")).objects().map { WebLink(it.str("url"), it.str("title")) }
    }.getOrDefault(emptyList())

    private fun writeLinks(key: String, links: List<WebLink>) {
        val array = JSONArray()
        links.forEach { array.put(JSONObject().put("url", it.url).put("title", it.title)) }
        prefs.edit().putString(key, array.toString()).apply()
    }

    fun isBookmarked(url: String) = bookmarks.value.any { it.url == url }

    fun toggleBookmark(url: String, title: String) {
        bookmarks.value = if (isBookmarked(url)) bookmarks.value.filter { it.url != url }
        else listOf(WebLink(url, title.ifBlank { url })) + bookmarks.value
        writeLinks("bookmarks", bookmarks.value)
    }

    fun removeBookmark(url: String) {
        bookmarks.value = bookmarks.value.filter { it.url != url }
        writeLinks("bookmarks", bookmarks.value)
    }

    fun visit(url: String, title: String) {
        if (url.startsWith("about:") || url.isBlank()) return
        history.value = (listOf(WebLink(url, title.ifBlank { url })) + history.value.filter { it.url != url }).take(300)
        writeLinks("history", history.value)
    }

    fun clearHistory() {
        history.value = emptyList()
        writeLinks("history", emptyList())
    }
}

/** Texte traduit, utilisable partout (écrans Compose comme code de fond). */
fun str(id: Int, vararg args: Any): String =
    if (args.isEmpty()) Prefs.appContext.getString(id) else Prefs.appContext.getString(id, *args)
