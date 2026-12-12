package com.faxel.app.ui

import com.faxel.app.R
import androidx.compose.foundation.layout.Arrangement
import com.faxel.app.data.str
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.faxel.app.data.SubtitleTranslator
import com.faxel.app.data.SpeechSubtitles
import com.faxel.app.data.SubtitleFile
import com.faxel.app.data.Subtitles
import com.faxel.app.playback.VideoDubber
import com.faxel.app.playback.VideoState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Doublage en français : traduit les sous-titres de la vidéo (traduction hors ligne de Google),
 * puis les fait lire par la voix de synthèse d'Android. La voix d'origine est coupée.
 */
@Composable
fun DubDialog(onClose: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val current = VideoState.current
    val subtitle = remember(current) { current?.let { Subtitles.find(it).firstOrNull() } }
    var sourceLanguage by remember(subtitle) { mutableStateOf(subtitle?.language ?: "en") }
    var sourceMenu by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    // Sous-titres fabriqués à partir de la voix de la vidéo, sur ce téléphone.
    var madeSubtitle by remember(current) { mutableStateOf<SubtitleFile?>(null) }
    var transcribing by remember { mutableStateOf(0f) }
    val canTranscribe = remember { SpeechSubtitles.available(context) }
    val usable = madeSubtitle ?: subtitle

    AlertDialog(
        onDismissRequest = { if (!working) onClose() },
        title = { Text(str(R.string.db_title_fr)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (VideoDubber.active) {
                    Text(str(R.string.db_active), color = accent, fontSize = 13.sp)
                    OutlinedButton(onClick = { VideoDubber.stop() }) { Text(str(R.string.db_stop)) }
                }
                if (usable == null) {
                    if (canTranscribe) {
                        Text(
                            str(R.string.db_no_subs_1) +
                                str(R.string.db_no_subs_2),
                            fontSize = 13.sp, color = Color(0xFFFFB84D),
                        )
                        OutlinedButton(
                            enabled = !working,
                            onClick = {
                                working = true
                                error = null
                                transcribing = 0.01f
                                scope.launch {
                                    val made = withContext(Dispatchers.IO) {
                                        current?.let { video ->
                                            SpeechSubtitles.generate(context, video, sourceLanguage) { value ->
                                                transcribing = value
                                            }
                                        }
                                    }
                                    working = false
                                    transcribing = 0f
                                    if (made == null) {
                                        // On dit pourquoi : langue non téléchargée, son illisible,
                                        // ou pas de reconnaissance hors ligne sur ce téléphone.
                                        error = SpeechSubtitles.lastReason ?: str(R.string.db_nothing)
                                    } else {
                                        madeSubtitle = SubtitleFile(made, sourceLanguage, "Transcription", false)
                                        VideoState.attachTranslatedSubtitle(made)
                                    }
                                }
                            },
                        ) { Text(str(R.string.db_write_subs)) }
                    } else {
                        Text(
                            str(R.string.db_no_speech_1) +
                                str(R.string.db_no_speech_2),
                            fontSize = 13.sp, color = Color(0xFFFFB84D),
                        )
                    }
                }
                if (usable != null) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(str(R.string.db_language), fontSize = 13.sp)
                        Box {
                            OutlinedButton(onClick = { sourceMenu = true }, enabled = !working) {
                                Text(SubtitleTranslator.languages.firstOrNull { it.first == sourceLanguage }?.second ?: sourceLanguage)
                            }
                            DropdownMenu(expanded = sourceMenu, onDismissRequest = { sourceMenu = false }) {
                                SubtitleTranslator.languages.forEach { (code, label) ->
                                    DropdownMenuItem(text = { Text(label) }, onClick = { sourceLanguage = code; sourceMenu = false })
                                }
                            }
                        }
                    }
                }
                CloudVoiceSettings(enabled = !working)
                Text(
                    "À savoir\n" +
                        "• La voix de synthèse n'imite pas les acteurs : ce n'est pas un vrai doublage de film comme sur Netflix, qui demande un service en ligne.\n" +
                        "• Le modèle de traduction (quelques dizaines de Mo) est téléchargé une seule fois, au premier usage.\n" +
                        str(R.string.db_quality_note),
                    fontSize = 12.sp, color = Color.White.copy(alpha = 0.7f),
                )
                if (working) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        CircularProgressIndicator(modifier = Modifier.size(22.dp), color = accent, strokeWidth = 2.dp)
                        Text(
                            if (transcribing > 0f) str(R.string.db_listening, (transcribing * 100).toInt())
                            else str(R.string.db_translating),
                            fontSize = 12.sp,
                        )
                    }
                }
                error?.let { Text(it, color = Color(0xFFFF7373), fontSize = 12.sp) }
            }
        },
        confirmButton = {
            TextButton(enabled = !working && usable != null, onClick = {
                val source = usable ?: return@TextButton
                working = true
                error = null
                scope.launch {
                    val result = runCatching {
                        withContext(Dispatchers.IO) {
                            if (sourceLanguage == "fr") source.file
                            else SubtitleTranslator.translate(context, source.file, sourceLanguage, "fr")
                        }
                    }
                    working = false
                    result.onSuccess { file ->
                        if (VideoDubber.start(context, file)) {
                            if (file != source.file) VideoState.attachTranslatedSubtitle(file)
                            onClose()
                        } else {
                            error = str(R.string.db_no_lines)
                        }
                    }.onFailure { failure ->
                        error = failure.localizedMessage ?: str(R.string.db_failed)
                    }
                }
            }) { Text(if (working) "Patientez…" else str(R.string.db_dub_fr)) }
        },
        dismissButton = { TextButton(enabled = !working, onClick = onClose) { Text("Fermer") } },
    )
}


/** Réglages des voix IA en ligne : interrupteur, clé du service, voix principale et deuxième voix. */
@Composable
private fun CloudVoiceSettings(enabled: Boolean) {
    var wanted by remember { mutableStateOf(com.faxel.app.playback.CloudVoice.wanted) }
    var hasKey by remember { mutableStateOf(com.faxel.app.playback.CloudVoice.apiKey != null) }
    var keyText by remember { mutableStateOf("") }
    var main by remember { mutableStateOf(com.faxel.app.playback.CloudVoice.mainVoice) }
    var other by remember { mutableStateOf(com.faxel.app.playback.CloudVoice.otherVoice) }
    var mainMenu by remember { mutableStateOf(false) }
    var otherMenu by remember { mutableStateOf(false) }
    val voices = com.faxel.app.playback.CloudVoice.voices
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(str(R.string.cv_title), fontSize = 14.sp, modifier = Modifier.weight(1f))
            androidx.compose.material3.Switch(checked = wanted, enabled = enabled, onCheckedChange = {
                wanted = it
                com.faxel.app.playback.CloudVoice.wanted = it
            })
        }
        if (wanted) {
            if (hasKey) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(str(R.string.cv_key_saved), fontSize = 13.sp, color = accent, modifier = Modifier.weight(1f))
                    TextButton(onClick = {
                        com.faxel.app.playback.CloudVoice.apiKey = null
                        hasKey = false
                    }) { Text(str(R.string.cv_remove)) }
                }
            } else {
                androidx.compose.material3.OutlinedTextField(
                    value = keyText,
                    onValueChange = { keyText = it },
                    singleLine = true,
                    label = { Text(str(R.string.cv_key_hint)) },
                    visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                )
                TextButton(enabled = keyText.trim().length >= 20, onClick = {
                    com.faxel.app.playback.CloudVoice.apiKey = keyText
                    keyText = ""
                    hasKey = com.faxel.app.playback.CloudVoice.apiKey != null
                }) { Text(str(R.string.cv_save_key)) }
                Text(str(R.string.cv_where), fontSize = 12.sp, color = Color.White.copy(alpha = 0.7f))
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(str(R.string.cv_main), fontSize = 13.sp)
                Box {
                    OutlinedButton(onClick = { mainMenu = true }) { Text(voices.firstOrNull { it.first == main }?.second ?: main) }
                    DropdownMenu(expanded = mainMenu, onDismissRequest = { mainMenu = false }) {
                        voices.forEach { (id, label) ->
                            DropdownMenuItem(text = { Text(label) }, onClick = {
                                main = id; com.faxel.app.playback.CloudVoice.mainVoice = id; mainMenu = false
                            })
                        }
                    }
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(str(R.string.cv_other), fontSize = 13.sp)
                Box {
                    OutlinedButton(onClick = { otherMenu = true }) { Text(voices.firstOrNull { it.first == other }?.second ?: other) }
                    DropdownMenu(expanded = otherMenu, onDismissRequest = { otherMenu = false }) {
                        voices.forEach { (id, label) ->
                            DropdownMenuItem(text = { Text(label) }, onClick = {
                                other = id; com.faxel.app.playback.CloudVoice.otherVoice = id; otherMenu = false
                            })
                        }
                    }
                }
            }
        }
        com.faxel.app.playback.VideoDubber.cloudError?.let {
            Text(it, fontSize = 12.sp, color = Color(0xFFFFB84D))
        }
    }
}
