package io.pdfoundry.app

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PointF
import android.graphics.RectF
import android.graphics.pdf.PdfDocument
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.pdfoundry.app.data.InkStroke
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfItem
import io.pdfoundry.app.data.SignatureStore
import io.pdfoundry.app.data.TextMark
import io.pdfoundry.app.ui.EditMode
import io.pdfoundry.app.ui.EditorView
import io.pdfoundry.app.ui.MergeDialog
import io.pdfoundry.app.ui.PageEditor
import io.pdfoundry.app.ui.PageList
import io.pdfoundry.app.ui.ReaderScreen
import io.pdfoundry.app.ui.ReaderState
import io.pdfoundry.app.ui.ReaderZoom
import io.pdfoundry.app.ui.SignaturePad
import io.pdfoundry.app.ui.ViewStart
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Zooming in the reader and in the tools, and the dialogs that must stay whole on a small screen. */
@RunWith(AndroidJUnit4::class)
class EditorZoomTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File
    private lateinit var scope: CoroutineScope
    private var state: ReaderState? = null
    private var screen: Screen? = null

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "zoom-test-${System.nanoTime()}").apply { mkdirs() }
        scope = CoroutineScope(Dispatchers.Default)
    }

    @After
    fun tearDown() {
        screen?.close()
        state?.close()
        scope.cancel()
        folder.deleteRecursively()
    }

    private fun makePdf(name: String, pages: Int = 3): File {
        val document = PdfDocument()
        repeat(pages) { index ->
            val page = document.startPage(PdfDocument.PageInfo.Builder(600, 800, index + 1).create())
            page.canvas.drawText("Alpha Beta Gamma", 72f, 96f, Paint().apply { textSize = 24f })
            document.finishPage(page)
        }
        return File(folder, "$name.pdf").also { file -> file.outputStream().use { document.writeTo(it) }; document.close() }
    }

    private fun open(file: File = makePdf("Doc")): ReaderState {
        val opened = ReaderState(context.applicationContext, file, scope).also { state = it }
        opened.open()
        val deadline = System.currentTimeMillis() + 15_000
        while (opened.source == null && System.currentTimeMillis() < deadline) Thread.sleep(20)
        return opened
    }

    private fun onMain(work: () -> Unit) = InstrumentationRegistry.getInstrumentation().runOnMainSync(work)

    @Test
    fun theSpotUnderTheFingersStaysThere() {
        val area = Size(1000f, 1600f)
        val fit = Size(1000f, 1400f)
        val at = Offset(300f, 900f)
        val before = EditorView()
        val after = before.pinched(area, fit, at, Offset.Zero, 2f)
        fun spot(view: EditorView) = view.page(area, fit).let { Offset((at.x - it.left) / it.width, (at.y - it.top) / it.height) }

        assertEquals(2f, after.zoom, 0.001f)
        assertEquals(spot(before).x, spot(after).x, 0.001f)
        assertEquals(spot(before).y, spot(after).y, 0.001f)
        // No empty edge, however far it is pushed; and the whole page again at the end.
        val pushed = after.pinched(area, fit, at, Offset(5000f, 5000f), 1f).page(area, fit)
        assertEquals(0f, pushed.left, 0.01f)
        assertEquals(0f, pushed.top, 0.01f)
        assertEquals(1f, after.pinched(area, fit, at, Offset.Zero, 0.1f).zoom, 0f)
        // Opened from a zoomed reader: the same spot in the middle, at the same size.
        val opened = EditorView.from(ViewStart(3000f, 0.4f, 0.6f), area, fit).page(area, fit)
        assertEquals(3000f, opened.width, 0.1f)
        assertEquals(500f, opened.left + 0.4f * opened.width, 0.5f)
    }

    @Test
    fun pinchingWhileDrawingZoomsAndDrawsNothing() {
        val state = open()
        val mode = EditMode.Ink(highlighter = false)
        onMain { state.begin(mode, 0) }
        var inked: List<InkStroke>? = null
        val screen = Screen { PageEditor(state, 0, mode, onCancel = { }, onInk = { inked = it }, onPlace = { _, _ -> }) }.also { screen = it }
        val page = screen.bounds("Page. Draw")
        val x = page.left + page.width() * 0.4f
        val y = page.top + page.height() * 0.5f

        screen.pinch(x, y, 100f, 220f)
        // A line from the middle of the pinch: on the page it is shorter now.
        screen.drag(PointF(x, y), 200f, 0f)
        screen.tap("Done")

        val points = inked!!.single().points
        assertEquals("the pinch is not a stroke, and the spot stayed under the fingers", 0.4f, points.first().x, 0.02f)
        assertEquals(0.5f, points.first().y, 0.02f)
        assertEquals(200f / (page.width() * 2.2f), points.last().x - points.first().x, 0.02f)
    }

    @Test
    fun theReaderZoomsAroundTheFingers() {
        val state = open()
        val list = LazyListState()
        val zoom = ReaderZoom(list) { _, width -> width * 800 / 600 }
        val screen = Screen { PageList(state, state.source!!, list, zoom, { }, { }) }.also { screen = it }
        val at = PointF(700f, 900f)
        /** The page at [at], and where on it. */
        fun spot(): Triple<Int, Float, Float> {
            val y = at.y + list.layoutInfo.viewportStartOffset
            val item = list.layoutInfo.visibleItemsInfo.last { it.offset <= y }
            return Triple(item.index, (zoom.x + at.x) / (zoom.width * zoom.zoom), (y - item.offset) / item.size)
        }
        val before = spot()

        screen.pinch(at.x, at.y, 100f, 200f)

        assertEquals(2f, zoom.zoom, 0.15f)
        assertEquals(before.first, spot().first)
        assertEquals(before.second, spot().second, 0.02f)
        assertEquals(before.third, spot().third, 0.02f)

        // One finger still scrolls both ways.
        val x = zoom.x
        screen.drag(at, -200f, 0f)
        assertTrue("sideways", zoom.x > x)
        // Double-tap goes back to the whole width, and in again.
        fun doubleTap() {
            screen.doubleTap(at.x, at.y)
            Thread.sleep(800)
        }
        doubleTap()
        assertEquals(1f, zoom.zoom, 0.001f)
        doubleTap()
        assertEquals(ReaderZoom.DOUBLE_TAP, zoom.zoom, 0.001f)
    }

    @Test
    fun aFloatingBarCoversOnlyItsPartOfThePages() {
        val state = open()
        val list = LazyListState()
        val zoom = ReaderZoom(list) { _, width -> width * 800 / 600 }
        val bar = 300.dp
        val screen = Screen { PageList(state, state.source!!, list, zoom, { }, { }, covered = bar) }.also { screen = it }
        val covered = bar.value * context.resources.displayMetrics.density
        val window = list.layoutInfo.viewportSize.height
        fun page(index: Int) = list.layoutInfo.visibleItemsInfo.first { it.index == index }
        val top = -list.layoutInfo.viewportStartOffset

        // The edge between the pages is above the window's middle, and below the middle of what can be seen of it.
        val edge = window / 2 - covered / 4
        onMain { list.requestScrollToItem(0, (top + page(0).size - edge).toInt()) }
        screen.settle()
        assertEquals(edge, page(0).offset + page(0).size.toFloat() + top, 2f)
        onMain { zoom.scrolled() }
        assertEquals("the page that most of the part above the bar shows", 0, zoom.currentPage)

        // The end of the document can be scrolled above the bar.
        repeat(6) { screen.drag(PointF(500f, window * 0.6f), 0f, -window * 0.5f) }
        val end = page(state.source!!.pageCount - 1)
        val bottom = end.offset + end.size + top
        assertTrue("the last page ends at $bottom, the bar starts at ${window - covered}", bottom <= window - covered)
        assertEquals(state.source!!.pageCount - 1, zoom.currentPage)
    }

    @Test
    fun highlightStaysOpenUntilDone() {
        val state = open()
        val mode = EditMode.TextMark(TextMark.Highlight, Color.argb(128, 255, 204, 0))
        onMain { state.begin(mode, 0) }
        var left = false
        val screen = Screen {
            PageEditor(state, 0, mode, onCancel = { left = true }, onInk = { }, onPlace = { _, _ -> }, onMarkText = { areas -> state.markText(areas.map { it.rect }, mode.mark, mode.argb) })
        }.also { screen = it }
        val page = screen.bounds("Page text.")
        fun tapWord(index: Int) = PdfEngine.words(state.file, 0)[index].rect.let { screen.tap(page.left + it.centerX() * page.width(), page.top + it.centerY() * page.height()) }

        tapWord(0)
        tapWord(2)
        kotlinx.coroutines.runBlocking { state.saved() }

        assertEquals(2, PdfEngine.marks(state.file, 0).size)
        assertEquals(mode, state.editMode)
        assertNotNull("the colours are in the tool", screen.find("Green"))
        screen.tap("Done")
        assertTrue(left)
    }

    @Test
    fun theSettingsPadOnlySaves() {
        val screen = Screen { SignaturePad(action = "Save signature", showSave = false, onUse = { _, _ -> }) }.also { screen = it }

        assertNotNull(screen.find("Save signature"))
        assertNull(screen.find("Save for next time", wait = 300))
        assertNull(screen.find("Use signature", wait = 300))
    }

    @Test
    fun mergingManyDocumentsSidewaysHidesNothing() {
        val items = (1..12).map { PdfItem(makePdf("Report $it", 1), pages = 1, size = 1, modified = 1, locked = false) }
        val screen = Screen { MergeDialog(items, onDismiss = { }) { _, _, _ -> } }.also { screen = it }
        screen.rotate(android.app.UiAutomation.ROTATION_FREEZE_90)

        val density = context.resources.displayMetrics.density
        assertTrue("the switch's words", screen.bounds("Delete originals after merging").height() >= 14 * density)
        assertTrue(screen.bounds("Cancel").height() >= 14 * density)
        var tries = 0
        while (screen.find("Report 12", wait = 300) == null && tries++ < 20) {
            val row = screen.bounds("Report ")
            screen.drag(PointF(row.exactCenterX(), row.exactCenterY()), 0f, -150f)
        }
        assertNotNull("the last document can be reached", screen.find("Report 12"))
        assertNotNull(screen.find("Delete originals after merging"))
    }

    @Test
    fun theKeyboardSidewaysLeavesTheButtons() {
        val items = (1..4).map { PdfItem(makePdf("Report $it", 1), pages = 1, size = 1, modified = 1, locked = false) }
        val screen = Screen { MergeDialog(items, onDismiss = { }) { _, _, _ -> } }.also { screen = it }
        screen.rotate(android.app.UiAutomation.ROTATION_FREEZE_90)
        screen.tap("Merged Document")
        Thread.sleep(1500)

        val density = context.resources.displayMetrics.density
        assertTrue(screen.bounds("Cancel").height() >= 14 * density)
        assertTrue("the field being typed in", screen.bounds("Merged Document").height() >= 14 * density)
    }

    @Test
    fun theKeyboardUnlocksADocument() {
        val open = makePdf("Open")
        val file = File(folder, "Locked.pdf")
        PdfEngine.protect(open, "pw", file)
        val screen = Screen { ReaderScreen(file, onBack = { }) }.also { screen = it }
        assertNotNull(screen.find("This document is locked"))

        // The field has the focus already.
        screen.shell("input text no")
        screen.shell("input keyevent 66")
        assertNotNull(screen.find("That password didn't work."))
        screen.shell("input text pw")
        // The keyboard may still be moving the button.
        var tries = 0
        while (screen.find("Hide password", wait = 500) == null && tries++ < 5) screen.tap("Show password")
        screen.bounds("pw")
        screen.shell("input keyevent 66")
        assertNotNull("Enter did not unlock it", screen.find("1 of 3"))
    }

    @Test
    fun aFileThatCannotBeReadIsNotAWrongPassword() {
        val file = File(folder, "Locked.pdf")
        PdfEngine.protect(makePdf("Open"), "pw", file)
        val state = ReaderState(context.applicationContext, file, scope).also { state = it }
        state.open()
        val deadline = System.currentTimeMillis() + 15_000
        while (!state.locked && System.currentTimeMillis() < deadline) Thread.sleep(20)
        file.delete()
        var problem: String? = null

        state.unlock("pw") { problem = it }

        while (problem == null && System.currentTimeMillis() < deadline) Thread.sleep(20)
        assertEquals(io.pdfoundry.app.ui.OpenProblem, problem)
    }

    @Test
    fun aDeletedSignatureCanBeBroughtBack() {
        val store = SignatureStore(context, "saved", root = folder)
        store.add(Bitmap.createBitmap(20, 10, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.BLUE) })
        val signature = store.signatures.single()

        store.delete(signature)
        assertTrue(store.signatures.isEmpty())
        store.undoDelete()
        assertEquals(signature.file, store.signatures.single().file)

        store.delete(store.signatures.single())
        store.forgetDeleted()
        store.undoDelete()
        assertTrue(store.signatures.isEmpty())
        assertTrue("nothing is left on the device", File(folder, "saved").listFiles()!!.isEmpty())
    }

    /** The line under "Alpha" is drawn upright, and the phone turned before Done. */
    @Test
    fun aDrawingStaysInPlaceWhenThePhoneTurns() {
        val state = open()
        val mode = EditMode.Ink(highlighter = false)
        onMain { state.begin(mode, 0) }
        var inked: List<InkStroke>? = null
        val screen = Screen { PageEditor(state, 0, mode, onCancel = { }, onInk = { inked = it }, onPlace = { _, _ -> }) }.also { screen = it }
        val page = screen.bounds("Page. Draw")
        screen.drag(PointF(page.left + page.width() * 0.2f, page.top + page.height() * 0.3f), page.width() * 0.4f, 0f)

        screen.rotate(android.app.UiAutomation.ROTATION_FREEZE_90)
        val sideways = screen.bounds("Page. Draw")
        screen.drag(PointF(sideways.left + sideways.width() * 0.2f, sideways.top + sideways.height() * 0.5f), sideways.width() * 0.4f, 0f)
        screen.tap("Done")

        inked!!.zip(listOf(0.3f, 0.5f)).forEach { (stroke, y) ->
            assertEquals(0.2f, stroke.points.first().x, 0.02f)
            assertEquals(0.6f, stroke.points.last().x, 0.02f)
            assertEquals(y, stroke.points.first().y, 0.02f)
        }
        assertEquals(2, inked!!.size)
    }

    @Test
    fun aPlacedItemStaysInPlaceWhenThePhoneTurns() {
        val state = open()
        val mode = EditMode.Place(Bitmap.createBitmap(200, 100, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.BLUE) }, "signature", width = 0.3f)
        onMain { state.begin(mode, 0) }
        var placed: android.graphics.RectF? = null
        val screen = Screen { PageEditor(state, 0, mode, onCancel = { }, onInk = { }, onPlace = { _, rect -> placed = rect }) }.also { screen = it }
        val item = screen.bounds("Item to place")
        screen.drag(PointF(item.exactCenterX(), item.exactCenterY()), 150f, 300f)
        val page = item.width() / 0.3f
        val at = screen.bounds("Item to place").let { (it.exactCenterX() - item.exactCenterX()) / page to (it.exactCenterY() - item.exactCenterY()) / (page * 800 / 600) }

        screen.rotate(android.app.UiAutomation.ROTATION_FREEZE_90)
        screen.tap("Place")

        assertEquals(0.5f + at.first, placed!!.centerX(), 0.02f)
        assertEquals(0.5f + at.second, placed!!.centerY(), 0.02f)
        assertEquals(0.3f, placed!!.width(), 0.001f)
    }

    @Test
    fun aSignatureDrawnSidewaysIsWholeUpright() {
        val screen = Screen { SignaturePad(onUse = { _, _ -> }) }.also { screen = it }
        screen.rotate(android.app.UiAutomation.ROTATION_FREEZE_90)
        val wide = screen.bounds("Signature pad")
        screen.drag(PointF(wide.left + 40f, wide.exactCenterY()), wide.width() - 80f, 0f)

        screen.rotate(android.app.UiAutomation.ROTATION_FREEZE_0)

        val pad = screen.bounds("Signature pad")
        assertTrue("the pad is no narrower", pad.width() < wide.width() * 0.8f)
        val shown = screen.picture()
        val ink = (pad.left until pad.right).filter { x -> Color.red(shown.getPixel(x, pad.centerY())) < 60 }
        assertTrue("nothing is shown", ink.isNotEmpty())
        // The line did not reach the edges of the pad, and doesn't now.
        assertTrue("cut off at the left: ${ink.first()} in $pad", ink.first() > pad.left + 5)
        assertTrue("cut off at the right: ${ink.last()} in $pad", ink.last() < pad.right - 5)
        assertTrue(ink.last() - ink.first() > pad.width() * 0.8f)
    }
}
