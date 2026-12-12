package com.faxel.app.ui

import android.net.Uri
import androidx.annotation.OptIn
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.RangeSlider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.Presentation
import androidx.media3.effect.ScaleAndRotateTransformation
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import com.faxel.app.R
import com.faxel.app.data.str
import com.faxel.app.engine.Engine
import com.faxel.app.playback.VideoState
import kotlinx.coroutines.delay
import java.io.File

private fun clock(ms: Long): String {
    val s = ms / 1000
    return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, (s / 60) % 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
}

/**
 * Couper et rogner : garder un passage, recadrer (story, carré…), tourner, retirer le son.
 * Une copie est créée à côté de la vidéo ; l'original n'est pas touché.
 */
@OptIn(UnstableApi::class)
@Composable
fun VideoEditDialog(onClose: () -> Unit) {
    val context = LocalContext.current
    val file = VideoState.current
    val total = (VideoState.player?.duration ?: 0L).coerceAtLeast(1_000L)
    val now = (VideoState.player?.currentPosition ?: 0L).coerceIn(0L, total)
    var range by remember { mutableStateOf(now.toFloat()..minOf(total, now + 30_000L).toFloat()) }
    var ratio by remember { mutableFloatStateOf(0f) }
    var quarter by remember { mutableIntStateOf(0) }
    var mute by remember { mutableStateOf(false) }
    var transformer by remember { mutableStateOf<Transformer?>(null) }
    var progress by remember { mutableFloatStateOf(0f) }
    var done by remember { mutableStateOf<File?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val running = transformer != null

    LaunchedEffect(transformer) {
        val current = transformer ?: return@LaunchedEffect
        val holder = ProgressHolder()
        while (transformer === current) {
            if (current.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) progress = holder.progress / 100f
            delay(250)
        }
    }

    val ratios = listOf(
        str(R.string.ve_original) to 0f, "9:16" to 9f / 16f, "1:1" to 1f, "4:5" to 4f / 5f, "16:9" to 16f / 9f,
    )

    AlertDialog(
        onDismissRequest = { if (!running) onClose() },
        title = { Text(str(R.string.ve_title)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(str(R.string.ve_keep, clock(range.start.toLong()), clock(range.endInclusive.toLong())), fontSize = 13.sp)
                RangeSlider(
                    value = range,
                    onValueChange = { if (it.endInclusive - it.start >= 500f) range = it },
                    valueRange = 0f..total.toFloat(),
                    enabled = !running,
                )
                Text(str(R.string.ve_frame), fontSize = 13.sp)
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    ratios.forEach { (label, value) ->
                        Text(
                            label,
                            fontSize = 13.sp,
                            color = if (ratio == value) Color.White else Color.White.copy(alpha = 0.8f),
                            modifier = Modifier
                                .background(if (ratio == value) accent else Color.White.copy(alpha = 0.1f), RoundedCornerShape(50))
                                .clickable(enabled = !running) { ratio = value }
                                .padding(horizontal = 12.dp, vertical = 7.dp),
                        )
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedButton(enabled = !running, onClick = { quarter = (quarter + 1) % 4 }) {
                        Text(if (quarter == 0) str(R.string.ve_rotate) else str(R.string.ve_rotated, quarter * 90))
                    }
                    Text(str(R.string.ve_mute), fontSize = 13.sp, modifier = Modifier.weight(1f))
                    Switch(checked = mute, onCheckedChange = { mute = it }, enabled = !running)
                }
                if (running) {
                    LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth(), color = accent)
                    Text(str(R.string.ve_working, (progress * 100).toInt()), fontSize = 12.sp)
                }
                done?.let { Text(str(R.string.ve_done, it.name), fontSize = 13.sp, color = accent) }
                error?.let { Text(it, fontSize = 12.sp, color = Color(0xFFFF7373)) }
            }
        },
        confirmButton = {
            if (running) {
                TextButton(onClick = { transformer?.cancel(); transformer = null }) { Text(str(R.string.ai_stop)) }
            } else {
                Button(enabled = file != null, onClick = {
                    val input = file ?: return@Button
                    error = null
                    done = null
                    progress = 0f
                    val stem = input.nameWithoutExtension + " (" + str(R.string.ve_suffix) + ")"
                    var output = File(input.parentFile, "$stem.mp4")
                    var n = 2
                    while (output.exists()) output = File(input.parentFile, "$stem ${n++}.mp4")
                    val target = output
                    try {
                        val clipping = MediaItem.ClippingConfiguration.Builder()
                            .setStartPositionMs(range.start.toLong())
                            .setEndPositionMs(range.endInclusive.toLong())
                            .build()
                        val item = MediaItem.Builder().setUri(Uri.fromFile(input)).setClippingConfiguration(clipping).build()
                        val effects = mutableListOf<Effect>()
                        // Media3 tourne dans le sens inverse des aiguilles d'une montre.
                        if (quarter != 0) effects += ScaleAndRotateTransformation.Builder()
                            .setRotationDegrees((360 - quarter * 90).toFloat()).build()
                        if (ratio > 0f) effects += Presentation.createForAspectRatio(ratio, Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP)
                        val edited = EditedMediaItem.Builder(item)
                            .setRemoveAudio(mute)
                            .setEffects(Effects(emptyList(), effects))
                            .build()
                        val built = Transformer.Builder(context)
                            .setVideoMimeType(MimeTypes.VIDEO_H264)
                            .setAudioMimeType(MimeTypes.AUDIO_AAC)
                            .addListener(object : Transformer.Listener {
                                override fun onCompleted(composition: Composition, result: ExportResult) {
                                    transformer = null
                                    done = target
                                    runCatching { Engine.refreshLibrary() }
                                }
                                override fun onError(composition: Composition, result: ExportResult, exception: ExportException) {
                                    transformer = null
                                    target.delete()
                                    error = exception.localizedMessage ?: str(R.string.ve_failed)
                                }
                            })
                            .build()
                        transformer = built
                        built.start(edited, target.absolutePath)
                    } catch (failure: Exception) {
                        transformer = null
                        target.delete()
                        error = failure.localizedMessage ?: str(R.string.ve_failed)
                    }
                }) { Text(str(R.string.ve_create)) }
            }
        },
        dismissButton = { TextButton(enabled = !running, onClick = onClose) { Text(str(R.string.ai_close)) } },
    )
}
