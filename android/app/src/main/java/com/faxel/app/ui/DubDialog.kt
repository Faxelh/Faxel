package com.faxel.app.ui

import androidx.compose.foundation.layout.Arrangement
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
        title = { Text("Doublage en français") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (VideoDubber.active) {
                    Text("Le doublage est actif : la voix d'origine est coupée.", color = accent, fontSize = 13.sp)
                    OutlinedButton(onClick = { VideoDubber.stop() }) { Text("Arrêter le doublage") }
                }
                if (usable == null) {
                    if (canTranscribe) {
                        Text(
                            "Aucun fichier de sous-titres pour cette vidéo. Cinevo peut écouter la voix et l'écrire " +
                                "lui-même sur ce téléphone, puis la doubler. Comptez quelques minutes pour un film.",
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
                                        error = "La transcription n'a rien donné sur cette vidéo."
                                    } else {
                                        madeSubtitle = SubtitleFile(made, sourceLanguage, "Transcription", false)
                                        VideoState.attachTranslatedSubtitle(made)
                                    }
                                }
                            },
                        ) { Text("Écrire les sous-titres depuis la voix") }
                    } else {
                        Text(
                            "Aucun fichier de sous-titres trouvé, et ce téléphone n'a pas de reconnaissance vocale hors ligne. " +
                                "Ajoutez un fichier .srt (même nom que la vidéo), puis relancez le doublage.",
                            fontSize = 13.sp, color = Color(0xFFFFB84D),
                        )
                    }
                }
                if (usable != null) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("Langue de la vidéo", fontSize = 13.sp)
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
                Text(
                    "À savoir\n" +
                        "• La voix de synthèse n'imite pas les acteurs : ce n'est pas un vrai doublage de film comme sur Netflix, qui demande un service en ligne.\n" +
                        "• Le modèle de traduction (quelques dizaines de Mo) est téléchargé une seule fois, au premier usage.\n" +
                        "• La qualité dépend des sous-titres : une vidéo avec de la musique ou du bruit, ou des sous-titres approximatifs, donnera un doublage moins juste.",
                    fontSize = 12.sp, color = Color.White.copy(alpha = 0.7f),
                )
                if (working) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        CircularProgressIndicator(modifier = Modifier.size(22.dp), color = accent, strokeWidth = 2.dp)
                        Text(
                            if (transcribing > 0f) "Écoute de la vidéo : ${(transcribing * 100).toInt()} %"
                            else "Traduction en français…",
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
                            error = "Aucune ligne exploitable dans ces sous-titres."
                        }
                    }.onFailure { failure ->
                        error = failure.localizedMessage ?: "Le doublage a échoué."
                    }
                }
            }) { Text(if (working) "Patientez…" else "Doubler en français") }
        },
        dismissButton = { TextButton(enabled = !working, onClick = onClose) { Text("Fermer") } },
    )
}
