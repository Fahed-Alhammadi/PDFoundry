package io.pdfoundry.app.ui

import android.graphics.Bitmap
import android.graphics.Paint
import android.graphics.RectF
import android.util.Size
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Gesture
import androidx.compose.material.icons.filled.OpenInFull
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.app
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import io.pdfoundry.app.data.InkStroke
import io.pdfoundry.app.data.PdfEngine
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import io.pdfoundry.app.data.ShapeKind
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.material.icons.outlined.ChatBubbleOutline
import io.pdfoundry.app.data.PagePoint
import io.pdfoundry.app.data.TextMark
import io.pdfoundry.app.data.TextWord
import kotlin.math.roundToInt

val SignatureIcon: ImageVector = Icons.Filled.Gesture

/** How wide the pen and the highlighter draw, as fractions of the page's width. */
private const val PEN_WIDTH = 0.006f
private const val HIGHLIGHTER_WIDTH = 0.028f

/** A pen in Draw: three inks, and the freehand highlighter (a wide, see-through marker) in four colours. */
private data class Pen(val name: String, val color: Color, val highlighter: Boolean)

private val Pens = listOf(Pen("Black pen", Color.Black, false), Pen("Blue pen", Color(0xFF0D3399), false), Pen("Red pen", Color(0xFFC62828), false))
private val Highlighters = listOf(
    Pen("Yellow highlighter", Color(0xFFFFE600), true),
    Pen("Green highlighter", Color(0xFF6BE675), true),
    Pen("Pink highlighter", Color(0xFFFF8FC0), true),
    Pen("Blue highlighter", Color(0xFF7CC4FF), true)
)

/** One page, fitted to the screen, for highlighting, drawing, or positioning a signature or text. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PageEditor(
    state: ReaderState,
    pageIndex: Int,
    mode: EditMode,
    onCancel: () -> Unit,
    onInk: (List<InkStroke>) -> Unit,
    onPlace: (Bitmap, RectF) -> Unit,
    onMarkText: (List<LineArea>) -> Unit = {},
    onShape: (ShapeKind, PagePoint, PagePoint, Int) -> Unit = { _, _, _, _ -> },
    onComment: (PagePoint, String) -> Unit = { _, _ -> },
    onColor: (HighlightColor) -> Unit = {}
) {
    val source = state.source ?: return
    val pageSize = state.sizes.getOrNull(pageIndex) ?: Size(612, 792)
    val aspect = pageSize.width.toFloat() / pageSize.height

    // Everything on the page is kept in fractions of it, so it stays in place when the page is zoomed or the phone is turned.
    val strokes = remember { mutableStateListOf<InkStroke>() }
    DisposableEffect(strokes.isNotEmpty()) {
        state.drawing = strokes.isNotEmpty()
        onDispose { state.drawing = false }
    }
    var pen by remember { mutableStateOf(if ((mode as? EditMode.Ink)?.highlighter == true) Highlighters.first() else Pens.first()) }
    // Words on the page, for text markup; null while they load.
    val words by produceState<List<TextWord>?>(null, pageIndex, state.version, mode is EditMode.TextMark) {
        value = if (mode is EditMode.TextMark) state.words(pageIndex) else emptyList()
    }
    // The part of the page on screen; null until the window's size is known.
    var view by remember { mutableStateOf<EditorView?>(null) }
    // The item being placed: centre and width. It starts in the middle of what is on screen.
    var centerX by remember { mutableFloatStateOf(0.5f) }
    var centerY by remember { mutableFloatStateOf(0.5f) }
    var widthFraction by remember { mutableFloatStateOf((mode as? EditMode.Place)?.width ?: 0.45f) }
    // A shape being dragged out; a comment's spot waiting for its text.
    var shapeStart by remember { mutableStateOf<PagePoint?>(null) }
    var shapeEnd by remember { mutableStateOf<PagePoint?>(null) }
    var commentAt by remember { mutableStateOf<PagePoint?>(null) }
    // Where the finger went down: drag gestures report their start only after the touch slop.
    var downAt by remember { mutableStateOf<Offset?>(null) }

    val title = when (mode) {
        is EditMode.Ink -> "Draw"
        is EditMode.Place -> "Place ${mode.label}"
        is EditMode.TextMark -> when (mode.mark) {
            TextMark.Highlight -> "Highlight"
            TextMark.Underline -> "Underline"
            TextMark.Strikethrough -> "Strikethrough"
        }
        is EditMode.Shape -> mode.kind.label
        EditMode.Comment -> "Comment"
        EditMode.Redact -> "Redact"
    }
    // Redact: boxes or text, and the two questions.
    var redactText by remember { mutableStateOf(false) }
    var redactStart by remember { mutableStateOf<PagePoint?>(null) }
    var redactEnd by remember { mutableStateOf<PagePoint?>(null) }
    var confirmApply by remember { mutableStateOf(false) }
    var askLeave by remember { mutableStateOf(false) }
    var askDiscard by remember { mutableStateOf(false) }
    val redactWords by produceState<List<TextWord>?>(null, pageIndex, state.version, mode is EditMode.Redact && redactText) {
        value = if (mode is EditMode.Redact && redactText) state.words(pageIndex) else emptyList()
    }
    val leave: () -> Unit = {
        when {
            mode is EditMode.Redact -> if (state.pendingCount > 0) askLeave = true else state.discardRedactions()
            strokes.isNotEmpty() -> askDiscard = true
            else -> onCancel()
        }
    }
    androidx.activity.compose.BackHandler { leave() }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text(title)
                        Text("Page ${pageIndex + 1}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                },
                navigationIcon = { IconButton(onClick = leave) { Icon(Icons.Filled.Close, closeLabel(mode)) } },
                actions = {
                    when (mode) {
                        is EditMode.Ink -> {
                            IconButton(enabled = strokes.isNotEmpty(), onClick = { strokes.removeAt(strokes.lastIndex) }) { Icon(Icons.AutoMirrored.Filled.Undo, "Remove last stroke") }
                            TextButton(enabled = strokes.isNotEmpty(), onClick = { onInk(strokes.toList()) }) { Text("Done") }
                        }
                        is EditMode.Place -> TextButton(onClick = {
                            val imageAspect = mode.image.width.toFloat() / mode.image.height
                            val heightFraction = widthFraction * aspect / imageAspect
                            onPlace(mode.image, RectF(centerX - widthFraction / 2, centerY - heightFraction / 2, centerX + widthFraction / 2, centerY + heightFraction / 2))
                        }) { Text("Place") }
                        // Each mark or shape is added when the finger lifts; Done leaves.
                        is EditMode.TextMark, is EditMode.Shape -> TextButton(onClick = onCancel) { Text("Done") }
                        EditMode.Comment -> Unit
                        EditMode.Redact -> TextButton(enabled = state.pendingCount > 0, onClick = { confirmApply = true }) {
                            Text(if (state.pendingCount > 0) "Apply (${state.pendingCount})" else "Apply")
                        }
                    }
                }
            )
        },
        bottomBar = {
            Surface(tonalElevation = 3.dp) {
                Row(Modifier.fillMaxWidth().windowInsetsPadding(bottomBarInsets()).padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.Center) {
                    when (mode) {
                        is EditMode.Ink -> {
                            Pens.forEach { option -> PenSwatch(option, selected = option == pen) { pen = option } }
                            Box(Modifier.padding(horizontal = 6.dp).size(width = 1.dp, height = 28.dp).background(MaterialTheme.colorScheme.outlineVariant))
                            Highlighters.forEach { option -> PenSwatch(option, selected = option == pen) { pen = option } }
                        }
                        is EditMode.Place -> Text("Drag to move. Use the handle to resize.", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        is EditMode.TextMark -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            if (mode.mark == TextMark.Highlight && words?.isEmpty() != true) {
                                Row(Modifier.padding(bottom = 8.dp)) {
                                    HighlightColors.forEach { option ->
                                        ColorSwatch(option.name, Color(option.argb).copy(alpha = 1f), selected = option.argb == mode.argb, shape = CircleShape) { onColor(option) }
                                    }
                                }
                            }
                            Text(
                                when {
                                    words == null -> "Finding the text on this page…"
                                    words?.isEmpty() == true -> "This page has no text to mark up. Use Draw instead."
                                    else -> "Drag across the words, or tap one. Mark as many as you like, then tap Done."
                                },
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                textAlign = androidx.compose.ui.text.style.TextAlign.Center
                            )
                        }
                        is EditMode.Shape -> Text("Drag on the page to draw. Draw as many as you like, then tap Done.", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                        EditMode.Comment -> Text("Tap where the comment goes.", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        EditMode.Redact -> Row(verticalAlignment = Alignment.CenterVertically) {
                            FilterChip(selected = !redactText, onClick = { redactText = false }, label = { Text("Boxes") })
                            Spacer(Modifier.width(6.dp))
                            FilterChip(selected = redactText, onClick = { redactText = true }, label = { Text("Text") })
                            Spacer(Modifier.weight(1f))
                            IconButton(enabled = pageIndex > 0, onClick = { state.showPage(pageIndex - 1) }) { Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, "Previous page") }
                            Text("${pageIndex + 1} of ${state.pageCount}", style = MaterialTheme.typography.labelLarge)
                            IconButton(enabled = pageIndex < state.pageCount - 1, onClick = { state.showPage(pageIndex + 1) }) { Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, "Next page") }
                        }
                    }
                }
            }
        }
    ) { padding ->
        BoxWithConstraints(Modifier.padding(padding).fillMaxSize().background(MaterialTheme.colorScheme.surfaceContainerHigh).clipToBounds()) {
            // Fit the page inside the available space, keeping its shape.
            val fitByWidth = maxWidth / maxHeight < aspect
            val area = androidx.compose.ui.geometry.Size(constraints.maxWidth.toFloat(), constraints.maxHeight.toFloat())
            val fit = if (fitByWidth) androidx.compose.ui.geometry.Size(area.width, area.width / aspect) else androidx.compose.ui.geometry.Size(area.height * aspect, area.height)
            val shown = view ?: EditorView.from(state.editFrom, area, fit).also {
                // Asked for a place that can't be in the middle, the view shows what it can.
                val page = it.page(area, fit)
                centerX = ((area.width / 2 - page.left) / page.width).coerceIn(0.02f, 0.98f)
                centerY = ((area.height / 2 - page.top) / page.height).coerceIn(0.02f, 0.98f)
                view = it
            }
            val page = shown.page(area, fit)
            val widthPx = page.width
            val heightPx = page.height
            // For gestures that go on while the page changes size.
            val pageSizePx by rememberUpdatedState(page.size)
            val pinch by rememberUpdatedState { at: Offset, pan: Offset, factor: Float -> view = (view ?: shown).pinched(area, fit, at, pan, factor) }

            // Drawn again at the new size a moment after a pinch, so text gets sharp.
            var renderWidth by remember { mutableIntStateOf(widthPx.toInt()) }
            LaunchedEffect(widthPx.toInt()) {
                delay(250)
                renderWidth = widthPx.toInt()
            }
            val bitmap by produceState<Bitmap?>(null, pageIndex, renderWidth, state.version) { value = source.render(pageIndex, renderWidth.coerceIn(1, 3000)) }

            Box(Modifier.fillMaxSize().pointerInput(Unit) { detectPinch { at, pan, factor -> pinch(at, pan, factor) } }) {
            Box(
                Modifier.wrapContentSize(Alignment.TopStart, unbounded = true)
                    .offset { IntOffset(page.left.roundToInt(), page.top.roundToInt()) }
                    .size(with(LocalDensity.current) { widthPx.toDp() }, with(LocalDensity.current) { heightPx.toDp() })
                    .background(Color.White)
            ) {
                bitmap?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds) }

                when (mode) {
                    is EditMode.TextMark -> words?.takeIf { it.isNotEmpty() }?.let { found ->
                        TextSelectionLayer(found, aspect, mode.mark, mode.argb, onSelect = onMarkText)
                    }
                    is EditMode.Ink -> {
                        Canvas(
                            Modifier.fillMaxSize().pointerInput(pen) {
                                detectStrokes(
                                    onStart = { strokes.add(InkStroke(listOf(pagePoint(it)), pen.color.toArgb(), if (pen.highlighter) HIGHLIGHTER_WIDTH else PEN_WIDTH, pen.highlighter)) },
                                    onMove = { to -> strokes.lastOrNull()?.let { strokes[strokes.lastIndex] = it.copy(points = it.points + pagePoint(to)) } },
                                    onDrop = { strokes.removeLastOrNull() }
                                )
                            }.semantics { contentDescription = "Page. Draw with a finger or stylus." }
                        ) {
                            for (stroke in strokes) {
                                val path = Path().apply {
                                    stroke.visiblePoints().forEachIndexed { i, point -> if (i == 0) moveTo(point.x * size.width, point.y * size.height) else lineTo(point.x * size.width, point.y * size.height) }
                                }
                                drawPath(
                                    path,
                                    color = Color(stroke.argb).copy(alpha = if (stroke.highlighter) 0.45f else 1f),
                                    style = Stroke(stroke.width * size.width, cap = if (stroke.highlighter) StrokeCap.Butt else StrokeCap.Round, join = StrokeJoin.Round),
                                    blendMode = if (stroke.highlighter) BlendMode.Multiply else BlendMode.SrcOver
                                )
                            }
                        }
                    }
                    is EditMode.Shape -> {
                        val color = Color(mode.argb).copy(alpha = 1f)
                        val strokePx = PdfEngine.SHAPE_WIDTH * widthPx / pageSize.width
                        Canvas(
                            Modifier.fillMaxSize().pointerInput(mode) { awaitEachGesture { downAt = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial).position } }.pointerInput(mode) {
                                detectDragGestures(
                                    onDragStart = { shapeStart = pagePoint(downAt ?: it); shapeEnd = pagePoint(it) },
                                    onDragEnd = {
                                        val start = shapeStart
                                        val end = shapeEnd
                                        shapeStart = null
                                        shapeEnd = null
                                        if (start != null && end != null) onShape(mode.kind, start, end, mode.argb)
                                    },
                                    onDragCancel = { shapeStart = null; shapeEnd = null },
                                    onDrag = { change, _ -> shapeEnd = pagePoint(change.position) }
                                )
                            }.semantics { contentDescription = "Page. Drag to draw a ${mode.kind.label.lowercase()}." }
                        ) {
                            val start = shapeStart?.let { Offset(it.x * widthPx, it.y * heightPx) } ?: return@Canvas
                            val end = shapeEnd?.let { Offset(it.x * widthPx, it.y * heightPx) } ?: return@Canvas
                            val topLeft = Offset(minOf(start.x, end.x), minOf(start.y, end.y))
                            val size = androidx.compose.ui.geometry.Size(kotlin.math.abs(end.x - start.x), kotlin.math.abs(end.y - start.y))
                            val stroke = Stroke(strokePx, cap = StrokeCap.Round, join = StrokeJoin.Round)
                            when (mode.kind) {
                                ShapeKind.Rectangle -> drawRect(color, topLeft, size, style = stroke)
                                ShapeKind.Ellipse -> drawOval(color, topLeft, size, style = stroke)
                                ShapeKind.Line, ShapeKind.Arrow -> {
                                    drawLine(color, start, end, strokePx, cap = StrokeCap.Round)
                                    if (mode.kind == ShapeKind.Arrow) {
                                        val head = 10f * widthPx / pageSize.width
                                        val angle = kotlin.math.atan2(end.y - start.y, end.x - start.x)
                                        for (side in listOf(-1, 1)) {
                                            val a = angle + side * Math.toRadians(30.0).toFloat()
                                            drawLine(color, end, Offset(end.x - head * kotlin.math.cos(a), end.y - head * kotlin.math.sin(a)), strokePx, cap = StrokeCap.Round)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    EditMode.Redact -> {
                        val boxes = state.pending[pageIndex].orEmpty()
                        val red = Color(0xFFD32F2F)
                        if (redactText) {
                            redactWords?.takeIf { it.isNotEmpty() }?.let { found ->
                                TextSelectionLayer(found, aspect, TextMark.Highlight, android.graphics.Color.argb(90, 211, 47, 47)) { areas ->
                                    // A little larger than the words, so nothing of a glyph is left at the edges.
                                    areas.forEach { area ->
                                        val r = area.rect
                                        val padX = 0.15f * r.height() * pageSize.height / pageSize.width
                                        state.addRedaction(pageIndex, RectF(r.left - padX * 0.3f, r.top - r.height() * 0.08f, r.right + padX * 0.3f, r.bottom + r.height() * 0.08f))
                                    }
                                }
                            }
                        }
                        Canvas(
                            Modifier.fillMaxSize().then(
                                if (redactText) Modifier else Modifier
                                    .pointerInput(pageIndex) {
                                        detectTapGestures { tap ->
                                            // Tapping a pending box removes it.
                                            val x = tap.x / size.width
                                            val y = tap.y / size.height
                                            val hit = state.pending[pageIndex].orEmpty().indexOfLast { x in it.left..it.right && y in it.top..it.bottom }
                                            if (hit >= 0) state.removeRedaction(pageIndex, hit)
                                        }
                                    }
                                    .pointerInput(pageIndex) { awaitEachGesture { downAt = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial).position } }
                                    .pointerInput(pageIndex) {
                                        detectDragGestures(
                                            onDragStart = { redactStart = pagePoint(downAt ?: it); redactEnd = pagePoint(it) },
                                            onDragEnd = {
                                                val a = redactStart
                                                val b = redactEnd
                                                redactStart = null
                                                redactEnd = null
                                                if (a != null && b != null) state.addRedaction(pageIndex, RectF(minOf(a.x, b.x), minOf(a.y, b.y), maxOf(a.x, b.x), maxOf(a.y, b.y)))
                                            },
                                            onDragCancel = { redactStart = null; redactEnd = null },
                                            onDrag = { change, _ -> redactEnd = pagePoint(change.position) }
                                        )
                                    }
                            ).semantics { contentDescription = if (redactText) "Page. Drag across words to mark them." else "Page. Drag to mark an area; tap a marked area to remove it." }
                        ) {
                            for (box in boxes) {
                                val topLeft = Offset(box.left * size.width, box.top * size.height)
                                val boxSize = androidx.compose.ui.geometry.Size(box.width() * size.width, box.height() * size.height)
                                drawRect(red.copy(alpha = 0.12f), topLeft, boxSize)
                                drawRect(red, topLeft, boxSize, style = Stroke(2.dp.toPx()))
                            }
                            val a = redactStart?.let { Offset(it.x * size.width, it.y * size.height) }
                            val b = redactEnd?.let { Offset(it.x * size.width, it.y * size.height) }
                            if (a != null && b != null) {
                                drawRect(red, Offset(minOf(a.x, b.x), minOf(a.y, b.y)), androidx.compose.ui.geometry.Size(kotlin.math.abs(b.x - a.x), kotlin.math.abs(b.y - a.y)), style = Stroke(2.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(12f, 8f))))
                            }
                        }
                    }
                    EditMode.Comment -> Box(
                        Modifier.fillMaxSize()
                            .pointerInput(Unit) { detectTapGestures { commentAt = pagePoint(it) } }
                            .semantics { contentDescription = "Page. Tap where the comment goes." }
                    ) {
                        commentAt?.let { at ->
                            val density = LocalDensity.current
                            Icon(Icons.Outlined.ChatBubbleOutline, null, tint = Color(0xFF8A6A00), modifier = Modifier.offset { IntOffset((at.x * widthPx - 12 * density.density).roundToInt(), (at.y * heightPx - 12 * density.density).roundToInt()) }.size(24.dp))
                        }
                    }
                    is EditMode.Place -> {
                        val imageAspect = mode.image.width.toFloat() / mode.image.height
                        val itemWidth = widthFraction * widthPx
                        val itemHeight = itemWidth / imageAspect
                        val left = centerX * widthPx - itemWidth / 2
                        val top = centerY * heightPx - itemHeight / 2
                        val accent = MaterialTheme.colorScheme.primary
                        val density = LocalDensity.current
                        // A drag anywhere on the page moves it: a date or a check is smaller than the finger.
                        Box(Modifier.fillMaxSize().pointerInput(Unit) {
                            detectDragGestures { change, drag ->
                                change.consume()
                                centerX = (centerX + drag.x / pageSizePx.width).coerceIn(0.02f, 0.98f)
                                centerY = (centerY + drag.y / pageSizePx.height).coerceIn(0.02f, 0.98f)
                            }
                        })
                        Box(
                            Modifier.offset { IntOffset(left.roundToInt(), top.roundToInt()) }
                                .size(with(density) { itemWidth.toDp() }, with(density) { itemHeight.toDp() })
                                .semantics { contentDescription = "Item to place. Drag to move." }
                        ) {
                            Image(mode.image.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds)
                            Canvas(Modifier.fillMaxSize()) {
                                drawRect(accent, style = Stroke(width = 3f, pathEffect = PathEffect.dashPathEffect(floatArrayOf(14f, 10f))))
                            }
                        }
                        // The handle sits on the item's bottom-right corner, outside the item's box, so a small
                        // item (a date, initials) never squeezes it out of round. It sits beside a small one, so as not
                        // to cover it, and always in the window.
                        val handlePx = with(density) { ResizeHandle.toPx() }
                        val inset = if (minOf(itemWidth, itemHeight) < handlePx) 0f else handlePx / 2
                        val handleX = (left + itemWidth - inset).coerceAtMost(area.width - page.left - handlePx)
                        val handleY = (top + itemHeight - inset).coerceAtMost(area.height - page.top - handlePx)
                        Box(
                            Modifier.offset { IntOffset(handleX.roundToInt(), handleY.roundToInt()) }
                                .requiredSize(ResizeHandle).clip(CircleShape).background(accent)
                                    .pointerInput(Unit) {
                                        detectDragGestures { change, drag ->
                                            change.consume()
                                            widthFraction = (widthFraction + 2 * drag.x / pageSizePx.width).coerceIn(MinPlaceWidth, 1.2f)
                                        }
                                    }
                                    .semantics { contentDescription = "Resize" },
                                contentAlignment = Alignment.Center
                            ) { Icon(Icons.Filled.OpenInFull, null, tint = Color.White, modifier = Modifier.size(18.dp)) }
                    }
                }
            }
            }
        }
    }

    if (confirmApply) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { confirmApply = false },
            title = { Text(RedactApplyTitle) },
            text = { Text(RedactApplyMessage) },
            confirmButton = { TextButton(onClick = { confirmApply = false; state.applyRedactions() }) { Text("Apply", color = MaterialTheme.colorScheme.error) } },
            dismissButton = { TextButton(onClick = { confirmApply = false }) { Text("Cancel") } }
        )
    }
    if (askLeave) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { askLeave = false },
            title = { Text(RedactLeaveTitle) },
            text = { Text(RedactApplyMessage) },
            confirmButton = { TextButton(onClick = { askLeave = false; state.applyRedactions() }) { Text("Apply", color = MaterialTheme.colorScheme.error) } },
            dismissButton = {
                Row {
                    TextButton(onClick = { askLeave = false; state.discardRedactions() }) { Text("Discard") }
                    TextButton(onClick = { askLeave = false }) { Text("Cancel") }
                }
            }
        )
    }

    if (askDiscard) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { askDiscard = false },
            title = { Text("Discard drawing?") },
            text = { Text("What you drew is not on the page yet. Tap Done to keep it.") },
            confirmButton = { TextButton(onClick = { askDiscard = false; onCancel() }) { Text("Discard", color = MaterialTheme.colorScheme.error) } },
            dismissButton = { TextButton(onClick = { askDiscard = false }) { Text("Keep Drawing") } }
        )
    }

    commentAt?.let { at ->
        var text by remember(at) { mutableStateOf("") }
        CommentDialog(title = "Add comment", text = text, onText = { text = it }, onDismiss = { commentAt = null }, onDone = {
            commentAt = null
            onComment(at, text)
        })
    }
}

/** The smallest an item can be made while it is placed, as a fraction of the page: a check starts smaller on a large page. */
private const val MinPlaceWidth = 0.01f

/** A place in the page's box as fractions of the page, inside it. */
private fun PointerInputScope.pagePoint(at: Offset) = PagePoint((at.x / size.width).coerceIn(0f, 1f), (at.y / size.height).coerceIn(0f, 1f))

/**
 * Drawing with one finger: a stroke starts where the finger comes down, so a tap is a dot. When the gesture
 * turns out to be a pinch (another finger right after it), the stroke is dropped again; a longer one is kept.
 */
private suspend fun PointerInputScope.detectStrokes(onStart: (Offset) -> Unit, onMove: (Offset) -> Unit, onDrop: () -> Unit) = awaitEachGesture {
    val down = awaitFirstDown()
    down.consume()
    onStart(down.position)
    while (true) {
        val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
        if (change.isConsumed) {
            if (change.uptimeMillis - down.uptimeMillis < 300) onDrop()
            break
        }
        if (!change.pressed) break
        change.consume()
        if (change.position != change.previousPosition) onMove(change.position)
    }
}

/** Resize handles: always this size and round, however small the item is. */
val ResizeHandle = 36.dp

/**
 * What the editor's × does, for TalkBack. Text marks, Shapes and Redact keep what was done (each one is saved
 * as it is drawn), so × closes the tool; the other tools drop what was not placed yet, so × cancels.
 */
fun closeLabel(mode: EditMode): String = when (mode) {
    is EditMode.Shape -> "Close Shapes"
    is EditMode.TextMark -> "Close ${mode.mark.name}"
    EditMode.Redact -> "Close Redact"
    else -> "Cancel"
}

const val RedactApplyTitle = "Apply Redactions?"
const val RedactApplyMessage = "Redacting removes everything under the boxes for good. Each redacted page becomes an image, so its text can no longer be selected or searched, and its form fields and marks are pressed into it."
const val RedactLeaveTitle = "Apply the redactions?"

/** Typing a comment: Done saves it (disabled while empty), Cancel leaves it. [onDelete] adds a Delete button. */
@Composable
fun CommentDialog(title: String, text: String, onText: (String) -> Unit, onDismiss: () -> Unit, onDone: () -> Unit, onDelete: (() -> Unit)? = null) {
    // A new comment is typed at once; one that is there is read first.
    val field = remember { FocusRequester() }
    if (onDelete == null) LaunchedEffect(Unit) { field.requestFocus() }
    KeyboardSafeAlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            androidx.compose.material3.OutlinedTextField(
                value = text,
                onValueChange = onText,
                label = { Text("Comment") },
                // Shorter when the keyboard leaves little room; the text scrolls inside.
                modifier = Modifier.fillMaxWidth().heightIn(max = 240.dp).focusRequester(field)
            )
        },
        confirmButton = { TextButton(enabled = text.isNotBlank(), onClick = onDone) { Text("Done") } },
        dismissButton = {
            Row {
                if (onDelete != null) TextButton(onClick = onDelete) { Text("Delete", color = MaterialTheme.colorScheme.error) }
                TextButton(onClick = onDismiss) { Text("Cancel") }
            }
        }
    )
}

@Composable
private fun PenSwatch(pen: Pen, selected: Boolean, onClick: () -> Unit) {
    // Pens are round; highlighters are rounded squares, like a marker's tip.
    ColorSwatch(pen.name, pen.color, selected, if (pen.highlighter) RoundedCornerShape(8.dp) else CircleShape, onClick)
}

@Composable
private fun ColorSwatch(name: String, color: Color, selected: Boolean, shape: Shape, onClick: () -> Unit) {
    Box(
        Modifier.padding(horizontal = 4.dp).size(34.dp).clip(shape).background(color)
            .border(if (selected) 3.dp else 1.dp, if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline, shape)
            .clickable(onClickLabel = name) { onClick() }
            .semantics { contentDescription = name + if (selected) ", selected" else "" }
    )
}

// region Signatures

/** Signatures and initials: drawn on the same pad, kept in separate lists. */
enum class SignatureKind(val title: String, val newTitle: String, val use: String, val saved: String, val save: String) {
    Signature("Signature", "New signature", "Use signature", "Saved signature", "Save signature"),
    Initials("Initials", "New initials", "Use initials", "Saved initials", "Save initials")
}

@Composable
private fun storeFor(kind: SignatureKind) = LocalContext.current.app.let { if (kind == SignatureKind.Initials) it.initials else it.signatures }

/** Pick a saved signature (or initials), draw a new one, or make one from a picture. */
@Composable
fun SignaturePicker(kind: SignatureKind = SignatureKind.Signature, onPick: (Bitmap) -> Unit) {
    val app = LocalContext.current.app
    val store = storeFor(kind)
    var drawing by remember { mutableStateOf(store.signatures.isEmpty()) }
    var picture by remember { mutableStateOf<Bitmap?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val chooseImage = rememberSignatureImageChooser { image ->
        error = if (image == null) SIGNATURE_IMAGE_UNREADABLE else null
        picture = image
    }

    Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 20.dp).padding(bottom = 16.dp)) {
        val chosen = picture
        if (chosen != null) {
            SignatureImagePreview(kind, chosen, action = kind.use, showSave = true, onUse = { image, keep ->
                if (keep) app.scope.launch(Dispatchers.IO) { store.add(image) }
                onPick(image)
            }, onCancel = { picture = null })
        } else if (drawing) {
            SignaturePad(kind, onChooseImage = chooseImage, onUse = { image, keep ->
                if (keep) app.scope.launch(Dispatchers.IO) { store.add(image) }
                onPick(image)
            }, error = error)
        } else {
            Text(kind.title, style = MaterialTheme.typography.titleLarge)
            Row(Modifier.fillMaxWidth().padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = { error = null; drawing = true }, modifier = Modifier.weight(1f)) {
                    Icon(Icons.Filled.Add, null)
                    Spacer(Modifier.width(4.dp))
                    Text("New")
                }
                TextButton(onClick = chooseImage, modifier = Modifier.weight(1f)) {
                    Icon(ChooseImageIcon, null)
                    Spacer(Modifier.width(4.dp))
                    Text("Choose image")
                }
            }
            SignatureImageError(error)
            SignatureList(kind, onPick = onPick, modifier = Modifier.weight(1f, fill = false).heightIn(max = 300.dp))
        }
    }
}

/** Saved signatures (or initials). With `onPick`, tapping one chooses it. Deleting one can be undone while the list is open. */
@Composable
fun SignatureList(kind: SignatureKind = SignatureKind.Signature, modifier: Modifier = Modifier, onPick: ((Bitmap) -> Unit)? = null) {
    val app = LocalContext.current.app
    val store = storeFor(kind)
    val background: (() -> Unit) -> Unit = { work -> app.scope.launch(Dispatchers.IO) { work() } }
    DisposableEffect(store) { onDispose { background { store.forgetDeleted() } } }
    if (store.deleted != null) Row(Modifier.fillMaxWidth().padding(bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text("${kind.title} deleted.", Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite }, color = MaterialTheme.colorScheme.onSurfaceVariant)
        TextButton(onClick = { background { store.undoDelete() } }) { Text("Undo") }
    }
    LazyColumn(modifier, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        items(store.signatures, key = { it.file.name }) { signature ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier.weight(1f).height(84.dp).clip(RoundedCornerShape(12.dp)).background(Color.White)
                        .border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(12.dp))
                        .clickable(enabled = onPick != null, onClickLabel = kind.use) { onPick?.invoke(signature.image) }
                        .padding(10.dp),
                    contentAlignment = Alignment.Center
                ) { Image(signature.image.asImageBitmap(), kind.saved, contentScale = ContentScale.Fit) }
                IconButton(onClick = { background { store.delete(signature) } }) { Icon(Icons.Filled.Delete, "Delete ${kind.title.lowercase()}") }
            }
        }
    }
}

/**
 * A pad for drawing a signature or initials with a finger or stylus. [showSave] adds "Save for next time" (left
 * out in Settings, where saving is the point); [action] is the button's title. The button stays on screen in a
 * low window, and the rest scrolls.
 */
@Composable
fun SignaturePad(kind: SignatureKind = SignatureKind.Signature, action: String = kind.use, showSave: Boolean = true, onChooseImage: (() -> Unit)? = null, onUse: (Bitmap, keep: Boolean) -> Unit, error: String? = null) {
    // Measured from the middle of the pad, which has another width when the phone is turned.
    val strokes = remember { mutableStateListOf<List<Offset>>() }
    /** The widest pad they were drawn on. On a narrower one they are shown smaller, so all of them can be seen. */
    var drawnOn by remember { mutableFloatStateOf(0f) }
    fun shownAt(width: Float) = if (width < drawnOn) width / drawnOn else 1f
    var blue by remember { mutableStateOf(false) }
    var keep by remember { mutableStateOf(true) }
    val ink = if (blue) Color(0xFF0D3399) else Color.Black

    Column {
      Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState())) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(kind.newTitle, style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
            if (onChooseImage != null) TextButton(onClick = onChooseImage) {
                Icon(ChooseImageIcon, null)
                Spacer(Modifier.width(4.dp))
                Text("Choose image")
            }
        }
        Spacer(Modifier.height(12.dp))
        Box(Modifier.fillMaxWidth().height(190.dp).clip(RoundedCornerShape(16.dp)).background(Color.White).border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(16.dp))) {
            Column(Modifier.align(Alignment.BottomCenter).padding(horizontal = 24.dp).padding(bottom = 14.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Box(Modifier.fillMaxWidth().height(1.dp).background(Color.Gray.copy(alpha = 0.5f)))
                Text("Sign above the line", style = MaterialTheme.typography.labelSmall, color = Color.Gray, modifier = Modifier.padding(top = 4.dp))
            }
            Canvas(
                Modifier.fillMaxSize().pointerInput(Unit) {
                    fun drawn(at: Offset): Offset {
                        val middle = Offset(size.width / 2f, size.height / 2f)
                        return (Offset(at.x.coerceIn(0f, size.width.toFloat()), at.y.coerceIn(0f, size.height.toFloat())) - middle) / shownAt(size.width.toFloat())
                    }
                    detectStrokes(
                        onStart = {
                            drawnOn = if (strokes.isEmpty()) size.width.toFloat() else maxOf(drawnOn, size.width.toFloat())
                            strokes.add(listOf(drawn(it)))
                        },
                        onMove = { to -> strokes.lastOrNull()?.let { strokes[strokes.lastIndex] = it + drawn(to) } },
                        onDrop = { strokes.removeLastOrNull() }
                    )
                }.semantics { contentDescription = if (kind == SignatureKind.Initials) "Initials pad" else "Signature pad" }
            ) {
                val shown = shownAt(size.width)
                for (points in strokes) {
                    val path = Path().apply {
                        points.map { center + it * shown }.forEachIndexed { i, p -> if (i == 0) moveTo(p.x, p.y) else lineTo(p.x, p.y) }
                        points.singleOrNull()?.let { center + it * shown }?.let { lineTo(it.x + 0.5f, it.y) }
                    }
                    drawPath(path, ink, style = Stroke(7f * shown, cap = StrokeCap.Round, join = StrokeJoin.Round))
                }
            }
        }
        Row(Modifier.padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            FilterChip(selected = !blue, onClick = { blue = false }, label = { Text("Black") })
            Spacer(Modifier.width(8.dp))
            FilterChip(selected = blue, onClick = { blue = true }, label = { Text("Blue") })
            Spacer(Modifier.weight(1f))
            TextButton(enabled = strokes.isNotEmpty(), onClick = { strokes.clear() }) { Text("Clear") }
        }
        if (showSave) Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.clickable { keep = !keep }) {
            Checkbox(checked = keep, onCheckedChange = { keep = it })
            Text("Save for next time")
        }
        SignatureImageError(error)
      }
        Spacer(Modifier.height(6.dp))
        Button(enabled = strokes.isNotEmpty(), onClick = { signatureBitmap(strokes, ink.toArgb())?.let { onUse(it, keep) } }, modifier = Modifier.fillMaxWidth()) { Text(action) }
    }
}

/** Renders the strokes onto a transparent bitmap cropped to the ink, at twice the drawn size. */
private fun signatureBitmap(strokes: List<List<Offset>>, argb: Int): Bitmap? {
    val points = strokes.flatten()
    if (points.isEmpty()) return null
    val scale = 2f
    val margin = 12f
    val left = points.minOf { it.x } - margin
    val top = points.minOf { it.y } - margin
    val width = ((points.maxOf { it.x } + margin - left) * scale).toInt().coerceAtLeast(1)
    val height = ((points.maxOf { it.y } + margin - top) * scale).toInt().coerceAtLeast(1)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = argb
        style = Paint.Style.STROKE
        strokeWidth = 7f * scale
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    return Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).also { bitmap ->
        val canvas = android.graphics.Canvas(bitmap)
        for (stroke in strokes) {
            val path = android.graphics.Path()
            stroke.forEachIndexed { i, p ->
                val x = (p.x - left) * scale
                val y = (p.y - top) * scale
                if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            if (stroke.size == 1) path.lineTo((stroke[0].x - left) * scale + 0.5f, (stroke[0].y - top) * scale)
            canvas.drawPath(path, paint)
        }
    }
}

// endregion
