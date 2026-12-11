package com.faxel.app.playback

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File
import java.util.Locale
import kotlin.math.abs

/**
 * Doublage : lit à voix haute les sous-titres (traduits en français) avec la voix de synthèse
 * d'Android, pendant que la voix d'origine de la vidéo est coupée.
 */
object VideoDubber {
    private data class Cue(val start: Long, val end: Long, val text: String)

    /** Vrai tant que le doublage est en cours (la voix d'origine est alors coupée). */
    var active by mutableStateOf(false)
        private set

    private var tts: TextToSpeech? = null
    private var ready = false
    private var cues: List<Cue> = emptyList()
    private var lastIndex = -1
    private var lastPosition = 0L
    private val handler = Handler(Looper.getMainLooper())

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
        if (tts == null) {
            tts = TextToSpeech(context.applicationContext) { status ->
                ready = status == TextToSpeech.SUCCESS
                if (ready) tts?.language = Locale.FRANCE
            }
        } else {
            tts?.language = Locale.FRANCE
        }
        active = true
        VideoState.refreshVolume()
        handler.removeCallbacks(tick)
        handler.post(tick)
        return true
    }

    fun stop() {
        handler.removeCallbacks(tick)
        runCatching { tts?.stop() }
        cues = emptyList()
        lastIndex = -1
        if (active) {
            active = false
            VideoState.refreshVolume()
        }
    }

    private fun step() {
        val exo = VideoState.player ?: return
        val position = exo.currentPosition
        val jumped = abs(position - lastPosition) > 1500
        lastPosition = position
        if (!exo.isPlaying) {
            // En pause : la voix s'arrête, la phrase reprendra au début quand la lecture repart.
            if (lastIndex != -1) { runCatching { tts?.stop() }; lastIndex = -1 }
            return
        }
        if (jumped) { runCatching { tts?.stop() }; lastIndex = -1 }
        if (!ready) return
        val index = cues.indexOfFirst { position >= it.start - 50 && position < it.end }
        if (index < 0 || index == lastIndex) return
        lastIndex = index
        speak(cues[index])
    }

    private fun speak(cue: Cue) {
        val other = cue.text.trimStart().startsWith("-") || cue.text.trimStart().startsWith("–")
        val text = cue.text.replace("\n", " ").replace("♪", "").trimStart('-', '–', ' ').trim()
        if (text.isEmpty()) return
        // Deux voix : un sous-titre qui commence par un tiret est une autre personne qui parle.
        tts?.setPitch(if (other) 1.18f else 1.0f)
        // La voix s'adapte à la durée du sous-titre : plus rapide si la phrase est longue.
        val seconds = ((cue.end - cue.start) / 1000.0).coerceAtLeast(0.8)
        val factor = (text.length / seconds / 14.0).coerceIn(0.9, 1.5)
        tts?.setSpeechRate(factor.toFloat())
        tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, "dub-${cue.start}")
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
            val body = lines.drop(at + 1).joinToString(" ")
                .replace(Regex("<[^>]*>"), "").trim()
            if (body.isEmpty()) null else Cue(ms(stamps[0]), ms(stamps[1]), body)
        }
    }
}
