package io.pdfoundry.app.ui

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.lazy.LazyListLayoutInfo
import androidx.compose.foundation.lazy.LazyListState
import android.graphics.RectF
import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerInputScope
import kotlin.math.abs
import kotlin.math.roundToInt

/** What the reader showed when a tool was opened: how wide the page was, and the spot of it in the middle. */
data class ViewStart(val pageWidth: Float, val x: Float, val y: Float)

/**
 * The part of a page the editor shows. At [zoom] 1 the page fits; ([x], [y]) is the spot of the page, in
 * fractions, in the middle of the window. No pixels are kept, so it holds when the window changes size.
 */
internal data class EditorView(val zoom: Float = 1f, val x: Float = 0.5f, val y: Float = 0.5f) {
    /** Where the page is in a window of size [area], when it is [fit] large at zoom 1: no empty edge is shown. */
    fun page(area: Size, fit: Size): Rect {
        fun start(space: Float, length: Float, middle: Float) = if (length <= space) (space - length) / 2 else (space / 2 - middle * length).coerceIn(space - length, 0f)
        val size = fit * zoom
        return Rect(Offset(start(area.width, size.width, x), start(area.height, size.height, y)), size)
    }

    /** After a two-finger move: [factor] larger around [at], and moved by [pan]. */
    fun pinched(area: Size, fit: Size, at: Offset, pan: Offset, factor: Float): EditorView {
        val before = page(area, fit)
        val to = (zoom * factor).coerceIn(1f, maxZoom(area, fit))
        val corner = at + pan - (at - before.topLeft) * (to / zoom)
        val after = copy(zoom = to, x = (area.width / 2 - corner.x) / (fit.width * to), y = (area.height / 2 - corner.y) / (fit.height * to))
        // Kept as shown, so pushing against an edge is not made up for on the way back.
        val shown = after.page(area, fit)
        return after.copy(x = (area.width / 2 - shown.left) / shown.width, y = (area.height / 2 - shown.top) / shown.height)
    }

    companion object {
        /** Five times the window's width, however small the whole page is in it. */
        fun maxZoom(area: Size, fit: Size) = 5f * (area.width / fit.width).coerceAtLeast(1f)

        fun from(start: ViewStart?, area: Size, fit: Size): EditorView {
            val zoom = (start?.pageWidth ?: 0f) / fit.width
            // As good as the whole page: show all of it.
            if (start == null || zoom < 1.25f) return EditorView()
            return EditorView(zoom.coerceAtMost(maxZoom(area, fit)), start.x, start.y)
        }
    }
}

/**
 * Two fingers zoom and move; one finger is left to the tool below, which sees its gesture cancelled when a
 * second finger comes down. [onPinch] gets the middle of the fingers before the move, the move and the factor.
 */
internal suspend fun PointerInputScope.detectPinch(onPinch: (at: Offset, pan: Offset, factor: Float) -> Unit) = awaitEachGesture {
    awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
    var pinching = false
    do {
        val event = awaitPointerEvent(PointerEventPass.Initial)
        val fingers = event.changes.count { it.pressed }
        if (fingers >= 2) {
            pinching = true
            val at = event.calculateCentroid(useCurrent = false)
            if (at != Offset.Unspecified) onPinch(at, event.calculatePan(), event.calculateZoom())
        }
        // Until every finger is up: the last one to leave must not draw.
        if (pinching) event.changes.forEach { it.consume() }
    } while (event.changes.any { it.pressed })
}

/**
 * How far the reader is zoomed in, and how far it is moved sideways. Up and down is the list's own place, with
 * [currentPage] in it: [start] when the document opens. [pageHeight] is a page's height for a width.
 */
@Stable
internal class ReaderZoom(private val list: LazyListState, start: Int? = null, private val pageHeight: (index: Int, width: Float) -> Float) {
    /** The page gone to last, until the user scrolls: at the end of a document it may not reach the middle. */
    private var aimed by mutableStateOf(start)
    /** Goes there again, for a window of another size. */
    private var aim: () -> Unit = { start?.let { goTo(it) } }

    /** The page most of the screen is showing: edits go to this one. */
    val currentPage: Int by derivedStateOf {
        val info = list.layoutInfo
        val middle = middle(info)
        aimed?.let { if (info.totalItemsCount == 0) it else it.coerceAtMost(info.totalItemsCount - 1) } ?: info.visibleItemsInfo.minByOrNull { abs(it.offset + it.size / 2 - middle) }?.index ?: 0
    }

    /** What a floating bar covers at the bottom of the window. */
    private var covered by mutableFloatStateOf(0f)

    /** The middle of the part of the window that can be seen, on the list's own scale. */
    private fun middle(info: LazyListLayoutInfo) = (info.viewportStartOffset + info.viewportEndOffset - covered) / 2

    var zoom by mutableFloatStateOf(1f)
        private set
    /** Pixels scrolled to the right; below zero, the empty space left of pages narrower than the window. */
    var x by mutableFloatStateOf(0f)
        private set
    /** The window's width, which a page has at zoom 1. */
    var width by mutableFloatStateOf(0f)
        private set
    private var height = 0f
    /**
     * What was in the middle when the phone was turned, until the user moves the pages. A turn comes in steps (the bar at the
     * bottom gets its new height after the pages have their new width), and each step, and turning back, goes by this place.
     */
    private var kept: Pair<Int, Float>? = null

    // The spot under the fingers: a page, and fractions of it.
    private var page = 0
    private var spot = Offset.Zero

    /** [x] kept to the page; a page narrower than the window is in its middle. */
    private fun placed(x: Float) = (width * (zoom - 1)).let { room -> if (room <= 0f) room / 2 else x.coerceIn(0f, room) }

    /** The zoom at which all of page [index] is in the window; 1 when that is so at the window's width already. */
    private fun whole(index: Int) = if (width <= 0f || height <= 0f) 1f else (height / pageHeight(index, width)).coerceIn(MIN, 1f)

    /** The room for pages is [to] wide and [tall] high now. What was in the middle of the window stays there. */
    fun resize(to: Float, tall: Float = 0f, covered: Float = 0f) {
        if (to == width && tall == height && covered == this.covered) return
        val at = if (width > 0f) x * to / width else 0f
        val before = width * zoom
        val place = kept ?: middlePlace()
        width = to
        height = tall
        this.covered = covered
        zoom = zoom.coerceAtLeast(whole(currentPage))
        x = placed(at)
        // The list keeps its place in pixels, and the pages have another height now.
        val resized = width * zoom != before
        if (before == 0f || !resized && kept == null) return
        if (aimed != null) { if (resized) aim() } else if (place != null) {
            kept = place
            val (index, down) = place
            list.requestScrollToItem(index, (down * pageHeight(index, width * zoom) - height / 2).roundToInt())
        }
    }

    /** The page in the middle of the window and how far down it that is (a fraction); null at the very start, which stays. */
    private fun middlePlace(): Pair<Int, Float>? {
        if (list.firstVisibleItemIndex == 0 && list.firstVisibleItemScrollOffset == 0) return null
        val middle = middle(list.layoutInfo)
        val item = list.layoutInfo.visibleItemsInfo.lastOrNull { it.offset <= middle } ?: return null
        return item.index to ((middle - item.offset) / item.size).coerceIn(0f, 1f)
    }

    /** The user moved the pages. */
    fun scrolled() {
        aimed = null
        kept = null
    }

    /** Goes to page [index], [y] (a fraction) down from its top. */
    fun goTo(index: Int, y: Float = 0f) {
        kept = null
        aimed = index
        aim = { goTo(index, y) }
        list.requestScrollToItem(index, (y * pageHeight(index, width * zoom)).roundToInt())
    }

    /** Goes to page [index] with [area] (page fractions) in sight, a third down the window. */
    fun show(index: Int, area: RectF) {
        val page = width * zoom
        if (area.left * page < x || area.right * page > x + width) x = placed(area.centerX() * page - width / 2)
        aimed = index
        kept = null
        aim = { show(index, area) }
        list.requestScrollToItem(index, (area.top * pageHeight(index, page) - height / 3).roundToInt())
    }

    /** Remembers what is at [at] in the window, for [zoomTo]. */
    fun grab(at: Offset) {
        val info = list.layoutInfo
        val y = at.y + info.viewportStartOffset
        val item = info.visibleItemsInfo.lastOrNull { it.offset <= y } ?: info.visibleItemsInfo.firstOrNull() ?: return
        page = item.index
        spot = Offset((x + at.x) / (width * zoom), (y - item.offset) / item.size)
    }

    /** Zooms to [to] with the spot last grabbed at [at] in the window. */
    fun zoomTo(to: Float, at: Offset) {
        aimed = null
        kept = null
        zoom = to.coerceIn(whole(page), MAX)
        x = placed(spot.x * width * zoom - at.x)
        list.requestScrollToItem(page, (spot.y * pageHeight(page, width * zoom) - at.y - list.layoutInfo.viewportStartOffset).roundToInt())
    }

    /** Moves sideways with the finger; returns how much of [delta] was used. */
    fun pan(delta: Float): Float {
        val before = x
        x = placed(x - delta)
        return before - x
    }

    /** What is shown of page [index], to open a tool at the same place. */
    fun start(index: Int): ViewStart? {
        val info = list.layoutInfo
        val item = info.visibleItemsInfo.firstOrNull { it.index == index } ?: return null
        val middle = middle(info)
        return ViewStart(width * zoom, (x + width / 2) / (width * zoom), ((middle - item.offset) / item.size).coerceIn(0f, 1f))
    }

    companion object {
        const val MAX = 4f
        private const val MIN = 0.2f
        const val DOUBLE_TAP = 2.5f
    }
}

/** Pinching in the reader: what is under the fingers stays under them. */
internal suspend fun PointerInputScope.detectReaderPinch(view: ReaderZoom) = awaitEachGesture {
    awaitFirstDown(requireUnconsumed = false)
    var fingers = 0
    var pinched = false
    do {
        val event = awaitPointerEvent(PointerEventPass.Initial)
        // The middle and the zoom are worked out from the fingers that were down before this event too.
        val pressed = event.changes.count { it.pressed && it.previousPressed }
        if (pressed >= 2) {
            val at = event.calculateCentroid()
            if (at != Offset.Unspecified) {
                // A finger more or less moves the middle: start again from there.
                if (pressed != fingers) view.grab(at) else view.zoomTo(view.zoom * event.calculateZoom(), at)
            }
            pinched = true
        }
        // Until every finger is up: the last one to leave must not scroll.
        if (pinched) event.changes.forEach { it.consume() }
        fingers = pressed
    } while (event.changes.any { it.pressed })
}
