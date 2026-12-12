package com.faxel.app.playback

import android.content.Context
import android.media.MediaPlayer
import android.media.PlaybackParams
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.Voice
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.launch
import java.io.File
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs

/**
 * Doublage : lit à voix haute les sous-titres (traduits en français) pendant que la voix
 * d'origine de la vidéo est coupée. Deux moteurs : les voix IA en ligne (très naturelles,
 * préparées à l'avance), sinon la meilleure voix de synthèse installée sur le téléphone.
 */
object VideoDubber {
    private data class Cue(val start: Long, val end: Long, val text: String)

    /** Vrai tant que le doublage est en cours (la voix d'origine est alors coupée). */
    var active by mutableStateOf(false)
        private set

    /** Dernière erreur du service en ligne (le doublage continue alors avec la voix du téléphone). */
    var cloudError by mutableStateOf<String?>(null)
        private set

    private var tts: TextToSpeech? = null
    private var ready = false
    private var mainVoice: Voice? = null
    private var otherVoice: Voice? = null
    private var cues: List<Cue> = emptyList()
    private var lastIndex = -1
    private var lastPosition = 0L
    private val handler = Handler(Looper.getMainLooper())

    private var useCloud = false
    private var cacheDir: File? = null
    private val prepared = ConcurrentHashMap<Int, File>()
    private val pending = ConcurrentHashMap.newKeySet<Int>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var media: MediaPlayer? = null
    private var mediaPaused = false

    private val tick = object : Runnable {
        override fun run() {
            if (!active) return
            step()
            handler.postDelayed(this, 200)
        }
    }

    /** Démarre le doublage à partir d'un fichier .srt déjà en français. */
    fun start(context: Context, subtitle: File): Boolean {
        stop()
        val parsed = parse(subtitle)
        if (parsed.isEmpty()) return false
        cues = parsed
        lastIndex = -1
        lastPosition = 0L
        cloudError = null
        useCloud = CloudVoice.enabled
        cacheDir = File(context.cacheDir, "dub")
        prepared.clear()
        pending.clear()
        if (tts == null) {
            tts = TextToSpeech(context.applicationContext) { status ->
                ready = status == TextToSpeech.SUCCESS
                if (ready) chooseVoices()
            }
        } else {
            chooseVoices()
        }
        active = true
        VideoState.refreshVolume()
        handler.removeCallbacks(tick)
        handler.post(tick)
        return true
    }

    fun stop() {
        handler.removeCallbacks(tick)
        scope.coroutineContext.cancelChildren()
        runCatching { tts?.stop() }
        releaseMedia()
        cues = emptyList()
        lastIndex = -1
        if (active) {
            active = false
            VideoState.refreshVolume()
        }
    }

    /**
     * La meilleure voix française installée (qualité la plus haute, sans voix de secours), et une
     * deuxième voix différente pour la personne qui répond.
     */
    private fun chooseVoices() {
        val engine = tts ?: return
        engine.language = Locale.FRANCE
        val french = runCatching { engine.voices }.getOrNull().orEmpty()
            .filter { it.locale.language == "fr" && !it.features.contains("notInstalled") }
            .sortedWith(compareByDescending<Voice> { it.quality }
                .thenBy { if (it.locale.country == "FR") 0 else 1 }
                .thenBy { if (it.isNetworkConnectionRequired) 1 else 0 })
        mainVoice = french.firstOrNull()
        otherVoice = french.firstOrNull { it.name != mainVoice?.name && it.locale == mainVoice?.locale }
            ?: french.getOrNull(1)
        mainVoice?.let { runCatching { engine.voice = it } }
    }

    private fun step() {
        val exo = VideoState.player ?: return
        val position = exo.currentPosition
        val jumped = abs(position - lastPosition) > 1500
        lastPosition = position
        if (!exo.isPlaying) {
            // En pause : la voix s'arrête ; l'audio IA reprendra où il en était.
            runCatching { tts?.stop() }
            media?.let { if (it.isPlaying) { it.pause(); mediaPaused = true } }
            return
        }
        if (mediaPaused) { runCatching { media?.start() }; mediaPaused = false }
        if (jumped) { runCatching { tts?.stop() }; releaseMedia(); lastIndex = -1 }
        if (useCloud) prefetch(position)
        val index = cues.indexOfFirst { position >= it.start - 250 && position < it.end }
        if (index < 0 || index == lastIndex) return
        val cue = cues[index]
        // Réplique presque passée (on vient d'arriver dedans) : on la saute plutôt que de parler en retard.
        if (position > cue.start + (cue.end - cue.start) * 6 / 10) { lastIndex = index; return }
        lastIndex = index
        val file = prepared[index]
        if (useCloud && file != null && playCloud(file, cue)) return
        if (ready) speak(cue)
    }

    private fun spoken(cue: Cue): String =
        cue.text.split("\n")
            .filterNot { line -> line.trim().let { it.startsWith("[") && it.endsWith("]") } }
            .joinToString(" ")
            .replace(Regex("\\[[^\\]]*]"), "")
            .replace("♪", "")
            .trimStart('-', '–', ' ')
            .replace(" - ", " ")
            .trim()

    private fun isOther(cue: Cue) = cue.text.trimStart().startsWith("-") || cue.text.trimStart().startsWith("–")

    /** Prépare l'audio IA des prochaines répliques (3 en même temps, 25 d'avance). */
    private fun prefetch(position: Long) {
        val folder = cacheDir ?: return
        val first = cues.indexOfFirst { it.end > position }
        if (first < 0) return
        for (index in first until minOf(cues.size, first + 25)) {
            if (pending.size >= 3) break
            if (prepared.containsKey(index) || pending.contains(index)) continue
            val cue = cues[index]
            val text = spoken(cue)
            if (text.isEmpty()) continue
            pending.add(index)
            val voice = if (isOther(cue)) CloudVoice.otherVoice else CloudVoice.mainVoice
            scope.launch {
                try {
                    prepared[index] = CloudVoice.audio(folder, text, voice, "French")
                } catch (error: Exception) {
                    handler.post {
                        cloudError = error.localizedMessage
                        // Clé refusée ou quota : la suite est lue par la voix du téléphone.
                        if (error is CloudVoice.Refused && (error.code == 401 || error.code == 429)) useCloud = false
                    }
                } finally {
                    pending.remove(index)
                }
            }
        }
    }

    private fun playCloud(file: File, cue: Cue): Boolean {
        return runCatching {
            runCatching { tts?.stop() }
            releaseMedia()
            val player = MediaPlayer()
            player.setDataSource(file.absolutePath)
            player.prepare()
            // La réplique tient dans son sous-titre : un peu plus rapide si elle déborde (jusqu'à 1,3×).
            val slot = (cue.end - cue.start + 400).coerceAtLeast(800)
            val speed = (player.duration.toFloat() / slot).coerceIn(1f, 1.3f)
            if (speed > 1.01f) runCatching { player.playbackParams = PlaybackParams().setSpeed(speed) }
            player.setOnCompletionListener { if (media === it) releaseMedia() }
            player.start()
            media = player
            true
        }.getOrDefault(false)
    }

    private fun releaseMedia() {
        runCatching { media?.release() }
        media = null
        mediaPaused = false
    }

    private fun speak(cue: Cue) {
        val other = isOther(cue)
        val text = spoken(cue)
        if (text.isEmpty()) return
        val engine = tts ?: return
        // Deux voix : un sous-titre qui commence par un tiret est une autre personne qui parle.
        val voice = if (other) otherVoice ?: mainVoice else mainVoice
        voice?.let { runCatching { engine.voice = it } }
        engine.setPitch(if (other && otherVoice == null) 1.15f else 1.0f)
        // La voix s'adapte à la durée du sous-titre, sans trop accélérer (au-delà, elle sonne faux).
        val seconds = ((cue.end - cue.start) / 1000.0).coerceAtLeast(0.8)
        val factor = (text.length / seconds / 14.0).coerceIn(0.95, 1.35)
        engine.setSpeechRate(factor.toFloat())
        engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, "dub-${cue.start}")
    }

    private fun parse(file: File): List<Cue> {
        val text = runCatching { file.readText(Charsets.UTF_8) }.getOrDefault("").removePrefix("﻿")
        val time = Regex("(\\d+):(\\d{2}):(\\d{2})[,.](\\d{1,3})")
        fun ms(m: MatchResult) =
            m.groupValues[1].toLong() * 3_600_000 + m.groupValues[2].toLong() * 60_000 +
                m.groupValues[3].toLong() * 1000 + m.groupValues[4].padEnd(3, '0').toLong()
        return text.split(Regex("\\r?\\n\\s*\\r?\\n")).mapNotNull { block ->
            val lines = block.lines()
            val at = lines.indexOfFirst { "-->" in it }
            if (at < 0) return@mapNotNull null
            val stamps = time.findAll(lines[at]).toList()
            if (stamps.size < 2) return@mapNotNull null
            val body = lines.drop(at + 1).joinToString("\n")
                .replace(Regex("<[^>]*>"), "").trim()
            if (body.isEmpty()) null else Cue(ms(stamps[0]), ms(stamps[1]), body)
        }
    }
}
