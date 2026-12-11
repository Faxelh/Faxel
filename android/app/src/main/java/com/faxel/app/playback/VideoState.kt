package com.faxel.app.playback

import android.content.Context
import android.media.AudioManager
import android.media.audiofx.LoudnessEnhancer
import android.net.Uri
import android.util.Rational
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.ExoPlayer
import com.faxel.app.data.Prefs
import com.faxel.app.data.Subtitles
import com.faxel.app.data.SubtitleFile
import com.faxel.app.data.SubtitleFormat
import java.io.File
import java.util.Locale
import kotlin.math.log10

/** Lecteur vidéo (plein écran, image dans l'image, sous-titres automatiques, reprise). */
object VideoState {
    var player: ExoPlayer? = null
        private set
    var open by mutableStateOf(false)
        private set
    var title by mutableStateOf("")
        private set
    var isPlaying by mutableStateOf(false)
        private set
    var inPip by mutableStateOf(false)
    var aspect by mutableStateOf(Rational(16, 9))
        private set

    /** Fichiers de la liste en cours (pour « épisode suivant », filigrane…). */
    var files by mutableStateOf<List<File>>(emptyList())
        private set
    var index by mutableStateOf(0)
        private set
    var speed by mutableStateOf(1f)
        private set
    var repeatOne by mutableStateOf(false)
        private set
    /** « Épisode suivant » annulé pour cette vidéo. */
    var cancelAutoNext by mutableStateOf(false)
        private set
    var sleepEnd by mutableStateOf<Long?>(null)
        private set
    var sleepAtEnd by mutableStateOf(false)
        private set
    /** Appui long : ×2 tant que le doigt reste posé. */
    var boosted by mutableStateOf(false)
        private set
    var volumeLevel by mutableStateOf(1f)
        private set
    private var volumeEnhancer: LoudnessEnhancer? = null
    private var enhancerSessionId = 0
    /** 0 = image entière, 1 = remplir l'écran, 2 = étirer. */
    var resize by mutableStateOf(0)
    /** Pistes de sous-titres et audio de la vidéo en cours. */
    var tracksVersion by mutableStateOf(0)
        private set
    var notice by mutableStateOf<String?>(null)

    val current: File? get() = files.getOrNull(index)
    val hasNext: Boolean get() = index + 1 < files.size

    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private val sleepRunnable = Runnable {
        player?.pause()
        sleepEnd = null
        notice = "sleep"
    }

    private lateinit var appContext: Context
    private val positions by lazy { appContext.getSharedPreferences("positions", Context.MODE_PRIVATE) }
    private val translatedSubtitles = mutableMapOf<String, MutableList<SubtitleFile>>()

    fun play(context: Context, files: List<File>, start: Int) {
        appContext = context.applicationContext
        if (files.isEmpty()) return
        VideoDubber.stop()
        AudioConnection.pause()
        val exo = player ?: ExoPlayer.Builder(appContext)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(), true)
            .setHandleAudioBecomingNoisy(true)
            .setSeekBackIncrementMs(10_000)
            .setSeekForwardIncrementMs(10_000)
            .build().also { created ->
                player = created
                created.addListener(listener)
            }
        exo.trackSelectionParameters = exo.trackSelectionParameters.buildUpon()
            .setPreferredTextLanguage(if (Prefs.autoSubtitles.value) Locale.getDefault().language else null)
            .setPreferredAudioLanguage(Locale.getDefault().language)
            .build()
        val items = files.map { item(it) }
        val index = start.coerceIn(items.indices)
        val saved = positions.getLong(files[index].absolutePath, 0L)
        exo.setMediaItems(items, index, if (saved > 10_000) saved else 0L)
        exo.repeatMode = if (repeatOne) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF
        handler.removeCallbacks(countdownTick)
        nextCountdown = null
        exo.pauseAtEndOfMediaItems = false
        exo.setPlaybackSpeed(speed)
        exo.prepare()
        exo.play()
        bindVolumeEnhancer(exo.audioSessionId)
        this.files = files
        this.index = index
        cancelAutoNext = false
        title = files[index].nameWithoutExtension
        open = true
    }

    /**
     * Copie nettoyée d'un fichier de sous-titres (deux lignes équilibrées, typographie,
     * minutage à la vitesse de lecture). L'original de l'utilisateur n'est jamais modifié.
     */
    private fun polished(sub: SubtitleFile): File {
        if (!Prefs.subtitlePolish.value) return sub.file
        if (!sub.file.name.endsWith(".srt", true) && !sub.file.name.endsWith(".vtt", true)) return sub.file
        if (!::appContext.isInitialized) return sub.file
        return runCatching {
            val folder = File(appContext.cacheDir, "sous-titres").apply { mkdirs() }
            val out = File(folder, "${sub.file.absolutePath.hashCode()}.srt")
            if (!out.exists() || out.lastModified() < sub.file.lastModified()) {
                val french = (sub.language ?: "").startsWith("fr") ||
                    Locale.getDefault().language.startsWith("fr")
                val text = SubtitleFormat.polish(sub.file.readText(Charsets.UTF_8), french)
                if (text.isBlank()) return sub.file
                out.writeText(text, Charsets.UTF_8)
            }
            out
        }.getOrDefault(sub.file)
    }

    private fun item(file: File): MediaItem {
        val subtitles = (translatedSubtitles[file.absolutePath].orEmpty() + Subtitles.find(file))
            .distinctBy { it.file.absolutePath }
        val configs = subtitles.mapIndexed { i, sub ->
            MediaItem.SubtitleConfiguration.Builder(Uri.fromFile(polished(sub)))
                .setMimeType(sub.mime)
                .setLanguage(sub.language)
                .setLabel(sub.label)
                .setSelectionFlags(if (i == 0 && Prefs.autoSubtitles.value) C.SELECTION_FLAG_DEFAULT else 0)
                .build()
        }
        return MediaItem.Builder()
            .setUri(Uri.fromFile(file))
            .setMediaId(file.absolutePath)
            .setMediaMetadata(MediaMetadata.Builder().setTitle(file.nameWithoutExtension).build())
            .setSubtitleConfigurations(configs)
            .build()
    }

    /** Ajoute la piste traduite au média courant sans perdre sa position de lecture. */
    fun attachTranslatedSubtitle(subtitle: File) {
        val exo = player ?: return
        val currentFile = current ?: return
        val wasPlaying = exo.isPlaying
        val position = exo.currentPosition
        val language = subtitle.nameWithoutExtension.substringAfterLast('.', "fr").takeIf { it.length in 2..3 } ?: "fr"
        val translated = SubtitleFile(
            file = subtitle,
            language = language,
            label = Locale(language).getDisplayLanguage(Locale.getDefault()).replaceFirstChar { it.titlecase() },
            forced = false,
        )
        translatedSubtitles.getOrPut(currentFile.absolutePath) { mutableListOf() }
            .apply { if (none { it.file.absolutePath == subtitle.absolutePath }) add(translated) }
        run {
            exo.trackSelectionParameters = exo.trackSelectionParameters.buildUpon()
                .setPreferredTextLanguage(language)
                .build()
        }
        val currentIndex = exo.currentMediaItemIndex.coerceAtLeast(0)
        val mediaItems = (0 until exo.mediaItemCount).map { mediaIndex ->
            if (mediaIndex == currentIndex) item(currentFile) else exo.getMediaItemAt(mediaIndex)
        }
        if (mediaItems.isNotEmpty()) {
            exo.setMediaItems(mediaItems, currentIndex, position)
        } else {
            exo.setMediaItem(item(currentFile), position)
        }
        exo.prepare()
        exo.playWhenReady = wasPlaying
        tracksVersion++
    }

    private val listener = object : Player.Listener {
        override fun onAudioSessionIdChanged(audioSessionId: Int) {
            bindVolumeEnhancer(audioSessionId)
        }

        override fun onIsPlayingChanged(playing: Boolean) {
            isPlaying = playing
            if (!playing) savePosition()
        }

        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            title = mediaItem?.mediaMetadata?.title?.toString() ?: ""
            index = player?.currentMediaItemIndex ?: index
            if (reason != Player.MEDIA_ITEM_TRANSITION_REASON_REPEAT) {
                handler.removeCallbacks(countdownTick)
                nextCountdown = null
                cancelAutoNext = false
                player?.pauseAtEndOfMediaItems = sleepAtEnd
            }
        }

        override fun onTracksChanged(tracks: androidx.media3.common.Tracks) {
            tracksVersion++
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            if (videoSize.width > 0 && videoSize.height > 0) {
                val ratio = videoSize.width.toFloat() * videoSize.pixelWidthHeightRatio / videoSize.height
                // Android n'accepte que des proportions entre 1:2,39 et 2,39:1 pour l'image dans l'image.
                val clamped = ratio.coerceIn(0.42f, 2.38f)
                aspect = Rational((clamped * 1000).toInt(), 1000)
            }
        }

        override fun onPlaybackStateChanged(state: Int) {
            if (state == Player.STATE_ENDED) {
                player?.currentMediaItem?.mediaId?.let { positions.edit().remove(it).apply() }
            }
        }
    }

    private fun bindVolumeEnhancer(sessionId: Int) {
        if (sessionId <= 0 || sessionId == enhancerSessionId) return
        runCatching { volumeEnhancer?.release() }
        enhancerSessionId = sessionId
        volumeEnhancer = runCatching { LoudnessEnhancer(sessionId).apply { enabled = true } }.getOrNull()
        applyVolumeLevel()
    }

    /** Geste vertical à droite : on agit sur le volume du téléphone, comme les autres lecteurs.
     *  Au-delà de 100 %, le volume du téléphone reste au maximum et on amplifie le son. */
    fun applyVolumeLevelFromGesture(level: Float) {
        volumeLevel = level.coerceIn(0f, 2f)
        setDeviceVolume(volumeLevel.coerceAtMost(1f))
        applyVolumeLevel()
    }

    /** Le vrai volume du téléphone (flux multimédia), de 0 à 1. */
    private fun setDeviceVolume(fraction: Float) {
        if (!::appContext.isInitialized) return
        val manager = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        runCatching {
            val max = manager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
            val index = Math.round(fraction.coerceIn(0f, 1f) * max)
            manager.setStreamVolume(AudioManager.STREAM_MUSIC, index, 0)
        }
    }

    /** Niveau de départ du geste : le volume du téléphone, ou le niveau amplifié en cours. */
    fun gestureStartVolume(): Float = if (volumeLevel > 1f) volumeLevel else deviceVolumeFraction()

    /** Volume du téléphone au moment où l'on pose le doigt (0 à 1). */
    fun deviceVolumeFraction(): Float {
        if (!::appContext.isInitialized) return volumeLevel.coerceAtMost(1f)
        val manager = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            ?: return volumeLevel.coerceAtMost(1f)
        val max = manager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        if (max <= 0) return volumeLevel.coerceAtMost(1f)
        return manager.getStreamVolume(AudioManager.STREAM_MUSIC).toFloat() / max
    }

    fun refreshVolume() = applyVolumeLevel()

    private fun applyVolumeLevel() {
        // Le niveau du geste passe par le volume du téléphone : le lecteur reste à fond,
        // sinon les deux réglages se multiplieraient et le son deviendrait inaudible.
        player?.volume = if (VideoDubber.active) 0f else 1f
        val gainMb = if (volumeLevel > 1f) (2000f * log10(volumeLevel)).toInt() else 0
        runCatching {
            volumeEnhancer?.setTargetGain(gainMb)
            volumeEnhancer?.enabled = true
        }
    }

    fun savePosition() {
        val exo = player ?: return
        val id = exo.currentMediaItem?.mediaId ?: return
        if (!::appContext.isInitialized) return
        val position = exo.currentPosition
        val duration = exo.duration
        val editor = positions.edit()
        if (duration > 0 && position > duration - 30_000) editor.remove(id) else editor.putLong(id, position)
        editor.apply()
    }

    fun pause() {
        player?.pause()
    }

    fun toggle() {
        val exo = player ?: return
        if (exo.isPlaying) exo.pause() else {
            if (exo.playbackState == Player.STATE_ENDED) exo.seekTo(0)
            exo.play()
        }
    }

    fun seekBy(ms: Long) {
        val exo = player ?: return
        val duration = exo.duration.takeIf { it > 0 } ?: Long.MAX_VALUE
        exo.seekTo((exo.currentPosition + ms).coerceIn(0, duration))
    }

    fun seekTo(ms: Long) {
        player?.seekTo(ms.coerceAtLeast(0))
    }

    fun next() {
        val exo = player ?: return
        if (exo.hasNextMediaItem()) exo.seekToNextMediaItem()
    }

    fun playEpisode(target: Int) {
        val exo = player ?: return
        if (target !in files.indices || target == index) return
        savePosition()
        exo.seekTo(target, 0L)
        exo.play()
    }

    fun previous() {
        val exo = player ?: return
        if (exo.currentPosition > 5_000 || !exo.hasPreviousMediaItem()) exo.seekTo(0) else exo.seekToPreviousMediaItem()
    }

    @JvmName("changeSpeed")
    fun setSpeed(value: Float) {
        speed = value
        if (!boosted) player?.setPlaybackSpeed(value)
    }

    @JvmName("changeBoost")
    fun setBoost(on: Boolean) {
        if (on == boosted) return
        boosted = on
        player?.setPlaybackSpeed(if (on) maxOf(2f, speed) else speed)
    }

    fun toggleRepeat() {
        repeatOne = !repeatOne
        player?.repeatMode = if (repeatOne) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF
    }

    /** « Épisode suivant » annulé : la vidéo s'arrête à la fin au lieu d'enchaîner. */
    fun cancelNext() {
        cancelAutoNext = true
        stopCountdown()
        player?.pauseAtEndOfMediaItems = true
    }

    /** Compte à rebours « Épisode suivant dans 5, 4, 3, 2, 1 », mené par une vraie horloge. */
    var nextCountdown by mutableStateOf<Int?>(null)
        private set

    private val countdownTick = object : Runnable {
        override fun run() {
            val count = nextCountdown ?: return
            val exo = player ?: return stopCountdown()
            val duration = exo.duration
            val atEnd = exo.playbackState == Player.STATE_ENDED ||
                (duration > 0 && exo.currentPosition >= duration - 1_500)
            if (!exo.isPlaying && !atEnd) {
                // En pause : le compte attend.
                handler.postDelayed(this, 1_000)
                return
            }
            if (count > 1) {
                nextCountdown = count - 1
                handler.postDelayed(this, 1_000)
            } else {
                stopCountdown()
                if (exo.hasNextMediaItem() && !cancelAutoNext) {
                    exo.seekToNextMediaItem()
                    exo.play()
                }
            }
        }
    }

    fun startCountdown(seconds: Int) {
        if (nextCountdown != null) return
        nextCountdown = seconds.coerceIn(1, 5)
        // La vidéo attend la fin du compte (au lieu d'enchaîner seule sur « 2 »).
        player?.pauseAtEndOfMediaItems = true
        handler.removeCallbacks(countdownTick)
        handler.postDelayed(countdownTick, 1_000)
    }

    fun stopCountdown() {
        handler.removeCallbacks(countdownTick)
        if (nextCountdown != null) {
            nextCountdown = null
            player?.pauseAtEndOfMediaItems = sleepAtEnd || cancelAutoNext
        }
    }

    /** Minuterie : 0 = désactivée, -1 = fin de la vidéo. */
    fun setSleep(minutes: Int) {
        handler.removeCallbacks(sleepRunnable)
        sleepEnd = null
        sleepAtEnd = minutes == -1
        player?.pauseAtEndOfMediaItems = sleepAtEnd || cancelAutoNext
        if (minutes > 0) {
            sleepEnd = System.currentTimeMillis() + minutes * 60_000L
            handler.postDelayed(sleepRunnable, minutes * 60_000L)
        }
    }

    // Pistes : sous-titres et audio

    data class TrackChoice(val label: String, val group: androidx.media3.common.TrackGroup, val index: Int, val selected: Boolean)

    fun choices(type: Int): List<TrackChoice> {
        val exo = player ?: return emptyList()
        val out = ArrayList<TrackChoice>()
        for (group in exo.currentTracks.groups) {
            if (group.type != type) continue
            for (i in 0 until group.length) {
                if (!group.isTrackSupported(i)) continue
                val format = group.getTrackFormat(i)
                val label = format.label
                    ?: format.language?.let { Locale(it).getDisplayLanguage(Locale.getDefault()).replaceFirstChar { c -> c.titlecase() } }
                    ?: "#${out.size + 1}"
                out += TrackChoice(label, group.mediaTrackGroup, i, group.isTrackSelected(i))
            }
        }
        return out
    }

    fun select(type: Int, choice: TrackChoice?) {
        val exo = player ?: return
        val builder = exo.trackSelectionParameters.buildUpon()
        if (choice == null) {
            builder.setTrackTypeDisabled(type, true)
        } else {
            builder.setTrackTypeDisabled(type, false)
                .setOverrideForType(androidx.media3.common.TrackSelectionOverride(choice.group, choice.index))
        }
        exo.trackSelectionParameters = builder.build()
    }

    fun close() {
        VideoDubber.stop()
        handler.removeCallbacks(countdownTick)
        nextCountdown = null
        savePosition()
        player?.run {
            removeListener(listener)
            release()
        }
        player = null
        runCatching { volumeEnhancer?.release() }
        volumeEnhancer = null
        enhancerSessionId = 0
        volumeLevel = 1f
        isPlaying = false
        open = false
        inPip = false
        boosted = false
        handler.removeCallbacks(sleepRunnable)
        sleepEnd = null
        sleepAtEnd = false
    }
}
