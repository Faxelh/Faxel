package com.faxel.app.playback

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.util.LruCache
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import java.io.File
import kotlin.math.abs

/**
 * Images d'aperçu de la vidéo (pendant le défilement) et découpage en scènes (chapitres).
 * Tout est calculé sur le téléphone, avec un seul lecteur d'images gardé ouvert.
 */
object FramePreview {

    private var retriever: MediaMetadataRetriever? = null
    private var openedPath: String? = null
    private val cache = object : LruCache<Long, Bitmap>(24) {}

    /** Une image toutes les deux secondes : assez précis, et peu de calculs. */
    fun stepped(ms: Long): Long = (ms / 2000L) * 2000L

    @Synchronized
    private fun reader(path: String): MediaMetadataRetriever? {
        if (openedPath != path) {
            runCatching { retriever?.release() }
            retriever = runCatching { MediaMetadataRetriever().apply { setDataSource(path) } }.getOrNull()
            openedPath = if (retriever != null) path else null
            cache.evictAll()
        }
        return retriever
    }

    @Synchronized
    fun close() {
        runCatching { retriever?.release() }
        retriever = null
        openedPath = null
        cache.evictAll()
    }

    /** L'image de la vidéo à cet instant (null si elle n'est pas lisible). */
    suspend fun frame(path: String, ms: Long): Bitmap? = withContext(Dispatchers.IO) {
        val at = stepped(ms.coerceAtLeast(0))
        cache.get(at)?.let { return@withContext it }
        val bitmap = runCatching {
            reader(path)?.getFrameAtTime(at * 1000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
        }.getOrNull() ?: return@withContext null
        val small = runCatching {
            val width = 320
            val height = (bitmap.height.toFloat() / bitmap.width * width).toInt().coerceAtLeast(1)
            Bitmap.createScaledBitmap(bitmap, width, height, true)
        }.getOrDefault(bitmap)
        cache.put(at, small)
        small
    }
}

/**
 * Chapitres : on compare une empreinte de luminosité d'une image à l'autre ; un grand écart
 * est un changement de plan. Les coupures espacées d'au moins 25 secondes font un chapitre.
 */
object SceneScan {

    var running by mutableStateOf(false)
        private set
    var progress by mutableStateOf(0f)
        private set
    /** Débuts de chapitre, en millisecondes, pour la vidéo en cours. */
    var chapters by mutableStateOf<List<Long>>(emptyList())
        private set

    private var forPath: String? = null
    private var stopAsked = false

    private const val GRID = 8
    private const val STEP_MS = 3_000L
    private const val MIN_GAP_MS = 25_000L
    private const val THRESHOLD = 28f

    fun stop() { stopAsked = true }

    /** Chapitres déjà calculés pour cette vidéo (vide sinon). */
    fun load(path: String) {
        if (forPath == path) return
        forPath = path
        chapters = read(path)
    }

    /** Dossier de cache, donné une fois par le lecteur. */
    private var cacheFolder: File? = null

    fun useCache(folder: File) { cacheFolder = folder }

    private fun store(path: String): File? {
        val root = cacheFolder ?: return null
        val folder = File(root, "chapitres").apply { mkdirs() }
        return File(folder, "${path.hashCode()}.json")
    }

    private fun read(path: String): List<Long> = runCatching {
        val file = store(path) ?: return emptyList()
        if (!file.exists()) return emptyList()
        val array = JSONArray(file.readText())
        (0 until array.length()).map { array.getLong(it) }
    }.getOrDefault(emptyList())

    private fun write(path: String, values: List<Long>) {
        runCatching {
            val array = JSONArray()
            values.forEach { array.put(it) }
            store(path)?.writeText(array.toString())
        }
    }

    /** Analyse la vidéo et range les chapitres trouvés. */
    suspend fun scan(path: String, durationMs: Long) {
        if (running || durationMs < 60_000) return
        running = true
        stopAsked = false
        progress = 0f
        forPath = path
        val found = withContext(Dispatchers.IO) {
            val retriever = runCatching { MediaMetadataRetriever().apply { setDataSource(path) } }.getOrNull()
                ?: return@withContext emptyList<Long>()
            val cuts = mutableListOf(0L)
            var previous: FloatArray? = null
            var last = 0L
            var at = 0L
            while (at < durationMs && !stopAsked) {
                val frame = runCatching {
                    retriever.getFrameAtTime(at * 1000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                }.getOrNull()
                if (frame != null) {
                    val signature = signature(frame)
                    val before = previous
                    if (before != null) {
                        var diff = 0f
                        for (i in signature.indices) diff += abs(signature[i] - before[i])
                        diff /= signature.size
                        if (diff > THRESHOLD && at - last >= MIN_GAP_MS) {
                            cuts.add(at)
                            last = at
                        }
                    }
                    previous = signature
                }
                at += STEP_MS
                progress = (at.toFloat() / durationMs).coerceIn(0f, 1f)
            }
            runCatching { retriever.release() }
            cuts
        }
        if (found.size > 1) {
            chapters = found
            write(path, found)
        }
        progress = 0f
        running = false
    }

    /** Petite grille de luminosité : l'empreinte d'une image. */
    private fun signature(frame: Bitmap): FloatArray {
        val small = runCatching { Bitmap.createScaledBitmap(frame, GRID, GRID, true) }.getOrNull()
            ?: return FloatArray(GRID * GRID)
        val out = FloatArray(GRID * GRID)
        var i = 0
        for (y in 0 until GRID) {
            for (x in 0 until GRID) {
                val pixel = small.getPixel(x, y)
                val r = (pixel shr 16) and 0xFF
                val g = (pixel shr 8) and 0xFF
                val b = pixel and 0xFF
                out[i++] = 0.299f * r + 0.587f * g + 0.114f * b
            }
        }
        return out
    }
}
