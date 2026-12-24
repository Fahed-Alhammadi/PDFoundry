package io.pdfoundry.app.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.widget.Toast
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitTouchSlopOrCancellation
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.drag
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.data.Edge
import io.pdfoundry.app.data.TextWord
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sign

/**
 * The words selected in the reader: holding a word selects it, and moving on (or dragging a handle) takes in the
 * words up to the finger. On one page, in the order the document writes them.
 */
@Stable
internal class TextPick(private val scope: CoroutineScope, private val load: suspend (page: Int) -> List<TextWord>) {
    var page by mutableIntStateOf(-1)
        private set
    private var words by mutableStateOf<List<TextWord>>(emptyList())
    private var anchor by mutableStateOf<Int?>(null)
    private var focus by mutableStateOf<Int?>(null)
    private var aspect = 1f

    /** The words of the page held last, so holding another word on it is quick. */
    private var known: Pair<Int, List<TextWord>>? = null
    private var loading: Job? = null
    private var finger: Offset? = null

    /** A finger is on a handle: the page must not take it for one that holds a word. */
    var onHandle = false

    val chosen: List<TextWord> get() = selectedWords(words, anchor, focus)
    val active: Boolean get() = anchor != null
    val areas: List<LineArea> get() = lineAreas(chosen, aspect)
    val text: String get() = readingText(chosen, aspect)

    /** Selects the word at ([x], [y]) (page fractions). [onNoText] when the page has no text at all. */
    fun start(page: Int, x: Float, y: Float, aspect: Float, onNoText: () -> Unit) {
        clear()
        loading = scope.launch {
            val found = known?.takeIf { it.first == page }?.second ?: load(page).also { known = page to it }
            if (found.isEmpty()) return@launch onNoText()
            val word = wordAt(found, x, y, aspect) ?: return@launch
            this@TextPick.page = page
            this@TextPick.aspect = aspect
            words = found
            anchor = word
            focus = word
            // The finger may have moved on while the words were read.
            finger?.let { drag(it.x, it.y) }
        }
    }

    /** The finger is at ([x], [y]) now. */
    fun drag(x: Float, y: Float) {
        finger = Offset(x, y)
        if (active) focus = nearestWord(words, x, y, aspect) ?: focus
    }

    /** A handle is grabbed: the other end stays. Returns the middle of the word at this end. */
    fun grab(first: Boolean): Offset {
        val from = min(anchor ?: 0, focus ?: 0)
        val to = max(anchor ?: 0, focus ?: 0)
        anchor = if (first) to else from
        focus = if (first) from else to
        return words[if (first) from else to].rect.let { Offset(it.centerX(), it.centerY()) }
    }

    fun clear() {
        loading?.cancel()
        finger = null
        anchor = null
        focus = null
    }

    /** The pages changed: what was read of them no longer holds. */
    fun forget() {
        clear()
        known = null
    }
}

/**
 * Holding a finger on the page, then moving it. [onHold] says whether the page takes it; then nothing below or
 * around it gets the rest of the gesture, so a link is not followed and the page does not scroll. [onEnd] hears
 * whether the finger was lifted, and not taken away by the system.
 */
internal suspend fun PointerInputScope.detectHold(onHold: (Offset) -> Boolean, onDrag: (Offset) -> Unit, onEnd: (lifted: Boolean) -> Unit = { }) = awaitEachGesture {
    val down = awaitFirstDown(requireUnconsumed = false)
    val ended = withTimeoutOrNull(viewConfiguration.longPressTimeoutMillis) {
        var held = true
        while (held) {
            val event = awaitPointerEvent()
            val finger = event.changes.singleOrNull()
            held = finger != null && finger.pressed && !finger.isConsumed && (finger.position - down.position).getDistance() <= viewConfiguration.touchSlop
        }
    }
    if (ended != null || !onHold(down.position)) return@awaitEachGesture
    var lifted = false
    try {
        while (!lifted) {
            val event = awaitPointerEvent(PointerEventPass.Initial)
            event.changes.forEach { it.consume() }
            event.changes.firstOrNull { it.id == down.id && it.pressed }?.let { onDrag(it.position) }
            lifted = event.changes.none { it.pressed }
        }
    } finally {
        onEnd(lifted)
    }
}

private val SelectionTint = Color(0x552F7CF6)

/** The selected words of a page, tinted, with a handle at each end. A tap anywhere on the page ends the selection. */
@Composable
internal fun TextPickLayer(pick: TextPick) {
    val areas = pick.areas
    val first = pick.chosen.firstOrNull() ?: return
    val last = pick.chosen.last()
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val page = Size(constraints.maxWidth.toFloat(), constraints.maxHeight.toFloat())
        Canvas(Modifier.fillMaxSize().pointerInput(pick) { detectTapGestures { pick.clear() } }.semantics { contentDescription = "Selected text: ${pick.text}" }) {
            for (area in areas) drawRect(SelectionTint, Offset(area.rect.left * size.width, area.rect.top * size.height), Size(area.rect.width() * size.width, area.rect.height() * size.height))
        }
        val places = with(LocalDensity.current) {
            listOf(first to true, last to false).map { (word, start) -> handlePlace(word, start, page, HandleTouch.toPx(), 10.dp.toPx()..18.dp.toPx()) }
        }
        Handle(pick, true, first, page, places)
        Handle(pick, false, last, page, places)
    }
}

/** Where a word starts or ends, at the side below it (page fractions). */
private fun corner(word: TextWord, start: Boolean): Offset {
    val rect = word.rect
    val near = start != word.text.any(::rightToLeft)
    return when (word.lower) {
        Edge.Bottom -> Offset(if (near) rect.left else rect.right, rect.bottom)
        Edge.Top -> Offset(if (near) rect.right else rect.left, rect.top)
        Edge.Left -> Offset(rect.left, if (near) rect.top else rect.bottom)
        Edge.Right -> Offset(rect.right, if (near) rect.bottom else rect.top)
    }
}

/** The part of a handle that takes the finger. */
private val HandleTouch = 48.dp

/** Where a handle lies on the page, in pixels: the part that takes the finger ([touch]) and the drop that is seen ([drop]). */
internal data class HandlePlace(val touch: Rect, val drop: Rect)

/**
 * The place of the handle at the start or the end of [word], on a page of [page] pixels. The drop hangs from the
 * word's corner, outside the selection, and is as large as the line (within [sizes]), so that on a small page it
 * leaves the next line readable. The two touch areas of one word never meet beyond its middle, and stay on the page.
 */
internal fun handlePlace(word: TextWord, start: Boolean, page: Size, touch: Float, sizes: ClosedFloatingPointRange<Float>): HandlePlace {
    val at = corner(word, start).let { Offset(it.x * page.width, it.y * page.height) }
    val across = word.lower == Edge.Bottom || word.lower == Edge.Top
    val width = word.rect.width() * page.width
    val height = word.rect.height() * page.height
    val size = (if (across) height else width).coerceIn(sizes)
    val x = sign(corner(word, start).x - word.rect.centerX())
    val y = sign(corner(word, start).y - word.rect.centerY())
    val inside = min((if (across) width else height) / 2, (touch - size) / 2)
    fun middle(from: Float, away: Float, along: Boolean, limit: Float) =
        (from + away * if (along) touch / 2 - inside else size / 2).coerceIn(touch / 2, max(touch / 2, limit - touch / 2))
    return HandlePlace(
        touch = Rect(Offset(middle(at.x, x, across, page.width), middle(at.y, y, !across, page.height)), touch / 2),
        drop = Rect(Offset(at.x + x * size / 2, at.y + y * size / 2), size / 2)
    )
}

/** One handle; [places] are those of both, the start's first. */
@Composable
private fun Handle(pick: TextPick, first: Boolean, word: TextWord, page: Size, places: List<HandlePlace>) {
    val place = places[if (first) 0 else 1]
    // Where they are and the page's size now: a drag may start after a zoom.
    val now by rememberUpdatedState(places)
    val area by rememberUpdatedState(page)
    val accent = MaterialTheme.colorScheme.primary
    val at = corner(word, first).let { Offset(it.x * page.width, it.y * page.height) }
    // On close lines the two areas lie over each other: the finger means the drop nearest to it.
    fun nearest(finger: Offset) = (finger + now[if (first) 0 else 1].touch.topLeft).let { point -> now.minBy { (it.drop.center - point).getDistance() } to point }
    Box(
        Modifier.offset { IntOffset(place.touch.left.roundToInt(), place.touch.top.roundToInt()) }
            .requiredSize(HandleTouch)
            // A drop with its tip at the end of the selection, like Android's own handles.
            .drawBehind {
                val drop = place.drop.translate(-place.touch.topLeft)
                val tip = at - place.touch.topLeft
                drawCircle(accent, drop.width / 2, drop.center)
                drawRect(accent, Offset(min(tip.x, drop.center.x), min(tip.y, drop.center.y)), Size(drop.width / 2, drop.height / 2))
            }
            // Beside the drop it is the page that is tapped, which ends the selection.
            .pointerInput(pick) { detectTapGestures { tap -> nearest(tap).let { (handle, point) -> if (point !in handle.drop) pick.clear() } } }
            .pointerInput(pick) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val start = nearest(down.position).first == now[0]
                    var finger = Offset.Zero
                    fun move(by: Offset) {
                        finger += Offset(by.x / area.width, by.y / area.height)
                        pick.drag(finger.x, finger.y)
                    }
                    pick.onHandle = true
                    try {
                        val moved = awaitTouchSlopOrCancellation(down.id) { change, over ->
                            change.consume()
                            finger = pick.grab(start)
                            move(over)
                        }
                        if (moved != null) drag(moved.id) { change ->
                            move(change.positionChange())
                            change.consume()
                        }
                    } finally {
                        pick.onHandle = false
                    }
                }
            }
            .semantics { contentDescription = if (first) "Start of the selection" else "End of the selection" }
    )
}

private fun rightToLeft(letter: Char) = letter.directionality.let { it == CharDirectionality.RIGHT_TO_LEFT || it == CharDirectionality.RIGHT_TO_LEFT_ARABIC }

/**
 * The words as text to copy: a space between words, a new line for each line. A PDF draws right-to-left text from
 * its left end, so its letters (and often its words) are put back in reading order.
 */
internal fun readingText(words: List<TextWord>, aspect: Float): String {
    val lines = mutableListOf<MutableList<TextWord>>()
    for (word in words) {
        val line = lines.lastOrNull()
        // One area for both: the same line, next to each other.
        if (line != null && lineAreas(listOf(line.last(), word), aspect).size == 1) line += word else lines += mutableListOf(word)
    }
    return lines.joinToString("\n") { line ->
        val drawn = line.joinToString(" ") { it.text }
        val leftToRight = line.first().rect.centerX() <= line.last().rect.centerX()
        val read = when {
            drawn.none(::rightToLeft) -> drawn
            leftToRight -> inReadingOrder(drawn)
            else -> line.joinToString(" ") { inReadingOrder(it.text) }
        }
        read.map { if (it in '\uFB00'..'\uFDFF' || it in '\uFE70'..'\uFEFF') java.text.Normalizer.normalize(it.toString(), java.text.Normalizer.Form.NFKC) else it.toString() }.joinToString("")
    }
}

/** Text as drawn from left to right, in the order it is read. */
private fun inReadingOrder(drawn: String): String {
    val bidi = java.text.Bidi(drawn, java.text.Bidi.DIRECTION_DEFAULT_LEFT_TO_RIGHT)
    if (bidi.isLeftToRight) return drawn
    val runs = (0 until bidi.runCount).toList().toTypedArray<Any>()
    java.text.Bidi.reorderVisually(ByteArray(runs.size) { bidi.getRunLevel(it).toByte() }, 0, runs, 0, runs.size)
    return runs.joinToString("") { run ->
        val part = drawn.substring(bidi.getRunStart(run as Int), bidi.getRunLimit(run))
        if (bidi.getRunLevel(run) % 2 == 0) part else part.reversed().map { mirrored[it] ?: it }.joinToString("")
    }
}

private val mirrored = "()[]{}<>«»".chunked(2).flatMap { listOf(it[0] to it[1], it[1] to it[0]) }.toMap()

/** Copies text from a document and says so (Android 13 and later say it themselves). */
internal fun Context.copyText(text: String) {
    val clipboard = getSystemService(ClipboardManager::class.java) ?: return
    clipboard.setPrimaryClip(ClipData.newPlainText("Text", text))
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) Toast.makeText(this, "Copied", Toast.LENGTH_SHORT).show()
}

internal fun Context.shareText(text: String) {
    startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), null))
}
