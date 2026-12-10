package com.faxel.app.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.RectF
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.opengl.GLES20
import androidx.activity.compose.BackHandler
import androidx.annotation.OptIn
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoFixHigh
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.TouchApp
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.GlProgram
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BaseGlShaderProgram
import androidx.media3.effect.GlEffect
import androidx.media3.effect.GlShaderProgram
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import com.faxel.app.R
import com.faxel.app.engine.Engine
import com.faxel.app.engine.Storage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// MARK: Effet GPU : effacer, flou ou pixels dans des zones

private const val MAX_ZONES = 6
private const val MAX_USER_ZONES = 8

private const val VERTEX_SHADER = """
attribute vec4 aFramePosition;
varying vec2 vTexSamplingCoord;
void main() {
  gl_Position = aFramePosition;
  vTexSamplingCoord = vec2(aFramePosition.x * 0.5 + 0.5, aFramePosition.y * 0.5 + 0.5);
}
"""

// Même calcul que WatermarkInpaint (Kotlin) : l'aperçu et l'export donnent le même résultat.
private const val FRAGMENT_SHADER = """
precision highp float;
uniform sampler2D uTexSampler;
uniform vec2 uTexel;
uniform vec2 uSize;
uniform float uRadius;
uniform float uMode;
uniform float uCount;
uniform float uFeather;
uniform float uK;
uniform float uGrow;
uniform vec4 uZone0;
uniform vec4 uZone1;
uniform vec4 uZone2;
uniform vec4 uZone3;
uniform vec4 uZone4;
uniform vec4 uZone5;
varying vec2 vTexSamplingCoord;

bool inBox(vec4 z, vec2 p) {
  return p.x >= z.x && p.x < z.z && p.y >= z.y && p.y < z.w;
}

vec3 fetch(vec2 px) {
  vec2 c = clamp(px, vec2(0.0), uSize - vec2(1.0));
  return texture2D(uTexSampler, (c + 0.5) * uTexel).rgb * 255.0;
}

vec3 blockMean(vec2 o) {
  vec3 s = vec3(0.0);
  for (int j = 0; j < 3; j++) {
    for (int i = 0; i < 3; i++) {
      s += fetch(o + vec2(float(i), float(j)));
    }
  }
  return s / 9.0;
}

float grain(vec4 b) {
  float off = 4.0;
  float w2 = (b.z - b.x) + 2.0 * off;
  float h2 = (b.w - b.y) + 2.0 * off;
  float per = 2.0 * (w2 + h2);
  float acc = 0.0;
  for (int i = 0; i < 32; i++) {
    float d = (float(i) + 0.5) / 32.0 * per;
    vec2 pt;
    if (d < w2) {
      pt = vec2(b.x - off + d, b.y - off);
    } else if (d < w2 + h2) {
      pt = vec2(b.z + off - 1.0, b.y - off + (d - w2));
    } else if (d < 2.0 * w2 + h2) {
      pt = vec2(b.z + off - 1.0 - (d - w2 - h2), b.w + off - 1.0);
    } else {
      pt = vec2(b.x - off, b.w + off - 1.0 - (d - 2.0 * w2 - h2));
    }
    pt = floor(pt);
    vec3 c = fetch(pt);
    vec3 m = (fetch(pt + vec2(-1.0, 0.0)) + fetch(pt + vec2(1.0, 0.0))
      + fetch(pt + vec2(0.0, -1.0)) + fetch(pt + vec2(0.0, 1.0))) / 4.0;
    vec3 e = c - m;
    acc += dot(e, e) / 3.0;
  }
  return sqrt(acc / 32.0);
}

vec3 eraseAt(vec2 pix, vec4 b) {
  float bw = b.z - b.x;
  float bh = b.w - b.y;
  vec2 rel = pix - b.xy;
  float u = (rel.x + 0.5) / bw;
  float v = (rel.y + 0.5) / bh;
  vec3 L = vec3(0.0);
  vec3 R = vec3(0.0);
  vec3 T = vec3(0.0);
  vec3 B = vec3(0.0);
  for (int j = -2; j <= 2; j++) {
    float yy = b.y + clamp(rel.y + float(j), 0.0, bh - 1.0);
    float xx = b.x + clamp(rel.x + float(j), 0.0, bw - 1.0);
    for (int i = 1; i <= 3; i++) {
      float fi = float(i);
      L += fetch(vec2(b.x - fi, yy));
      R += fetch(vec2(b.z - 1.0 + fi, yy));
      T += fetch(vec2(xx, b.y - fi));
      B += fetch(vec2(xx, b.w - 1.0 + fi));
    }
  }
  L /= 15.0;
  R /= 15.0;
  T /= 15.0;
  B /= 15.0;
  vec3 cLT = blockMean(vec2(b.x - 3.0, b.y - 3.0));
  vec3 cRT = blockMean(vec2(b.z, b.y - 3.0));
  vec3 cLB = blockMean(vec2(b.x - 3.0, b.w));
  vec3 cRB = blockMean(vec2(b.z, b.w));
  vec3 bil = (1.0 - u) * (1.0 - v) * cLT + u * (1.0 - v) * cRT + (1.0 - u) * v * cLB + u * v * cRB;
  vec3 C = (1.0 - u) * L + u * R + (1.0 - v) * T + v * B - bil;

  float tau = clamp(uK * 1.4 * grain(b), 12.0, 90.0);
  vec3 here = fetch(pix);
  bool logo = false;
  for (int dy = -4; dy <= 4; dy++) {
    for (int dx = -4; dx <= 4; dx++) {
      if (float(dx * dx + dy * dy) <= uGrow * uGrow + 1.0) {
        vec3 d = abs(fetch(pix + vec2(float(dx), float(dy))) - C);
        if (max(d.x, max(d.y, d.z)) > tau) {
          logo = true;
        }
      }
    }
  }
  if (!logo) {
    return here;
  }
  vec3 num = vec3(0.0);
  float den = 0.0;
  for (int dy = -6; dy <= 6; dy++) {
    for (int dx = -6; dx <= 6; dx++) {
      float d2 = float(dx * dx + dy * dy);
      if (d2 <= 36.0) {
        vec3 q = fetch(pix + vec2(float(dx), float(dy)));
        vec3 d = abs(q - C);
        if (max(d.x, max(d.y, d.z)) <= tau) {
          float wgt = exp(-d2 / 18.0);
          num += wgt * q;
          den += wgt;
        }
      }
    }
  }
  return clamp((num + 0.02 * C) / (den + 0.02), 0.0, 255.0);
}

vec4 blurAt(vec2 p) {
  vec4 sum = vec4(0.0);
  for (int i = -4; i <= 4; i++) {
    for (int j = -4; j <= 4; j++) {
      vec2 o = vec2(float(i), float(j)) * uTexel * uRadius * 0.5;
      sum += texture2D(uTexSampler, p + o);
    }
  }
  return sum / 81.0;
}

vec4 pixelAt(vec2 p) {
  vec2 cell = uTexel * max(1.0, uRadius * 1.5);
  vec2 q = (floor(p / cell) + 0.5) * cell;
  return texture2D(uTexSampler, q);
}

void main() {
  vec2 p = vTexSamplingCoord;
  vec4 color = texture2D(uTexSampler, p);
  vec2 pix = floor(p * uSize);
  vec4 b = vec4(0.0);
  bool has = false;
  if (uCount > 0.5 && inBox(uZone0, pix)) {
    b = uZone0;
    has = true;
  } else if (uCount > 1.5 && inBox(uZone1, pix)) {
    b = uZone1;
    has = true;
  } else if (uCount > 2.5 && inBox(uZone2, pix)) {
    b = uZone2;
    has = true;
  } else if (uCount > 3.5 && inBox(uZone3, pix)) {
    b = uZone3;
    has = true;
  } else if (uCount > 4.5 && inBox(uZone4, pix)) {
    b = uZone4;
    has = true;
  } else if (uCount > 5.5 && inBox(uZone5, pix)) {
    b = uZone5;
    has = true;
  }
  if (has) {
    if (uMode > 1.5) {
      color = vec4(eraseAt(pix, b) / 255.0, color.a);
    } else {
      float d = min(min(pix.x - b.x, b.z - 1.0 - pix.x), min(pix.y - b.y, b.w - 1.0 - pix.y));
      vec4 effect = uMode > 0.5 ? pixelAt(p) : blurAt(p);
      color = mix(color, effect, clamp((d + 1.0) / uFeather, 0.0, 1.0));
    }
  }
  gl_FragColor = color;
}
"""

/** Zones avec leur durée ; mode : voir WmMode. */
@UnstableApi
class WatermarkEffect(private val zones: List<WmZone>, private val mode: Int, private val strength: Float) : GlEffect {
    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram =
        WatermarkProgram(zones, mode, strength, useHdr)
}

@UnstableApi
private class WatermarkProgram(
    private val zones: List<WmZone>,
    private val mode: Int,
    private val strength: Float,
    useHdr: Boolean,
) : BaseGlShaderProgram(useHdr, 1) {
    private val program = GlProgram(VERTEX_SHADER, FRAGMENT_SHADER)
    private var width = 1
    private var height = 1
    // Zone et boîte en pixels de la texture (origine en bas à gauche).
    private var boxes: List<Pair<WmZone, FloatArray>> = emptyList()

    init {
        program.setBufferAttribute("aFramePosition", GlUtil.getNormalizedCoordinateBounds(), GlUtil.HOMOGENEOUS_COORDINATE_VECTOR_SIZE)
    }

    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        width = inputWidth
        height = inputHeight
        boxes = zones.mapNotNull { zone ->
            val box = wmPixelBox(zone.rect, inputWidth, inputHeight) ?: return@mapNotNull null
            zone to floatArrayOf(box[0].toFloat(), (inputHeight - box[3]).toFloat(), box[2].toFloat(), (inputHeight - box[1]).toFloat())
        }
        return Size(inputWidth, inputHeight)
    }

    override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
        val timeMs = presentationTimeUs / 1000
        val active = boxes.filter { it.first.isActive(timeMs) }.take(MAX_ZONES)
        val s = strength.coerceIn(0f, 1f)
        program.use()
        program.setSamplerTexIdUniform("uTexSampler", inputTexId, 0)
        program.setFloatsUniform("uTexel", floatArrayOf(1f / width, 1f / height))
        program.setFloatsUniform("uSize", floatArrayOf(width.toFloat(), height.toFloat()))
        val scale = max(width, height) / 720f
        program.setFloatUniform("uRadius", (4f + s * 16f) * scale)
        program.setFloatUniform("uMode", mode.toFloat())
        program.setFloatUniform("uCount", active.size.toFloat())
        program.setFloatUniform("uK", 4f - 1.5f * s)
        program.setFloatUniform("uGrow", (2 + (2 * s).roundToInt()).toFloat())
        val feather = active.minOfOrNull { wmFeather((it.second[2] - it.second[0]).toInt(), (it.second[3] - it.second[1]).toInt(), width, height) } ?: 2f
        program.setFloatUniform("uFeather", feather)
        for (i in 0 until MAX_ZONES) {
            program.setFloatsUniform("uZone$i", active.getOrNull(i)?.second ?: floatArrayOf(-1f, -1f, -1f, -1f))
        }
        program.bindAttributesAndUniforms()
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    }

    override fun release() {
        super.release()
        program.delete()
    }
}

// MARK: Zones types par plateforme

/** Endroits où chaque plateforme pose son logo ou son pseudo : un point de départ, les zones restent modifiables. */
private class WmPreset(val name: String, val rects: List<RectF>)

@Composable
private fun platformPresets(): List<WmPreset> = listOf(
    WmPreset("TikTok", listOf(RectF(0.03f, 0.04f, 0.45f, 0.15f), RectF(0.55f, 0.83f, 0.97f, 0.94f))),
    WmPreset("Instagram", listOf(RectF(0.02f, 0.03f, 0.48f, 0.11f), RectF(0.02f, 0.80f, 0.54f, 0.88f))),
    WmPreset("Facebook", listOf(RectF(0.60f, 0.02f, 0.98f, 0.11f), RectF(0.02f, 0.86f, 0.50f, 0.95f))),
    WmPreset("YouTube Shorts", listOf(RectF(0.02f, 0.80f, 0.54f, 0.88f))),
    WmPreset("Snapchat", listOf(RectF(0.72f, 0.03f, 0.98f, 0.15f))),
    WmPreset("CapCut", listOf(RectF(0.28f, 0.86f, 0.72f, 0.96f))),
    WmPreset("Kwai / Likee", listOf(RectF(0.58f, 0.84f, 0.98f, 0.95f), RectF(0.03f, 0.03f, 0.37f, 0.13f))),
    WmPreset("Triller / Zoomerang", listOf(RectF(0.60f, 0.03f, 0.97f, 0.13f))),
    WmPreset("Pinterest", listOf(RectF(0.02f, 0.02f, 0.38f, 0.11f))),
    WmPreset(stringResource(R.string.wm_tv), listOf(RectF(0.72f, 0.04f, 0.98f, 0.16f), RectF(0f, 0.80f, 1f, 1f))),
    WmPreset(stringResource(R.string.wm_stock), listOf(RectF(0.18f, 0.40f, 0.82f, 0.60f))),
)

@Composable
private fun positionPresets(): List<WmPreset> = listOf(
    WmPreset(stringResource(R.string.wm_top_left), listOf(RectF(0.02f, 0.03f, 0.32f, 0.15f))),
    WmPreset(stringResource(R.string.wm_top_right), listOf(RectF(0.68f, 0.03f, 0.98f, 0.15f))),
    WmPreset(stringResource(R.string.wm_bottom_left), listOf(RectF(0.02f, 0.85f, 0.32f, 0.97f))),
    WmPreset(stringResource(R.string.wm_bottom_right), listOf(RectF(0.68f, 0.85f, 0.98f, 0.97f))),
    WmPreset(stringResource(R.string.wm_band_top), listOf(RectF(0f, 0f, 1f, 0.14f))),
    WmPreset(stringResource(R.string.wm_band_bottom), listOf(RectF(0f, 0.86f, 1f, 1f))),
    WmPreset(stringResource(R.string.wm_center), listOf(RectF(0.2f, 0.42f, 0.8f, 0.58f))),
    WmPreset(
        stringResource(R.string.wm_four_corners),
        listOf(
            RectF(0.02f, 0.03f, 0.32f, 0.14f), RectF(0.68f, 0.03f, 0.98f, 0.14f),
            RectF(0.02f, 0.86f, 0.32f, 0.97f), RectF(0.68f, 0.86f, 0.98f, 0.97f),
        ),
    ),
)

// MARK: Export

/** « Ma vidéo (sans filigrane).mp4 » à côté de l'original. */
private fun targetFile(source: File, suffix: String): File {
    val folder = source.parentFile ?: source.absoluteFile.parentFile
    val base = source.nameWithoutExtension + " ($suffix)"
    var candidate = File(folder, "$base.mp4")
    var n = 2
    while (candidate.exists()) {
        candidate = File(folder, "$base $n.mp4")
        n++
    }
    return candidate
}

// MARK: Écran

private fun cornerPoint(rect: RectF, index: Int, w: Float, h: Float): Offset = when (index) {
    0 -> Offset(rect.left * w, rect.top * h)
    1 -> Offset(rect.right * w, rect.top * h)
    2 -> Offset(rect.left * w, rect.bottom * h)
    else -> Offset(rect.right * w, rect.bottom * h)
}

private fun contains(rect: RectF, nx: Float, ny: Float) = nx >= rect.left && nx <= rect.right && ny >= rect.top && ny <= rect.bottom

@OptIn(UnstableApi::class)
@Composable
fun WatermarkScreen(file: File, onClose: () -> Unit) {
    val context = LocalContext.current
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    var frame by remember { mutableStateOf<Bitmap?>(null) }
    var frameMs by remember { mutableStateOf(0L) }
    var preview by remember { mutableStateOf<Bitmap?>(null) }
    var showOriginal by remember { mutableStateOf(false) }
    var duration by remember { mutableStateOf(0L) }
    var time by remember { mutableFloatStateOf(0f) }
    var zones by remember { mutableStateOf<List<WmZone>>(emptyList()) }
    var selectedId by remember { mutableStateOf<Long?>(null) }
    var drawing by remember { mutableStateOf<RectF?>(null) }
    var mode by remember { mutableStateOf(WmMode.ERASE) }
    var strength by remember { mutableFloatStateOf(0.5f) }
    var sensitivity by remember { mutableFloatStateOf(1f) }
    var detecting by remember { mutableStateOf(false) }
    var pickMode by remember { mutableStateOf(false) }
    var picking by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    var transformer by remember { mutableStateOf<Transformer?>(null) }
    var progress by remember { mutableFloatStateOf(0f) }
    var result by remember { mutableStateOf<File?>(null) }
    var failed by remember { mutableStateOf<String?>(null) }
    val suffix = stringResource(R.string.wm_suffix)

    BackHandler {
        transformer?.cancel()
        onClose()
    }

    fun addZones(new: List<WmZone>) {
        val room = MAX_USER_ZONES - zones.size
        if (room <= 0) {
            note = context.getString(R.string.wm_max)
            return
        }
        val added = new.take(room)
        zones = zones + added
        selectedId = added.lastOrNull()?.id
    }

    fun update(id: Long, change: (WmZone) -> WmZone) {
        zones = zones.map { if (it.id == id) change(it) else it }
    }

    LaunchedEffect(file) {
        duration = withContext(Dispatchers.IO) {
            runCatching {
                MediaMetadataRetriever().run {
                    setDataSource(file.absolutePath)
                    val d = extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                    release()
                    d
                }
            }.getOrDefault(0L)
        }
        time = minOf(1000f, duration.toFloat())
    }

    // Image de la vidéo au moment choisi (pour voir où est le logo), réduite à 1280 px au plus.
    LaunchedEffect(file, time) {
        delay(150)
        val at = time.toLong()
        val bitmap = withContext(Dispatchers.IO) {
            runCatching {
                MediaMetadataRetriever().run {
                    setDataSource(file.absolutePath)
                    val b = getFrameAtTime(at * 1000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                    release()
                    b?.let {
                        val longest = max(it.width, it.height)
                        if (longest > 1280) {
                            val ratio = 1280f / longest
                            Bitmap.createScaledBitmap(it, (it.width * ratio).toInt().coerceAtLeast(1), (it.height * ratio).toInt().coerceAtLeast(1), true)
                        } else it
                    }
                }
            }.getOrNull()
        }
        if (bitmap != null) {
            frame = bitmap
            frameMs = at
        }
    }

    // Aperçu du résultat (même traitement que l'export).
    LaunchedEffect(frame, zones, mode, strength, frameMs) {
        val source = frame
        if (source == null || zones.none { it.isActive(frameMs) }) {
            preview = null
            return@LaunchedEffect
        }
        delay(120)
        preview = withContext(Dispatchers.Default) {
            runCatching { WatermarkPreview.render(source, zones, frameMs, mode, strength) }.getOrNull()
        }
    }

    // Progression de l'export.
    LaunchedEffect(transformer) {
        val running = transformer ?: return@LaunchedEffect
        val holder = ProgressHolder()
        while (transformer === running) {
            if (running.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) progress = holder.progress / 100f
            delay(300)
        }
    }

    DisposableEffect(Unit) {
        onDispose { transformer?.cancel() }
    }

    fun runDetection() {
        if (detecting || duration <= 0) return
        detecting = true
        note = null
        val level = sensitivity
        scope.launch {
            val detection = withContext(Dispatchers.IO) {
                runCatching { WatermarkDetector.detect(file, duration, level) }.getOrNull()
            }
            detecting = false
            if (detection == null || detection.zones.isEmpty()) {
                note = context.getString(if (detection?.tooStatic == true) R.string.wm_note_static else R.string.wm_note_none)
                return@launch
            }
            val room = max(0, MAX_USER_ZONES - zones.size)
            val added = detection.zones.take(room)
            zones = zones + added
            selectedId = added.firstOrNull()?.id
            note = context.getString(R.string.wm_note_found, added.size)
            added.firstOrNull()?.startMs?.let { time = min(duration.toFloat(), it + 200f) }
        }
    }

    fun pickLogo(nx: Float, ny: Float) {
        if (picking || duration <= 0) return
        picking = true
        note = null
        val at = frameMs
        scope.launch {
            val found = withContext(Dispatchers.IO) {
                runCatching { WatermarkDetector.select(file, duration, at, nx, ny) }.getOrNull()
            }
            picking = false
            pickMode = false
            if (found != null) {
                addZones(listOf(WmZone(rect = found)))
                note = context.getString(R.string.wm_note_picked)
            } else {
                val w = 0.28f
                val h = 0.07f
                val left = (nx - w / 2).coerceIn(0f, 1f - w)
                val top = (ny - h / 2).coerceIn(0f, 1f - h)
                addZones(listOf(WmZone(rect = RectF(left, top, left + w, top + h))))
                note = context.getString(R.string.wm_note_picked_none)
            }
        }
    }

    fun export() {
        val target = targetFile(file, suffix)
        failed = null
        result = null
        progress = 0f
        val effect = WatermarkEffect(zones, mode, strength)
        val edited = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(file)))
            .setEffects(Effects(listOf(), listOf(effect)))
            .build()
        val created = Transformer.Builder(context)
            .setVideoMimeType(MimeTypes.VIDEO_H264)
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    transformer = null
                    result = target
                    if (Storage.isPublic) Storage.scan(context, target.absolutePath)
                    Engine.rescan()
                }

                override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) {
                    transformer = null
                    target.delete()
                    failed = exportException.message ?: exportException.errorCodeName
                }
            })
            .build()
        transformer = created
        runCatching { created.start(edited, target.absolutePath) }.onFailure {
            transformer = null
            failed = it.message ?: "?"
        }
    }

    val selected = zones.firstOrNull { it.id == selectedId }

    Box(Modifier.fillMaxSize().background(Color(0xFF0B0B0F)).blockTouches()) {
        Column(
            Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding().verticalScroll(rememberScrollState()),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Row(Modifier.fillMaxWidth().padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = { transformer?.cancel(); onClose() }) { Icon(Icons.Rounded.Close, null, tint = Color.White) }
                Text(stringResource(R.string.wm_title), color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            }
            Column(Modifier.widthIn(max = 760.dp).fillMaxWidth().padding(horizontal = 16.dp)) {
                Text(stringResource(R.string.wm_hint), color = Muted, fontSize = 13.sp)
                Spacer(Modifier.height(12.dp))

                val shown = if (showOriginal) frame else (preview ?: frame)
                val ratio = shown?.let { it.width.toFloat() / it.height.coerceAtLeast(1) } ?: (16f / 9f)
                BoxWithConstraints(
                    Modifier.fillMaxWidth().aspectRatio(ratio.coerceIn(0.4f, 3f)).clip(RoundedCornerShape(12.dp)).background(Color.Black),
                ) {
                    val w = constraints.maxWidth.toFloat()
                    val h = constraints.maxHeight.toFloat()
                    val slop = 28f * density.density
                    if (shown != null) {
                        Image(shown.asImageBitmap(), null, contentScale = ContentScale.FillBounds, modifier = Modifier.fillMaxSize())
                    } else {
                        CircularProgressIndicator(Modifier.align(Alignment.Center))
                    }
                    Box(
                        Modifier.fillMaxSize()
                            .pointerInput(w, h) {
                                detectTapGestures { offset ->
                                    val nx = offset.x / w
                                    val ny = offset.y / h
                                    if (pickMode) pickLogo(nx, ny)
                                    else selectedId = zones.lastOrNull { contains(it.rect, nx, ny) }?.id
                                }
                            }
                            .pointerInput(w, h) {
                                // 0 = dessin d'une nouvelle zone, 1 = déplacement, 2 = redimensionnement
                                var kind = 0
                                var movingId = -1L
                                var origin = RectF()
                                var start = Offset.Zero
                                var end = Offset.Zero
                                var anchor = Offset.Zero
                                detectDragGestures(
                                    onDragStart = { pos ->
                                        start = pos
                                        end = pos
                                        val current = zones.firstOrNull { it.id == selectedId }
                                        val corner = current?.let { zone ->
                                            (0..3).minByOrNull { (cornerPoint(zone.rect, it, w, h) - pos).getDistance() }
                                                ?.takeIf { (cornerPoint(zone.rect, it, w, h) - pos).getDistance() < slop }
                                        }
                                        if (current != null && corner != null) {
                                            kind = 2
                                            movingId = current.id
                                            anchor = cornerPoint(current.rect, 3 - corner, w, h)
                                        } else {
                                            val hit = zones.lastOrNull { contains(it.rect, pos.x / w, pos.y / h) }
                                            if (hit != null) {
                                                kind = 1
                                                movingId = hit.id
                                                origin = RectF(hit.rect)
                                                selectedId = hit.id
                                            } else {
                                                kind = 0
                                            }
                                        }
                                    },
                                    onDragEnd = {
                                        when (kind) {
                                            0 -> {
                                                val rect = normalize(start, end, w, h)
                                                drawing = null
                                                if (rect.width() > 0.02f && rect.height() > 0.02f) addZones(listOf(WmZone(rect = rect)))
                                            }
                                            else -> Unit
                                        }
                                    },
                                    onDragCancel = { drawing = null },
                                ) { change, amount ->
                                    change.consume()
                                    end += amount
                                    when (kind) {
                                        0 -> drawing = normalize(start, end, w, h)
                                        1 -> {
                                            val dx = (end.x - start.x) / w
                                            val dy = (end.y - start.y) / h
                                            val bw = origin.width()
                                            val bh = origin.height()
                                            val left = (origin.left + dx).coerceIn(0f, 1f - bw)
                                            val top = (origin.top + dy).coerceIn(0f, 1f - bh)
                                            update(movingId) { it.copy(rect = RectF(left, top, left + bw, top + bh)) }
                                        }
                                        else -> {
                                            val rect = normalize(anchor, end, w, h)
                                            if (rect.width() > 0.02f && rect.height() > 0.02f) update(movingId) { it.copy(rect = rect) }
                                        }
                                    }
                                }
                            },
                    )
                    zones.forEach { zone ->
                        ZoneBox(zone.rect, w, h, density.density, if (zone.id == selectedId) accent else Color.White, zone.id == selectedId)
                    }
                    drawing?.let { ZoneBox(it, w, h, density.density, Color.Yellow, false) }
                    if (zones.isNotEmpty()) {
                        Text(
                            stringResource(R.string.wm_compare),
                            color = Color.White,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.align(Alignment.BottomEnd).padding(8.dp)
                                .clip(RoundedCornerShape(20.dp)).background(Color.Black.copy(alpha = 0.55f))
                                .pointerInput(Unit) {
                                    detectTapGestures(onPress = {
                                        showOriginal = true
                                        tryAwaitRelease()
                                        showOriginal = false
                                    })
                                }
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                        )
                    }
                }

                if (duration > 1000) {
                    Slider(time, { time = it }, valueRange = 0f..duration.toFloat())
                    Text(stringResource(R.string.wm_frame_at, formatMs(time.toLong())), color = Muted, fontSize = 12.sp)
                }
                Spacer(Modifier.height(10.dp))

                Button(
                    onClick = { runDetection() },
                    enabled = !detecting && duration > 0,
                    modifier = Modifier.fillMaxWidth().height(46.dp),
                    shape = RoundedCornerShape(14.dp),
                ) {
                    if (detecting) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = Color.White)
                    else Icon(Icons.Rounded.AutoFixHigh, null)
                    Spacer(Modifier.size(6.dp))
                    Text(stringResource(if (detecting) R.string.wm_detecting else R.string.wm_detect), fontWeight = FontWeight.SemiBold)
                }
                Spacer(Modifier.height(6.dp))
                Text(stringResource(R.string.wm_sensitivity), color = Muted, fontSize = 12.sp)
                Slider(sensitivity, { sensitivity = it }, valueRange = 0.6f..1.6f)
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(stringResource(R.string.wm_cautious), color = Muted, fontSize = 11.sp)
                    Text(stringResource(R.string.wm_sensitive), color = Muted, fontSize = 11.sp)
                }
                Spacer(Modifier.height(8.dp))
                Button(
                    onClick = { pickMode = !pickMode },
                    enabled = !picking && duration > 0,
                    modifier = Modifier.fillMaxWidth().height(46.dp),
                    shape = RoundedCornerShape(14.dp),
                ) {
                    if (picking) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = Color.White)
                    else Icon(Icons.Rounded.TouchApp, null)
                    Spacer(Modifier.size(6.dp))
                    Text(
                        stringResource(
                            when {
                                picking -> R.string.wm_picking
                                pickMode -> R.string.wm_pick_active
                                else -> R.string.wm_pick
                            },
                        ),
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                note?.let {
                    Spacer(Modifier.height(8.dp))
                    Text(it, color = Muted, fontSize = 13.sp)
                }
                Spacer(Modifier.height(10.dp))
                val platforms = platformPresets()
                val positions = positionPresets()
                Text(stringResource(R.string.wm_platforms), color = Muted, fontSize = 12.sp)
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    platforms.forEach { preset ->
                        Chip(preset.name, false) { addZones(preset.rects.map { WmZone(rect = RectF(it)) }) }
                    }
                }
                Spacer(Modifier.height(8.dp))
                Text(stringResource(R.string.wm_positions), color = Muted, fontSize = 12.sp)
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    positions.forEach { preset ->
                        Chip(preset.name, false) { addZones(preset.rects.map { WmZone(rect = RectF(it)) }) }
                    }
                    if (zones.isNotEmpty()) {
                        Chip(stringResource(R.string.wm_clear), false) {
                            zones = emptyList()
                            selectedId = null
                            note = null
                        }
                    }
                }
                Spacer(Modifier.height(4.dp))

                if (selected != null) {
                    Spacer(Modifier.height(12.dp))
                    val number = zones.indexOfFirst { it.id == selected.id } + 1
                    val whole = selected.startMs == null && selected.endMs == null
                    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Color.White.copy(alpha = 0.08f)).padding(12.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(stringResource(R.string.wm_zone_title, number), color = Color.White, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                            IconButton(onClick = {
                                val copy = selected.copy(
                                    id = System.nanoTime(),
                                    rect = RectF(
                                        min(selected.rect.left + 0.04f, 0.9f), min(selected.rect.top + 0.04f, 0.9f),
                                        min(selected.rect.left + 0.04f, 0.9f) + selected.rect.width(), min(selected.rect.top + 0.04f, 0.9f) + selected.rect.height(),
                                    ).also { r ->
                                        if (r.right > 1f) r.offset(1f - r.right, 0f)
                                        if (r.bottom > 1f) r.offset(0f, 1f - r.bottom)
                                    },
                                )
                                addZones(listOf(copy))
                            }) { Icon(Icons.Rounded.ContentCopy, stringResource(R.string.wm_duplicate), tint = Color.White) }
                            IconButton(onClick = {
                                zones = zones.filter { it.id != selected.id }
                                selectedId = null
                            }) { Icon(Icons.Rounded.Delete, null, tint = Color(0xFFFF453A)) }
                        }
                        if (duration > 1000) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(stringResource(R.string.wm_whole), color = Color.White, modifier = Modifier.weight(1f))
                                Switch(checked = whole, onCheckedChange = { on ->
                                    update(selected.id) {
                                        if (on) it.copy(startMs = null, endMs = null)
                                        else {
                                            val s = min(time.toLong(), duration - 500).coerceAtLeast(0L)
                                            it.copy(startMs = s, endMs = min(duration, s + max(1000L, duration / 4)))
                                        }
                                    }
                                })
                            }
                            if (!whole) {
                                val total = duration.toFloat()
                                Text(stringResource(R.string.wm_start, formatMs(selected.startMs ?: 0L)), color = Muted, fontSize = 12.sp)
                                Slider(
                                    (selected.startMs ?: 0L).toFloat(),
                                    { v -> update(selected.id) { it.copy(startMs = min(v.toLong(), (it.endMs ?: duration) - 100)) } },
                                    valueRange = 0f..total,
                                )
                                Text(stringResource(R.string.wm_end, formatMs(selected.endMs ?: duration)), color = Muted, fontSize = 12.sp)
                                Slider(
                                    (selected.endMs ?: duration).toFloat(),
                                    { v -> update(selected.id) { it.copy(endMs = max(v.toLong(), (it.startMs ?: 0L) + 100)) } },
                                    valueRange = 0f..total,
                                )
                            }
                        }
                    }
                }

                Spacer(Modifier.height(12.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Chip(stringResource(R.string.wm_erase), mode == WmMode.ERASE) { mode = WmMode.ERASE }
                    Chip(stringResource(R.string.wm_blur), mode == WmMode.BLUR) { mode = WmMode.BLUR }
                    Chip(stringResource(R.string.wm_pixels), mode == WmMode.PIXELS) { mode = WmMode.PIXELS }
                }
                Spacer(Modifier.height(6.dp))
                Text(stringResource(R.string.wm_erase_hint), color = Muted, fontSize = 12.sp)
                Spacer(Modifier.height(8.dp))
                Text(stringResource(R.string.wm_strength), color = Color.White, fontWeight = FontWeight.SemiBold)
                Slider(strength, { strength = it })

                Spacer(Modifier.height(8.dp))
                when {
                    transformer != null -> {
                        Text(stringResource(R.string.wm_working, (progress * 100).toInt()), color = Color.White)
                        Spacer(Modifier.height(6.dp))
                        LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth())
                        TextButton(onClick = { transformer?.cancel(); transformer = null }) { Text(stringResource(R.string.cancel)) }
                    }
                    result != null -> {
                        Text(stringResource(R.string.wm_done, result!!.name), color = Color(0xFF34C759), fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.height(8.dp))
                        Button(onClick = onClose, modifier = Modifier.fillMaxWidth()) { Text(stringResource(R.string.ok)) }
                    }
                    else -> {
                        failed?.let { Text(it, color = Color(0xFFFF9F0A), fontSize = 13.sp) }
                        Button(
                            onClick = { export() },
                            enabled = zones.isNotEmpty(),
                            modifier = Modifier.fillMaxWidth().height(50.dp),
                            shape = RoundedCornerShape(14.dp),
                        ) {
                            Icon(Icons.Rounded.AutoFixHigh, null)
                            Spacer(Modifier.size(6.dp))
                            Text(stringResource(R.string.wm_create), fontWeight = FontWeight.Bold)
                        }
                        Spacer(Modifier.height(6.dp))
                        Text(stringResource(R.string.wm_keep), color = Muted, fontSize = 12.sp)
                    }
                }
                Spacer(Modifier.height(24.dp))
            }
        }
    }
}

private fun normalize(a: Offset, b: Offset, w: Float, h: Float): RectF {
    val x0 = (minOf(a.x, b.x) / w).coerceIn(0f, 1f)
    val y0 = (minOf(a.y, b.y) / h).coerceIn(0f, 1f)
    val x1 = (maxOf(a.x, b.x) / w).coerceIn(0f, 1f)
    val y1 = (maxOf(a.y, b.y) / h).coerceIn(0f, 1f)
    return RectF(x0, y0, x1, y1)
}

@Composable
private fun ZoneBox(rect: RectF, w: Float, h: Float, density: Float, color: Color, handles: Boolean) {
    val left = (rect.left * w / density).dp
    val top = (rect.top * h / density).dp
    val width = (rect.width() * w / density).dp
    val height = (rect.height() * h / density).dp
    Box(
        Modifier.offset(left, top).size(width, height)
            .clip(RoundedCornerShape(6.dp))
            .background(Color.White.copy(alpha = if (handles) 0.12f else 0.2f))
            .border(if (handles) 3.dp else 2.dp, color, RoundedCornerShape(6.dp)),
    )
    if (handles) {
        for (i in 0..3) {
            val c = cornerPoint(rect, i, w, h)
            Box(
                Modifier.offset((c.x / density - 8f).dp, (c.y / density - 8f).dp).size(16.dp)
                    .clip(CircleShape).background(color).border(2.dp, Color.Black.copy(alpha = 0.4f), CircleShape),
            )
        }
    }
}
