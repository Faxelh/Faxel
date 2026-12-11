package com.faxel.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.Build
import androidx.compose.material.icons.rounded.AutoFixHigh
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.VideoLibrary
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.io.File
import com.faxel.app.R
import com.faxel.app.data.Prefs
import com.faxel.app.data.Entry
import com.faxel.app.engine.Engine
import coil.compose.AsyncImage

@Composable
fun HomeScreen(onNavigate: (Tab) -> Unit, onSearch: () -> Unit, onCompression: () -> Unit, onConvert: (Entry) -> Unit) {
    var toolsExpanded by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf(false) }
    var chooseVideo by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf(false) }
    var conversionSearch by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf("") }
    // Le regroupement des dossiers était recalculé à chaque frappe dans la
    // recherche (et à chaque recomposition). Garder l'index tant que la
    // bibliothèque ne change pas rend le sélecteur fluide avec de gros médias.
    val videos = androidx.compose.runtime.remember(Engine.entries) { Engine.entries.filter { it.isVideo && it.exists } }
    val folders = androidx.compose.runtime.remember(videos) {
        videos.groupBy { File(it.path).parentFile?.absolutePath.orEmpty() }
            .toSortedMap().map { (path, entries) ->
                val folder = File(path)
                Triple(path, folder.name.ifBlank { "Racine" }, entries)
            }
    }
    // Vidéos lourdes : on propose de les alléger depuis l'accueil.
    val heavyVideos = androidx.compose.runtime.remember(videos) { videos.filter { (it.filesize ?: 0.0) > 150_000_000.0 } }
    val searchIndex = androidx.compose.runtime.remember(videos) {
        videos.associate { it.path to "${it.title} ${it.path}".lowercase() }
    }
    val query = conversionSearch.trim().lowercase()
    val conversionGroups = androidx.compose.runtime.remember(folders, searchIndex, query) {
        if (query.isBlank()) folders else folders.mapNotNull { (path, name, entries) ->
            val folderTerm = name.lowercase().contains(query)
            val matching = entries.filter { folderTerm || searchIndex[it.path]?.contains(query) == true }
            if (matching.isEmpty()) null else Triple(path, name, matching)
        }
    }
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item {
            Row(Modifier.fillMaxWidth().padding(top = 12.dp, bottom = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Box {
                    IconButton(onClick = { toolsExpanded = true }, modifier = Modifier.size(44.dp).clip(CircleShape).background(Surface2)) {
                        Icon(Icons.Rounded.Build, "Outils audio et vidéo", tint = accent, modifier = Modifier.size(23.dp))
                    }
                    DropdownMenu(expanded = toolsExpanded, onDismissRequest = { toolsExpanded = false }) {
                        DropdownMenuItem(
                            text = { Text("Convertir une vidéo en audio") },
                            onClick = { toolsExpanded = false; conversionSearch = ""; chooseVideo = true },
                        )
                        DropdownMenuItem(
                            text = { Text("Compresser une vidéo") },
                            onClick = { toolsExpanded = false; onCompression() },
                        )
                    }
                }
                Spacer(Modifier.size(8.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        SimpleDateFormat("EEEE d MMMM", Locale.getDefault()).format(Date()).uppercase(Locale.getDefault()),
                        color = Muted, fontSize = 16.sp, fontWeight = FontWeight.Bold,
                    )
                    val hour = java.util.Calendar.getInstance().get(java.util.Calendar.HOUR_OF_DAY)
                    val greetingRes = when {
                        hour < 5 || hour >= 18 -> R.string.home_greeting_evening
                        hour >= 12 -> R.string.home_greeting_afternoon
                        else -> R.string.home_greeting_morning
                    }
                    val greeting = stringResource(greetingRes)
                    val displayName = Prefs.profileName.value.trim().ifBlank { "Faxel" }
                    // Taille réglable (Réglages), et jamais de mot coupé : le titre se réduit
                    // tout seul quand le prénom est long ou l'écran étroit.
                    val size = Prefs.homeTitleSize.value
                    val fitted = if (displayName.length > 12) size * 0.8f else size
                    Text(
                        "$greeting $displayName",
                        color = androidx.compose.ui.graphics.Color.White,
                        fontSize = fitted.sp,
                        lineHeight = (fitted * 1.15f).sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                IconButton(onClick = onSearch, modifier = Modifier.size(58.dp).clip(CircleShape).background(Surface2)) {
                    Icon(Icons.Rounded.Search, stringResource(R.string.search_title), tint = androidx.compose.ui.graphics.Color.White, modifier = Modifier.size(28.dp))
                }
                Spacer(Modifier.size(10.dp))
                Box(Modifier.size(66.dp).clip(CircleShape).background(Surface2).clickable { onNavigate(Tab.Settings) }, contentAlignment = Alignment.Center) {
                    if (Prefs.profilePhoto.value.isNotBlank()) AsyncImage(Prefs.profilePhoto.value, null, contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize().clip(CircleShape))
                    else Icon(Icons.Rounded.Person, null, tint = Muted, modifier = Modifier.size(38.dp))
                }
            }
        }
        item { HomeAction(Icons.Rounded.Download, stringResource(R.string.tab_download)) { onNavigate(Tab.Download) } }
        item { HomeAction(Icons.Rounded.VideoLibrary, stringResource(R.string.tab_library)) { onNavigate(Tab.Library) } }
        item { HomeAction(Icons.Rounded.Language, stringResource(R.string.tab_browser)) { onNavigate(Tab.Browser) } }
        item { HomeAction(Icons.Rounded.Settings, stringResource(R.string.tab_settings)) { onNavigate(Tab.Settings) } }
        item { HomeAction(Icons.Rounded.AutoFixHigh, stringResource(R.string.home_compress), onCompression) }
        if (heavyVideos.isNotEmpty()) {
            item {
                HomeAction(Icons.Rounded.Storage, "Libérer de l'espace", onCompression)
            }
        }
    }
    if (chooseVideo) {
        AlertDialog(
            onDismissRequest = { chooseVideo = false },
            title = { Text("Choisir une vidéo") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = conversionSearch,
                        onValueChange = { conversionSearch = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text("Rechercher une vidéo ou un dossier") },
                        leadingIcon = { Icon(Icons.Rounded.Search, null) },
                    )
                    if (videos.isEmpty()) {
                        Text("Aucune vidéo disponible dans la bibliothèque.")
                    } else if (conversionGroups.isEmpty()) {
                        Text("Aucun résultat.", color = Muted)
                    } else {
                        LazyColumn(Modifier.heightIn(max = 360.dp)) {
                            conversionGroups.forEach { (folderPath, folderName, entries) ->
                                val folder = File(folderPath)
                                val parent = folder.parentFile?.name.orEmpty()
                                item(key = "folder:$folderPath") {
                                    Column(Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 2.dp)) {
                                        Text("📁 $folderName", color = accent, fontWeight = FontWeight.Bold)
                                        if (parent.isNotBlank()) Text("$parent › ${folder.name}", color = Muted, fontSize = 11.sp)
                                        Text("${entries.size} vidéo(s)", color = Muted, fontSize = 11.sp)
                                    }
                                }
                                items(entries, key = { it.key }) { entry ->
                                    Row(
                                        Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).clickable {
                                            chooseVideo = false
                                            conversionSearch = ""
                                            onConvert(entry)
                                        }.padding(vertical = 13.dp, horizontal = 8.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Icon(Icons.Rounded.VideoLibrary, null, tint = accent, modifier = Modifier.padding(end = 10.dp))
                                        Column(Modifier.weight(1f)) {
                                            Text(entry.title, color = androidx.compose.ui.graphics.Color.White, fontWeight = FontWeight.SemiBold, maxLines = 2)
                                            Text(File(entry.path).name, color = Muted, fontSize = 12.sp, maxLines = 1)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { chooseVideo = false }) { Text("Fermer") } },
        )
    }
}

@Composable
private fun HomeAction(icon: ImageVector, title: String, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 18.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, tint = accent, modifier = Modifier.size(28.dp))
        Spacer(Modifier.size(16.dp))
        Text(title, color = androidx.compose.ui.graphics.Color.White, fontSize = 17.sp,
             fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
    }
}
