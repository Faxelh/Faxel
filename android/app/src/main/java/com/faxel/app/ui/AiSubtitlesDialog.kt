package com.faxel.app.ui

import android.content.Intent
import android.text.format.DateFormat
import android.widget.Toast
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import com.faxel.app.R
import com.faxel.app.data.Prefs
import com.faxel.app.data.SpeechSubtitles
import com.faxel.app.data.SubtitleTranslator
import com.faxel.app.data.VoskEngine
import com.faxel.app.data.str
import com.faxel.app.playback.VideoState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale

private fun languageName(code: String): String =
    SubtitleTranslator.languages.firstOrNull { it.first == code }?.second
        ?: Locale(code).getDisplayLanguage(Locale(code)).replaceFirstChar { it.titlecase() }

/**
 * Sous-titres IA : la voix de la vidéo devient des sous-titres, sur le téléphone.
 * Moteur embarqué (Vosk) : une voix par langue à télécharger une fois, puis tout se fait hors ligne.
 */
@Composable
fun AiSubtitlesDialog(onClose: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val current = VideoState.current
    val appLanguage = Locale.getDefault().language
    var language by remember { mutableStateOf("en") }
    var languageMenu by remember { mutableStateOf(false) }
    var ready by remember(language) { mutableStateOf(VoskEngine.ready(context, language)) }
    var downloading by remember { mutableStateOf<Float?>(null) }
    var working by remember { mutableStateOf<Float?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var made by remember { mutableStateOf<File?>(null) }
    var target by remember { mutableStateOf(if (appLanguage in SubtitleTranslator.languages.map { it.first }) appLanguage else "fr") }
    var targetMenu by remember { mutableStateOf(false) }
    var translating by remember { mutableStateOf(false) }
    var library by remember { mutableStateOf(false) }
    val busy = downloading != null || working != null || translating

    if (library) {
        SubtitleLibraryDialog(onClose = { library = false })
        return
    }

    AlertDialog(
        onDismissRequest = { if (!busy) onClose() },
        title = { Text(str(R.string.ai_title)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                // 1. Langue parlée
                Text(str(R.string.ai_spoken), fontSize = 13.sp, color = Color.White.copy(alpha = 0.7f))
                Box {
                    OutlinedButton(onClick = { languageMenu = true }, enabled = !busy) { Text(languageName(language)) }
                    DropdownMenu(expanded = languageMenu, onDismissRequest = { languageMenu = false }) {
                        VoskEngine.languages.forEach { code ->
                            DropdownMenuItem(
                                text = { Text(languageName(code) + if (VoskEngine.ready(context, code)) "  ✓" else "") },
                                onClick = { language = code; languageMenu = false; error = null },
                            )
                        }
                    }
                }
                // 2. Voix de reconnaissance
                if (!ready) {
                    Text(str(R.string.ai_voice_missing, languageName(language), VoskEngine.sizeMb(language)), fontSize = 13.sp)
                    val progress = downloading
                    if (progress != null) {
                        LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth(), color = accent)
                        Text(str(R.string.ai_downloading, (progress * 100).toInt()), fontSize = 12.sp)
                        TextButton(onClick = { VoskEngine.cancelDownload() }) { Text(str(R.string.ai_stop)) }
                    } else {
                        Button(enabled = !busy, onClick = {
                            error = null
                            downloading = 0f
                            scope.launch {
                                val failure = withContext(Dispatchers.IO) {
                                    VoskEngine.download(context, language) { downloading = it }
                                }
                                downloading = null
                                ready = VoskEngine.ready(context, language)
                                error = failure
                            }
                        }) { Text(str(R.string.ai_download)) }
                    }
                } else {
                    Text(str(R.string.ai_voice_ready, languageName(language)), fontSize = 13.sp, color = accent)
                }
                // 3. Sons de la scène
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(str(R.string.ai_sounds), fontSize = 14.sp, modifier = Modifier.weight(1f))
                    Switch(checked = Prefs.subtitleSounds.value, onCheckedChange = { Prefs.subtitleSounds.value = it }, enabled = !busy)
                }
                // 4. Génération
                val progress = working
                if (progress != null) {
                    LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth(), color = accent)
                    Text(
                        if (progress >= 0.999f && Prefs.subtitleSounds.value) str(R.string.ai_sounds_working)
                        else str(R.string.db_listening, (progress * 100).toInt()),
                        fontSize = 12.sp,
                    )
                    TextButton(onClick = { SpeechSubtitles.stop() }) { Text(str(R.string.ai_stop)) }
                } else {
                    Button(
                        enabled = !busy && current != null && SpeechSubtitles.available(context, language),
                        onClick = {
                            val video = current ?: return@Button
                            error = null
                            made = null
                            working = 0.01f
                            scope.launch {
                                val file = withContext(Dispatchers.IO) {
                                    SpeechSubtitles.generate(context, video, language) { working = it }
                                }
                                working = null
                                if (file == null) {
                                    error = SpeechSubtitles.lastReason ?: str(R.string.db_nothing)
                                } else {
                                    made = file
                                    VideoState.attachTranslatedSubtitle(file)
                                }
                            }
                        },
                    ) { Text(str(R.string.ai_generate)) }
                }
                // 5. Traduction (facultative)
                val result = made
                if (result != null) {
                    Text(str(R.string.ai_done), fontSize = 13.sp, color = accent)
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(str(R.string.ai_translate_to), fontSize = 13.sp)
                        Box {
                            OutlinedButton(onClick = { targetMenu = true }, enabled = !busy) { Text(languageName(target)) }
                            DropdownMenu(expanded = targetMenu, onDismissRequest = { targetMenu = false }) {
                                SubtitleTranslator.languages.filter { it.first != language }.forEach { (code, label) ->
                                    DropdownMenuItem(text = { Text(label) }, onClick = { target = code; targetMenu = false })
                                }
                            }
                        }
                    }
                    if (translating) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            CircularProgressIndicator(modifier = Modifier.size(20.dp), color = accent, strokeWidth = 2.dp)
                            Text(str(R.string.db_translating), fontSize = 12.sp)
                        }
                    } else {
                        OutlinedButton(enabled = !busy && target != language, onClick = {
                            translating = true
                            error = null
                            scope.launch {
                                val outcome = runCatching {
                                    withContext(Dispatchers.IO) {
                                        SubtitleTranslator.translate(context, result, language, target).also { file ->
                                            runCatching {
                                                file.copyTo(File(SpeechSubtitles.folder(context), file.name), overwrite = true)
                                            }
                                        }
                                    }
                                }
                                translating = false
                                outcome.onSuccess { VideoState.attachTranslatedSubtitle(it) }
                                    .onFailure { error = it.localizedMessage ?: str(R.string.db_failed) }
                            }
                        }) { Text(str(R.string.ai_translate)) }
                    }
                }
                error?.let { Text(it, color = Color(0xFFFF7373), fontSize = 12.sp) }
                TextButton(onClick = { library = true }, enabled = !busy) {
                    Icon(Icons.Rounded.Folder, null)
                    Text("  " + str(R.string.ai_my_subtitles))
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(enabled = !busy, onClick = onClose) { Text(str(R.string.ai_close)) } },
    )
}

/** « Mes sous-titres » : les sous-titres faits par Cinevo, à réutiliser, partager ou supprimer. */
@Composable
fun SubtitleLibraryDialog(onClose: () -> Unit) {
    val context = LocalContext.current
    var version by remember { mutableStateOf(0) }
    val files = remember(version) {
        SpeechSubtitles.folder(context).listFiles()
            ?.filter { it.extension.lowercase() in setOf("srt", "vtt", "ass", "ssa") }
            ?.sortedByDescending { it.lastModified() }
            .orEmpty()
    }
    AlertDialog(
        onDismissRequest = onClose,
        title = { Text(str(R.string.ai_my_subtitles)) },
        text = {
            Column(
                Modifier.heightIn(max = 460.dp).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (files.isEmpty()) {
                    Text(str(R.string.ai_library_empty), fontSize = 13.sp, color = Color.White.copy(alpha = 0.7f))
                }
                files.forEach { file ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(file.nameWithoutExtension, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            Text(
                                DateFormat.getMediumDateFormat(context).format(file.lastModified()),
                                fontSize = 11.sp, color = Color.White.copy(alpha = 0.6f),
                            )
                        }
                        if (VideoState.current != null) {
                            TextButton(onClick = {
                                VideoState.attachTranslatedSubtitle(file)
                                Toast.makeText(context, str(R.string.ai_used), Toast.LENGTH_SHORT).show()
                            }) { Text(str(R.string.ai_use)) }
                        }
                        IconButton(onClick = {
                            runCatching {
                                val uri = FileProvider.getUriForFile(context, context.packageName + ".files", file)
                                val send = Intent(Intent.ACTION_SEND)
                                    .setType("text/plain")
                                    .putExtra(Intent.EXTRA_STREAM, uri)
                                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                context.startActivity(Intent.createChooser(send, file.name))
                            }
                        }) { Icon(Icons.Rounded.Share, null) }
                        IconButton(onClick = { file.delete(); version++ }) { Icon(Icons.Rounded.Delete, null) }
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onClose) { Text(str(R.string.ai_close)) } },
    )
}
