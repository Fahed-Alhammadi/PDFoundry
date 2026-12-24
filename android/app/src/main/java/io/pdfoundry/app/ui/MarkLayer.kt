package io.pdfoundry.app.ui

import android.graphics.RectF
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.outlined.ChatBubbleOutline
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.data.MarkInfo
import io.pdfoundry.app.data.MarkKind
import kotlin.math.roundToInt

/** How a mark is named to the user (and to TalkBack). */
fun MarkKind.label(): String = when (this) {
    MarkKind.Highlight -> "Highlight"
    MarkKind.Underline -> "Underline"
    MarkKind.Strikethrough -> "Strikethrough"
    MarkKind.Ink -> "Drawing"
    MarkKind.Stamp -> "Stamp"
    MarkKind.FreeText -> "Text"
    MarkKind.Rectangle -> "Rectangle"
    MarkKind.Ellipse -> "Ellipse"
    MarkKind.Line -> "Line"
    MarkKind.Arrow -> "Arrow"
    MarkKind.Comment -> "Comment"
    MarkKind.Other -> "Mark"
}

private fun MarkInfo.label() = if (typed != null) MarkKind.FreeText.label() else kind.label()

/**
 * Lets the marks on one page be tapped to select them. A selected mark gets a box with corner handles
 * (when it can be moved) and a small menu: Delete, Open for a comment, and Edit for typed text. Dragging inside the box moves
 * it, a corner resizes it (stamps keep their shape); the change is applied when the finger lifts.
 * Tapping anywhere else on the page deselects. Only the marks themselves take taps, so form fields and
 * scrolling work as before.
 */
@Composable
fun MarkLayer(
    marks: List<MarkInfo>,
    selected: MarkInfo?,
    enabled: Boolean,
    onSelect: (MarkInfo) -> Unit,
    onDeselect: () -> Unit,
    onMove: (RectF) -> Unit,
    onDelete: () -> Unit,
    onOpen: (MarkInfo) -> Unit,
    onEdit: (MarkInfo) -> Unit = {}
) {
    if (!enabled || (marks.isEmpty() && selected == null)) return
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val w = constraints.maxWidth.toFloat()
        val h = constraints.maxHeight.toFloat()
        val density = LocalDensity.current
        val minTarget = with(density) { 28.dp.toPx() }
        if (selected != null) {
            Box(Modifier.fillMaxSize().pointerInput(selected.id) { detectTapGestures { onDeselect() } })
        }
        for (mark in marks) {
            if (mark.id == selected?.id) continue
            // At least a finger's width, centred on the mark, so thin lines can be tapped.
            val width = maxOf(mark.rect.width() * w, minTarget)
            val height = maxOf(mark.rect.height() * h, minTarget)
            val left = mark.rect.centerX() * w - width / 2
            val top = mark.rect.centerY() * h - height / 2
            Box(
                Modifier.offset { IntOffset(left.roundToInt(), top.roundToInt()) }
                    .size(with(density) { width.toDp() }, with(density) { height.toDp() })
                    .clickable(interactionSource = null, indication = null, onClickLabel = "Select ${mark.label().lowercase()}") {
                        onSelect(mark)
                        if (mark.kind == MarkKind.Comment) onOpen(mark)
                    }
                    .semantics { contentDescription = mark.label() }
            )
        }
        if (selected != null) SelectedMark(selected, w, h, onMove, onDelete, onOpen, onEdit)
    }
}

internal enum class Corner { TopLeft, TopRight, BottomLeft, BottomRight }

@Composable
private fun SelectedMark(mark: MarkInfo, w: Float, h: Float, onMove: (RectF) -> Unit, onDelete: () -> Unit, onOpen: (MarkInfo) -> Unit, onEdit: (MarkInfo) -> Unit) {
    val density = LocalDensity.current
    // The rect while a finger moves it; applied when the finger lifts.
    var live by remember(mark) { mutableStateOf(RectF(mark.rect)) }
    // The page's size now: a drag may start after a zoom or a rotation, or go on through one.
    val page by rememberUpdatedState(Offset(w, h))
    val accent = MaterialTheme.colorScheme.primary
    val keepShape = mark.kind == MarkKind.Stamp || mark.kind == MarkKind.FreeText
    val resizable = mark.movable && mark.kind != MarkKind.Comment
    val left = live.left * w
    val top = live.top * h
    val width = live.width() * w
    val height = live.height() * h

    // A small mark (a line of text, a check) can still be held: the handles move out of the way of the finger.
    val handle = 26.dp // round and this size even on a tiny mark (requiredSize below)
    val handlePx = with(density) { handle.toPx() }
    val reach = with(density) { 32.dp.toPx() }
    val growX = ((reach - width) / 2).coerceAtLeast(0f)
    val growY = ((reach - height) / 2).coerceAtLeast(0f)
    val outX = if (width < 2 * handlePx) growX + handlePx / 2 else 0f
    val outY = if (height < 2 * handlePx) growY + handlePx / 2 else 0f

    Box(
        Modifier.offset { IntOffset(left.roundToInt(), top.roundToInt()) }
            .size(with(density) { width.toDp() }, with(density) { height.toDp() })
            .border(2.dp, accent)
    )
    Box(
        Modifier.offset { IntOffset((left - growX).roundToInt(), (top - growY).roundToInt()) }
            .size(with(density) { (width + 2 * growX).toDp() }, with(density) { (height + 2 * growY).toDp() })
            .then(
                if (mark.movable) Modifier.pointerInput(mark) {
                    detectDragGestures(
                        onDragEnd = { onMove(RectF(live)) },
                        onDrag = { change, drag ->
                            change.consume()
                            val dx = (drag.x / page.x).coerceIn(-live.left, 1f - live.right)
                            val dy = (drag.y / page.y).coerceIn(-live.top, 1f - live.bottom)
                            live = RectF(live.left + dx, live.top + dy, live.right + dx, live.bottom + dy)
                        }
                    )
                } else Modifier
            )
            .semantics { contentDescription = "Selected ${mark.label().lowercase()}" + if (mark.movable) ". Drag to move." else "" }
    )
    if (resizable) {
        for (corner in Corner.entries) {
            val x = if (corner == Corner.TopLeft || corner == Corner.BottomLeft) left - outX else left + width + outX
            val y = if (corner == Corner.TopLeft || corner == Corner.TopRight) top - outY else top + height + outY
            Box(
                Modifier.offset { IntOffset((x - handlePx / 2).roundToInt(), (y - handlePx / 2).roundToInt()) }
                    .requiredSize(handle).clip(CircleShape).background(Color.White).border(3.dp, accent, CircleShape)
                    .pointerInput(mark, corner) {
                        detectDragGestures(
                            onDragEnd = { onMove(RectF(live)) },
                            onDrag = { change, drag ->
                                change.consume()
                                live = resized(live, corner, drag.x / page.x, drag.y / page.y, keepShape)
                            }
                        )
                    }
                    .semantics { contentDescription = "Resize" }
            )
        }
    }
    // The menu sits above the mark (below it when there is no room above), always fully on the page.
    var menuSize by remember { mutableStateOf(IntSize(with(density) { 180.dp.roundToPx() }, with(density) { 48.dp.roundToPx() })) }
    val gap = with(density) { 14.dp.toPx() } + if (resizable) outY else 0f
    Surface(
        shape = RoundedCornerShape(12.dp),
        tonalElevation = 6.dp,
        shadowElevation = 4.dp,
        modifier = Modifier
            .onSizeChanged { menuSize = it }
            .offset { menuPosition(left, top, left + width, top + height, menuSize.width.toFloat(), menuSize.height.toFloat(), w, h, gap) }
    ) {
        Row(Modifier.padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            if (mark.kind == MarkKind.Comment) {
                TextButton(onClick = { onOpen(mark) }) {
                    Icon(Icons.Outlined.ChatBubbleOutline, null, Modifier.size(18.dp))
                    Text("Open", Modifier.padding(start = 6.dp))
                }
            }
            if (mark.typed != null) {
                TextButton(onClick = { onEdit(mark) }) {
                    Icon(Icons.Filled.Edit, null, Modifier.size(18.dp))
                    Text("Edit", Modifier.padding(start = 6.dp))
                }
            }
            TextButton(onClick = onDelete) {
                Icon(Icons.Filled.Delete, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.error)
                Text("Delete", Modifier.padding(start = 6.dp), color = MaterialTheme.colorScheme.error)
            }
        }
    }
}

/**
 * Where a mark's menu goes, in pixels of the page (areaW × areaH): above the mark ([left], [top],
 * [right], [bottom]) with [gap] between, below it when it doesn't fit above, inside the page's top when
 * it fits neither; lined up with the mark's left edge, and moved in so it never runs off any edge.
 */
fun menuPosition(left: Float, top: Float, right: Float, bottom: Float, menuW: Float, menuH: Float, areaW: Float, areaH: Float, gap: Float): IntOffset {
    val y = when {
        top - gap - menuH >= 0f -> top - gap - menuH
        bottom + gap + menuH <= areaH -> bottom + gap
        else -> 0f
    }
    val x = left.coerceAtMost(areaW - menuW).coerceAtLeast(0f)
    return IntOffset(x.roundToInt(), y.coerceIn(0f, (areaH - menuH).coerceAtLeast(0f)).roundToInt())
}

/**
 * [rect] with [corner] dragged by ([dx], [dy]) (page fractions). With [keepShape], the rect keeps its
 * proportions (the larger of the two movements wins).
 * Never smaller than 2% of the page (a mark that is already smaller may keep its size), never off the page.
 */
internal fun resized(rect: RectF, corner: Corner, dx: Float, dy: Float, keepShape: Boolean): RectF {
    val min = minOf(0.02f, rect.width(), rect.height())
    var l = rect.left; var t = rect.top; var r = rect.right; var b = rect.bottom
    when (corner) {
        Corner.TopLeft -> { l += dx; t += dy }
        Corner.TopRight -> { r += dx; t += dy }
        Corner.BottomLeft -> { l += dx; b += dy }
        Corner.BottomRight -> { r += dx; b += dy }
    }
    if (keepShape && rect.width() > 0f && rect.height() > 0f) {
        // Scale both sides by the same factor, anchored at the opposite corner.
        val scale = maxOf((r - l) / rect.width(), (b - t) / rect.height()).coerceAtLeast(min / minOf(rect.width(), rect.height()))
        val nw = rect.width() * scale
        val nh = rect.height() * scale
        when (corner) {
            Corner.TopLeft -> { l = rect.right - nw; t = rect.bottom - nh; r = rect.right; b = rect.bottom }
            Corner.TopRight -> { l = rect.left; t = rect.bottom - nh; r = rect.left + nw; b = rect.bottom }
            Corner.BottomLeft -> { l = rect.right - nw; t = rect.top; r = rect.right; b = rect.top + nh }
            Corner.BottomRight -> { l = rect.left; t = rect.top; r = rect.left + nw; b = rect.top + nh }
        }
        if (l < 0f || t < 0f || r > 1f || b > 1f) return rect
        return RectF(l, t, r, b)
    }
    if (r - l < min) { if (corner == Corner.TopLeft || corner == Corner.BottomLeft) l = r - min else r = l + min }
    if (b - t < min) { if (corner == Corner.TopLeft || corner == Corner.TopRight) t = b - min else b = t + min }
    return RectF(l.coerceAtLeast(0f), t.coerceAtLeast(0f), r.coerceAtMost(1f), b.coerceAtMost(1f))
}
