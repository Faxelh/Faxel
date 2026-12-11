package com.faxel.app.data

import java.io.File
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Mise en forme professionnelle des sous-titres, la même que sur iPhone :
 * typographie, deux lignes équilibrées, fusion des sous-titres qui clignotent,
 * et minutage à la vitesse de lecture (17 caractères par seconde).
 */
object SubtitleFormat {

    /** Un sous-titre : début et fin en millisecondes, et son texte. */
    data class Cue(var start: Long, var end: Long, var text: String)

    private const val LINE = 42                 // caractères par ligne, norme télévision
    private const val CHARS_PER_SECOND = 17.0   // vitesse de lecture confortable
    private const val MIN_MS = 1_200L
    private const val MAX_MS = 7_000L
    private const val GAP_MS = 80L
    private const val MERGE_UNDER = 16          // sous-titre trop court : on le réunit

    private val FILLERS = setOf("euh", "heu", "hum", "uh", "um", "eh")

    // ---------- Lecture et écriture ----------

    fun parse(text: String): List<Cue> {
        val clean = text.removePrefix("﻿").replace("\r\n", "\n")
        val cues = mutableListOf<Cue>()
        for (block in clean.split(Regex("\n\\s*\n"))) {
            val lines = block.lines().filter { it.isNotBlank() }
            if (lines.isEmpty()) continue
            if (lines[0].trim().startsWith("WEBVTT", ignoreCase = true)) continue
            val timingIndex = lines.indexOfFirst { "-->" in it }
            if (timingIndex < 0) continue
            val timing = lines[timingIndex].split("-->")
            if (timing.size < 2) continue
            val start = parseTime(timing[0]) ?: continue
            val end = parseTime(timing[1]) ?: continue
            val body = lines.drop(timingIndex + 1).joinToString(" ").trim()
            if (body.isEmpty()) continue
            cues.add(Cue(start, end, body))
        }
        return cues
    }

    fun write(cues: List<Cue>): String =
        cues.mapIndexed { index, cue ->
            "${index + 1}\n${time(cue.start)} --> ${time(cue.end)}\n${cue.text}"
        }.joinToString("\n\n") + "\n"

    private fun parseTime(raw: String): Long? {
        val t = raw.trim().substringBefore(' ').replace(',', '.')
        val parts = t.split(':')
        return runCatching {
            when (parts.size) {
                3 -> ((parts[0].toLong() * 3600 + parts[1].toLong() * 60) * 1000) + (parts[2].toDouble() * 1000).toLong()
                2 -> (parts[0].toLong() * 60 * 1000) + (parts[1].toDouble() * 1000).toLong()
                else -> null
            }
        }.getOrNull()
    }

    private fun time(ms: Long): String {
        val v = max(0L, ms)
        return String.format(
            Locale.US, "%02d:%02d:%02d,%03d",
            v / 3_600_000, (v / 60_000) % 60, (v / 1_000) % 60, v % 1_000,
        )
    }

    // ---------- Mise en forme ----------

    /** Nettoie, met en forme et re-minute un fichier SRT. Renvoie le texte prêt à écrire. */
    fun polish(text: String, french: Boolean): String = write(retime(shape(parse(text), french)))

    /** Réécrit un fichier en place et renvoie le fichier (l'original n'est pas touché si rien ne change). */
    fun polish(file: File, french: Boolean): File {
        runCatching {
            val source = file.readText(Charsets.UTF_8)
            val result = polish(source, french)
            if (result.isNotBlank() && result != source) file.writeText(result, Charsets.UTF_8)
        }
        return file
    }

    private fun shape(cues: List<Cue>, french: Boolean): List<Cue> {
        val ordered = cues.sortedBy { it.start }.toMutableList()
        val out = mutableListOf<Cue>()
        for (cue in ordered) {
            var body = cue.text.replace("\n", " ").trim()
            body = dropFillers(body)
            if (body.isBlank()) continue
            val previous = out.lastOrNull()
            // Sous-titre trop court : on le réunit au précédent s'il reste lisible.
            if (previous != null && body.length < MERGE_UNDER) {
                val together = previous.text.replace("\n", " ").length + 1 + body.length
                if (together <= LINE * 2 && cue.end - previous.start <= 6_500) {
                    previous.text = previous.text.replace("\n", " ") + " " + body
                    previous.end = max(previous.end, cue.end)
                    continue
                }
            }
            out.add(Cue(cue.start, cue.end, body))
        }
        var sentenceStart = true
        for (cue in out) {
            var body = typography(cue.text, french)
            if (sentenceStart) body = capitalize(body)
            sentenceStart = Regex("[.!?…]\\s*$").containsMatchIn(body)
            cue.text = wrap(body)
        }
        return out
    }

    /** Retire les hésitations et les mots répétés deux fois de suite. */
    private fun dropFillers(text: String): String {
        val words = text.split(" ").filter { it.isNotBlank() }
        val kept = mutableListOf<String>()
        for (word in words) {
            val simple = word.lowercase().trim('.', ',', '!', '?', '…')
            if (simple in FILLERS) continue
            val before = kept.lastOrNull()?.lowercase()?.trim('.', ',', '!', '?', '…')
            if (before != null && before == simple && simple.length > 1) continue
            kept.add(word)
        }
        return kept.joinToString(" ")
    }

    private fun capitalize(text: String): String =
        if (text.isEmpty()) text else text[0].uppercase() + text.drop(1)

    /** Espace fine avant ; : ? !, pas d'espace avant . et ,, apostrophe courbe. */
    fun typography(text: String, french: Boolean): String {
        var out = text.replace(Regex(" +([,.])"), "$1").replace(Regex(" +"), " ")
        out = out.replace("'", "’")
        if (french) out = out.replace(Regex("\\s*([;:?!])"), " $1")
        return out.trim()
    }

    /** Deux lignes équilibrées, coupées de préférence après une ponctuation. */
    fun wrap(text: String): String {
        val clean = text.trim()
        if (clean.length <= LINE) return clean
        val words = clean.split(" ").filter { it.isNotBlank() }
        if (words.size < 2) return clean
        val attached = setOf(
            "le", "la", "les", "un", "une", "des", "de", "du", "à", "au", "aux", "et", "ou",
            "mon", "ma", "mes", "ton", "ta", "tes", "son", "sa", "ses", "ce", "cet", "cette",
        )
        var best = -1
        var bestScore = Double.MAX_VALUE
        for (cut in 1 until words.size) {
            val left = words.subList(0, cut).joinToString(" ")
            val right = words.subList(cut, words.size).joinToString(" ")
            if (left.length > LINE || right.length > LINE) continue
            var score = abs(left.length - right.length).toDouble()
            if (left.endsWith(",") || left.endsWith(";") || left.endsWith(":")) score -= 12
            if (left.endsWith(".") || left.endsWith("!") || left.endsWith("?")) score -= 16
            if (words[cut - 1].lowercase() in attached) score += 20
            if (score < bestScore) { bestScore = score; best = cut }
        }
        if (best < 0) best = max(1, words.size / 2)
        return words.subList(0, best).joinToString(" ") + "\n" + words.subList(best, words.size).joinToString(" ")
    }

    /** Durées à la vitesse de lecture, sans chevauchement et sans clignotement. */
    private fun retime(cues: List<Cue>): List<Cue> {
        var previousEnd = -1L
        for ((index, cue) in cues.withIndex()) {
            val letters = cue.text.replace("\n", " ").length
            val readable = min(MAX_MS, max(MIN_MS, (500 + letters / CHARS_PER_SECOND * 1000).toLong()))
            if (cue.start <= previousEnd) cue.start = previousEnd + GAP_MS
            var end = max(cue.end, cue.start + readable)
            if (index + 1 < cues.size) {
                val next = cues[index + 1].start
                if (next - GAP_MS > cue.start) end = min(end, next - GAP_MS)
            }
            if (end - cue.start < 900) end = cue.start + 900
            cue.end = end
            previousEnd = end
        }
        return cues
    }
}
