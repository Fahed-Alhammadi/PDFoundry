package io.pdfoundry.app.ui

import android.graphics.Bitmap
import android.graphics.RectF
import android.util.Size
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size as GeometrySize
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.data.PageRanges
import io.pdfoundry.app.data.RangeResult

private enum class CropScope(val title: String) { Page("This page"), All("All pages"), Range("Pages") }

/** The smallest crop, as a fraction of the page's width or height. */
private const val MinCrop = 0.1f

/**
 * Crop from the page organizer: a preview of [page] with a rectangle to drag by its corners (or move
 * whole), applied to this page, all pages or a range. Reset Crop shows the whole page again. Each is an
 * ordinary change (saved at once, undoable).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CropScreen(state: ReaderState, page: Int, onDone: () -> Unit) {
    val source = state.source ?: return
    var rect by remember { mutableStateOf(RectF(0.05f, 0.05f, 0.95f, 0.95f)) }
    var scope by remember { mutableStateOf(CropScope.Page) }
    var range by remember { mutableStateOf("${page + 1}") }
    val count = state.pageCount
    val parsed = PageRanges.parse(range, count)
    val pages: List<Int>? = when (scope) {
        CropScope.Page -> listOf(page)
        CropScope.All -> (0 until count).toList()
        CropScope.Range -> (parsed as? RangeResult.Ok)?.parts?.flatten()?.distinct()?.sorted()
    }
    BackHandler(onBack = onDone)
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Crop") },
                navigationIcon = { IconButton(onClick = onDone) { Icon(Icons.Filled.Close, "Cancel") } },
                actions = {
                    TextButton(enabled = pages != null && !state.busy, onClick = {
                        val chosen = pages ?: return@TextButton
                        state.crop(chosen, RectF(rect))
                        onDone()
                    }) { Text("Apply") }
                }
            )
        }
    ) { padding ->
        Column(
            Modifier.padding(padding).fillMaxSize().imePadding().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            val size = state.sizes.getOrNull(page) ?: Size(612, 792)
            BoxWithConstraints(Modifier.fillMaxWidth().padding(top = 8.dp), contentAlignment = Alignment.Center) {
                // As large as fits in the width and in about half the screen's height.
                val aspect = size.width.toFloat() / size.height
                val maxHeight = (LocalDensity.current.run { androidx.compose.ui.platform.LocalWindowInfo.current.containerSize.height.toDp() } * 0.5f)
                val width = minOf(maxWidth, maxHeight * aspect)
                val height = width / aspect
                val widthPx = with(LocalDensity.current) { width.roundToPx() }
                val bitmap by produceState<Bitmap?>(null, page, widthPx, state.version) { value = source.render(page, widthPx.coerceIn(1, 2000)) }
                Box(Modifier.size(width, height).background(Color.White)) {
                    bitmap?.let { Image(it.asImageBitmap(), "Page ${page + 1}", Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds) }
                    CropFrame(rect, onChange = { rect = it })
                }
            }
            Text(
                "Cropping hides the edges; the content is still in the file. Use Redact to remove content.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Column(Modifier.selectableGroup()) {
                CropScope.entries.forEach { option ->
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = 48.dp).selectable(selected = scope == option, role = Role.RadioButton) { scope = option },
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RadioButton(selected = scope == option, onClick = null)
                        Text(option.title, modifier = Modifier.padding(start = 12.dp))
                    }
                }
                if (scope == CropScope.Range) {
                    OutlinedTextField(
                        value = range,
                        onValueChange = { range = it },
                        singleLine = true,
                        label = { Text("Pages, such as 1-3, 5") },
                        isError = parsed is RangeResult.Bad,
                        supportingText = { (parsed as? RangeResult.Bad)?.let { Text(it.message) } },
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            }
            OutlinedButton(
                enabled = pages != null && !state.busy,
                onClick = {
                    val chosen = pages ?: return@OutlinedButton
                    state.resetCrop(chosen)
                    onDone()
                },
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
            ) { Text("Reset Crop") }
        }
    }
}

/** The crop rectangle over the preview: outside it is dimmed; drag a corner to resize, inside to move. */
@Composable
private fun CropFrame(rect: RectF, onChange: (RectF) -> Unit) {
    val accent = MaterialTheme.colorScheme.primary
    val reach = with(LocalDensity.current) { 32.dp.toPx() }
    val current by androidx.compose.runtime.rememberUpdatedState(rect)
    Canvas(
        Modifier.fillMaxSize()
            .semantics { contentDescription = "Crop area. Drag a corner to change it, or drag inside to move it." }
            .pointerInput(Unit) {
                // 0..3: the corner being dragged (top-left, top-right, bottom-right, bottom-left); 4: the whole rect; -1: nothing.
                var grabbed = -1
                detectDragGestures(
                    onDragStart = { at ->
                        val r = current
                        val corners = listOf(
                            Offset(r.left * size.width, r.top * size.height), Offset(r.right * size.width, r.top * size.height),
                            Offset(r.right * size.width, r.bottom * size.height), Offset(r.left * size.width, r.bottom * size.height)
                        )
                        val nearest = corners.indices.minBy { (corners[it] - at).getDistance() }
                        grabbed = when {
                            (corners[nearest] - at).getDistance() <= reach -> nearest
                            at.x / size.width in r.left..r.right && at.y / size.height in r.top..r.bottom -> 4
                            else -> -1
                        }
                    },
                    onDrag = { change, amount ->
                        if (grabbed < 0) return@detectDragGestures
                        change.consume()
                        val dx = amount.x / size.width
                        val dy = amount.y / size.height
                        val r = RectF(current)
                        when (grabbed) {
                            0 -> { r.left = (r.left + dx).coerceIn(0f, r.right - MinCrop); r.top = (r.top + dy).coerceIn(0f, r.bottom - MinCrop) }
                            1 -> { r.right = (r.right + dx).coerceIn(r.left + MinCrop, 1f); r.top = (r.top + dy).coerceIn(0f, r.bottom - MinCrop) }
                            2 -> { r.right = (r.right + dx).coerceIn(r.left + MinCrop, 1f); r.bottom = (r.bottom + dy).coerceIn(r.top + MinCrop, 1f) }
                            3 -> { r.left = (r.left + dx).coerceIn(0f, r.right - MinCrop); r.bottom = (r.bottom + dy).coerceIn(r.top + MinCrop, 1f) }
                            else -> {
                                val moveX = dx.coerceIn(-r.left, 1f - r.right)
                                val moveY = dy.coerceIn(-r.top, 1f - r.bottom)
                                r.offset(moveX, moveY)
                            }
                        }
                        onChange(r)
                    }
                )
            }
    ) {
        val left = rect.left * size.width
        val top = rect.top * size.height
        val right = rect.right * size.width
        val bottom = rect.bottom * size.height
        val shade = Color.Black.copy(alpha = 0.45f)
        drawRect(shade, Offset.Zero, GeometrySize(size.width, top))
        drawRect(shade, Offset(0f, bottom), GeometrySize(size.width, size.height - bottom))
        drawRect(shade, Offset(0f, top), GeometrySize(left, bottom - top))
        drawRect(shade, Offset(right, top), GeometrySize(size.width - right, bottom - top))
        drawRect(accent, Offset(left, top), GeometrySize(right - left, bottom - top), style = Stroke(width = 2.dp.toPx()))
        val handle = 10.dp.toPx()
        listOf(Offset(left, top), Offset(right, top), Offset(right, bottom), Offset(left, bottom)).forEach { corner ->
            drawCircle(Color.White, radius = handle, center = corner)
            drawCircle(accent, radius = handle, center = corner, style = Stroke(width = 3.dp.toPx()))
        }
    }
}
