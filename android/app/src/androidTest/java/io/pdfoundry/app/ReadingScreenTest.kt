package io.pdfoundry.app

import android.app.UiAutomation
import android.content.ClipboardManager
import android.graphics.PointF
import android.graphics.Rect
import android.view.accessibility.AccessibilityNodeInfo
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.requiredWidth
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.interactive.action.PDActionURI
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationLink
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageXYZDestination
import com.tom_roush.pdfbox.text.PDFTextStripper
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.Settings
import io.pdfoundry.app.ui.ModeBar
import io.pdfoundry.app.ui.ReaderScreen
import io.pdfoundry.app.ui.ToolMode
import java.io.File
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Finding one's way in the app and in a document, with real touches. */
@RunWith(AndroidJUnit4::class)
class ReadingScreenTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val store get() = context.app.store
    private val made = mutableListOf<File>()
    private var screen: Screen? = null

    @Before
    fun setUp() {
        PdfEngine.init(context)
    }

    @After
    fun tearDown() {
        screen?.close()
        Thread.sleep(300)
        made.forEach { it.delete() }
        runBlocking { store.refresh() }
    }

    private fun document(name: String, pages: Int, size: PDRectangle = PDRectangle.LETTER, edit: (PDDocument) -> Unit = { }): File {
        val file = File(store.directory, "$name.pdf").also { made += it }
        PDDocument().use { document ->
            repeat(pages) { index ->
                val page = PDPage(size)
                document.addPage(page)
                PDPageContentStream(document, page).use { stream ->
                    stream.beginText()
                    stream.setFont(PDType1Font.HELVETICA, 24f)
                    stream.newLineAtOffset(72f, 120f)
                    stream.showText("Alpha Beta Gamma ${index + 1}")
                    stream.endText()
                }
            }
            edit(document)
            document.save(file)
        }
        return file
    }

    private fun reader(file: File) = Screen { ReaderScreen(file, onBack = { }) }.also { screen = it }

    /** The first number of each page's text, in the order of the pages. */
    private fun order(file: File) = PDDocument.load(file).use { document ->
        (1..document.numberOfPages).map { page -> PDFTextStripper().apply { startPage = page; endPage = page }.getText(document).trim().substringAfterLast(' ').toIntOrNull() }
    }

    private fun waitFor(what: String, condition: () -> Boolean) {
        val deadline = System.currentTimeMillis() + 10_000
        while (!condition()) {
            assertTrue(what, System.currentTimeMillis() < deadline)
            Thread.sleep(50)
        }
    }

    /** Where a word of the text line of the first page is on screen. */
    private fun Screen.word(file: File, text: String): PointF {
        val page = Rect().also { find("Page 1")!!.getBoundsInScreen(it) }
        val rect = PdfEngine.words(file, 0).first { it.text == text }.rect
        return PointF(page.left + rect.centerX() * page.width(), page.top + rect.centerY() * page.width() * 792 / 612)
    }

    @Test
    fun theCounterGoesToAPageAndTheDocumentReopensThere() {
        // Low pages: the last one can't reach the middle of the window.
        val file = document("Go to test", 30, PDRectangle(600f, 300f))
        reader(file).apply {
            tap("1 of 30")
            assertNotNull(find("Go to Page"))
            assertNotNull(find("1 to 30"))
            shell("input text 31")
            tap("Go")
            assertNotNull(find("There is no page 31. Enter a number from 1 to 30."))
            shell("input keyevent 67")
            shell("input keyevent 67")
            shell("input text 30")
            tap("Go")
            assertNotNull(find("30 of 30"))
            close()
        }

        reader(file).apply {
            assertNotNull("reopened at another page", find("30 of 30"))
            close()
        }
        // A page that is gone: the last one there is.
        PdfEngine.delete(file, (10 until 30).toList())
        assertNotNull(reader(file).find("10 of 10"))
    }

    @Test
    fun linksJumpOrAskFirst() {
        val file = document("Link test", 8) { document ->
            document.getPage(0).annotations = listOf(
                PDAnnotationLink().apply { rectangle = PDRectangle(72f, 600f, 300f, 60f); destination = PDPageXYZDestination().apply { page = document.getPage(5) } },
                PDAnnotationLink().apply { rectangle = PDRectangle(72f, 500f, 300f, 60f); action = PDActionURI().apply { uri = "https://example.com/a-page" } }
            )
        }
        val screen = reader(file)

        screen.tap("Link to https://example.com/a-page")
        assertNotNull(screen.find("Open this link?"))
        assertNotNull(screen.find("https://example.com/a-page"))
        screen.tap("Cancel")
        assertNotNull(screen.find("1 of 8"))
        screen.tap("Link to page 6")

        assertNotNull(screen.find("6 of 8"))
    }

    @Test
    fun heldWordsCanBeCopiedAndMarked() {
        val file = document("Copy test", 2) { document ->
            // A link on the first word: holding it selects, and does not follow the link.
            document.getPage(0).annotations = listOf(PDAnnotationLink().apply { rectangle = PDRectangle(72f, 115f, 60f, 25f); action = PDActionURI().apply { uri = "https://example.com" } })
        }
        val screen = reader(file)
        val alpha = screen.word(file, "Alpha")
        val gamma = screen.word(file, "Gamma")

        screen.hold(alpha)
        assertNotNull(screen.find("Selected text: Alpha"))
        assertTrue("the link was followed", screen.gone("Open this link?"))
        // A tap ends it.
        screen.tap(alpha.x, alpha.y - 400)
        assertTrue(screen.gone("Selected text"))

        screen.hold(gamma)
        screen.tap("Underline")
        waitFor("the word was not underlined") { PdfEngine.marks(file, 0).size == 1 }
        assertTrue(screen.gone("Selected text"))

        // Copying comes last: Android then shows what was copied, over the bar.
        screen.hold(alpha, dx = gamma.x - alpha.x)
        assertNotNull(screen.find("Selected text: Alpha Beta Gamma"))
        // The handle at the end takes a word back.
        val end = screen.bounds("End of the selection")
        screen.drag(PointF(end.exactCenterX(), end.exactCenterY()), -(gamma.x - alpha.x) / 2, 0f)
        assertNotNull(screen.find("Selected text: Alpha Beta"))
        screen.tap("Copy")
        var copied: String? = null
        InstrumentationRegistry.getInstrumentation().runOnMainSync { copied = context.getSystemService(ClipboardManager::class.java).primaryClip?.getItemAt(0)?.text?.toString() }
        assertEquals("Alpha Beta", copied)
    }

    @Test
    fun searchGoesFromMatchToMatch() {
        val file = document("Search test", 4)
        val screen = reader(file)
        screen.tap("Search in document")
        screen.shell("input text gam")
        screen.tap("Alpha Beta Gamma 2")

        assertNotNull(screen.find("Match 2 of 4"))
        assertNotNull(screen.find("2 of 4"))
        screen.tap("Next match")
        assertNotNull(screen.find("Match 3 of 4"))
        screen.quickTaps("Next match", 2)
        assertNotNull("after the last comes the first, and no quick tap is lost", screen.find("Match 1 of 4"))
        assertNotNull(screen.find("1 of 4"))
        screen.back()
        assertTrue(screen.gone("Match 1 of 4"))
        assertNotNull("Back ends the search, not the reading", screen.find("1 of 4"))
    }

    @Test
    fun aSearchCutShortDoesNotSpinForEver() {
        val screen = reader(document("Spinner test", 400))
        screen.tap("Search in document")
        screen.shell("input text zz")
        Thread.sleep(150)
        screen.shell("input keyevent 67")

        assertNotNull(screen.find("Type at least two letters."))
    }

    @Test
    fun aWholePageFitsALowWindow() {
        val file = document("Zoom test", 3)
        val screen = Screen { Box(Modifier.requiredSize(400.dp, 480.dp)) { ReaderScreen(file, onBack = { }) } }.also { screen = it }
        val before = screen.bounds("Page 1")

        repeat(3) { screen.pinch(before.exactCenterX(), before.exactCenterY(), 300f, 60f) }

        val after = screen.bounds("Page 1")
        assertTrue("$after is no smaller than $before", after.width() < before.width() * 0.8f)
        assertEquals("the whole page is in sight", after.width() * 792f / 612, after.height().toFloat(), 4f)
        assertEquals("in the middle", before.exactCenterX(), after.exactCenterX(), 3f)
    }

    @Test
    fun pagesAreDraggedOnceAndUndone() {
        val file = document("Drag test", 30)
        val screen = reader(file)
        screen.tap("Pages")
        val third = screen.bounds("Page 3")
        val first = screen.bounds("Page 1")

        screen.hold(PointF(third.exactCenterX(), third.exactCenterY()), first.exactCenterX() - third.exactCenterX(), first.exactCenterY() - third.exactCenterY())

        waitFor("the page was not moved: ${order(file)}") { order(file) == listOf(3, 1, 2) + (4..30) }
        assertNotNull("the page moved is the selected one", screen.find("Page 1, selected"))
        assertTrue("the pages scrolled instead", screen.bounds("Page 1, selected") == first)
        screen.tap("Undo")
        waitFor("Undo did not work here") { order(file) == (1..30).toList() }
        assertTrue(screen.gone("selected"))
    }

    @Test
    fun theSelectionStaysOnItsPages() {
        val file = document("Select test", 4)
        val screen = reader(file)
        screen.tap("Pages")
        screen.tap("Page 1")
        screen.tap("Page 3")
        screen.tap("Duplicate")
        waitFor("not duplicated") { order(file) == listOf(1, 1, 2, 3, 3, 4) }
        assertNotNull(screen.find("Page 4, selected"))

        screen.tap("Delete")
        screen.tap("Delete")

        waitFor("page 2 is gone: ${order(file)}") { order(file).size == 4 }
        assertEquals(listOf(1, 2, 3, 4), order(file))
        // Move to…: one change.
        screen.tap("Page 4")
        screen.tap("Move to…")
        screen.shell("input text 1")
        screen.tap("Move")
        waitFor("not moved") { order(file) == listOf(4, 1, 2, 3) }
        // Two quick taps open a page.
        val page = screen.bounds("Page 3")
        screen.doubleTap(page.exactCenterX(), page.exactCenterY())
        assertNotNull(screen.find("3 of 4"))
    }

    @Test
    fun theLibraryKeepsItsSearch() {
        document("Invoice reading test", 1)
        document("Other reading test", 1)
        runBlocking { store.refresh() }
        val screen = Screen().also { screen = it }

        screen.tap("Search documents")
        // The field has the focus.
        screen.shell("input text invoice")
        assertTrue(screen.gone("Other reading test"))
        screen.tap("Invoice reading test, 1 page")
        assertNotNull(screen.find("1 of 1"))
        screen.back()
        assertNotNull("the search is gone", screen.find("invoice"))
        assertTrue(screen.gone("Other reading test"))

        // Another tab and back; then Back ends the search, and the app is still there.
        screen.tap("Tools")
        assertNotNull(screen.find("Merge PDFs"))
        screen.back()
        assertNotNull(screen.find("invoice"))
        screen.back()
        assertNotNull(screen.find("Other reading test"))
    }

    @Test
    fun selectedDocumentsSaySo() {
        document("Aaa select test", 1)
        document("Bbb select test", 1)
        runBlocking { store.refresh() }
        val screen = Screen().also { screen = it }
        // The name is on an element of its own, inside the one that is tapped.
        fun card(name: String) = generateSequence(screen.find("$name, 1 page")) { it.parent }.first { it.isClickable }.also { it.refresh() }
        assertNotNull(card("Aaa select test").actionList.firstOrNull { it.id == AccessibilityNodeInfo.ACTION_LONG_CLICK && it.label == "Select" })

        val at = screen.bounds("Aaa select test, 1 page")
        screen.hold(PointF(at.exactCenterX(), at.exactCenterY()))

        // Compose says it as "ticked".
        assertTrue(card("Aaa select test").isChecked)
        assertTrue(card("Bbb select test").let { it.isCheckable && !it.isChecked })
    }

    /** The bar of [mode], [width] wide and with text [scale] times the standard size. */
    private fun bar(mode: ToolMode, width: Dp, scale: Float) = Screen {
        val density = LocalDensity.current
        CompositionLocalProvider(LocalDensity provides Density(density.density, scale)) {
            Box(Modifier.requiredWidth(width)) { ModeBar(mode, canUndo = true, canRedo = true, onMode = { }, onPages = { }, onUndo = { }, onTextMark = { _, _ -> }, onText = { }, onDraw = { }, onSignature = { }) }
        }
    }.also { screen = it }

    private val markupTools = listOf("Highlight", "Underline", "Strikethrough", "Text", "Draw", "Shapes", "Comment", "Redact", "Undo", "Redo")
    private val fillTools = listOf("Signature", "Initials", "Text", "Date", "Check", "Cross", "Undo", "Redo")
    private val pageTools = listOf("Rotate Left", "Rotate Right", "Move to…", "Crop", "Duplicate", "Extract", "Delete")

    /** The names of [tools] on each row of the bar, from the top. Every one is shown as text, not only read out. */
    private fun Screen.rows(tools: List<String>) = tools.onEach { assertEquals(it, find(it, wait = 1000)?.text?.toString()) }
        .groupBy { bounds(it).centerY() / 20 }.toSortedMap().values.toList()

    @Test
    fun everyMarkupToolIsOnScreen() {
        val screen = bar(ToolMode.Markup, 360.dp, 1f)

        assertEquals(listOf(listOf("Highlight", "Underline", "Strikethrough", "Text", "Undo"), listOf("Draw", "Shapes", "Comment", "Redact", "Redo")), screen.rows(markupTools))
        assertNotNull(screen.find("Close Markup", wait = 1000))
        assertTrue(screen.gone("More"))
    }

    @Test
    fun largeTextKeepsTheNamesOfTheTools() {
        assertEquals(2, bar(ToolMode.Markup, 360.dp, 2f).rows(markupTools).size)
    }

    @Test
    fun everyFillAndSignToolIsOnScreen() {
        val screen = bar(ToolMode.FillSign, 320.dp, 1f)

        assertEquals(listOf(listOf("Signature", "Initials", "Text", "Undo"), listOf("Date", "Check", "Cross", "Redo")), screen.rows(fillTools))
        assertNotNull(screen.find("Close Fill & Sign", wait = 1000))
        assertTrue(screen.gone("More"))
    }

    @Test
    fun largeTextKeepsTheNamesOfTheFillAndSignTools() {
        assertEquals(2, bar(ToolMode.FillSign, 360.dp, 2f).rows(fillTools).size)
    }

    @Test
    fun shapesKeepTheirColor() {
        val settings = context.app.settings
        val before = settings.shapeColor
        try {
            settings.updateShapeColor(0)
            val screen = reader(document("Shape color test", 1))
            screen.tap("Markup")
            screen.tap("Shapes")
            screen.tap("Blue")
            screen.tap("Rectangle")
            screen.tap("Done")
            screen.tap("Shapes")

            assertNotNull(screen.find("Blue"))
            val mark = screen.bounds("Selected").centerY()
            assertTrue("Blue is still the chosen color", mark in screen.bounds("Blue").let { it.top..it.bottom })
            assertEquals("and after the app is closed", 4, Settings(context).shapeColor)
        } finally {
            settings.updateShapeColor(before)
        }
    }

    @Test
    fun aPhoneHeldSidewaysHasItsToolsOnOneRow() {
        val file = document("Sideways test", 3)
        val screen = reader(file)
        screen.rotate(UiAutomation.ROTATION_FREEZE_90)
        screen.tap("Markup")
        assertEquals(1, screen.rows(markupTools).size)
        screen.tap("Close Markup")
        screen.tap("Fill & Sign")
        assertEquals(1, screen.rows(fillTools).size)
        screen.tap("Close Fill & Sign")
        screen.tap("Pages")
        assertEquals(1, screen.rows(pageTools).size)
        // A page is shown with its number: there is room between it and the bar.
        val room = screen.bounds("Rotate Left").top - screen.bounds("Page 1").bottom
        assertTrue("the page ends $room px above the tools", room >= 12 * context.resources.displayMetrics.density)
    }

    @Test
    fun thePageToolsHaveTheirNames() {
        val file = document("Page tools test", 3)
        val screen = reader(file)
        screen.tap("Pages")

        assertEquals(listOf(pageTools.take(4), pageTools.drop(4)), screen.rows(pageTools))
        screen.tap("Page 1")
        screen.tap("Rotate Right")
        waitFor("not rotated") { PDDocument.load(file).use { it.getPage(0).rotation } == 90 }
    }

    @Test
    fun aHandleIsEasyToGrab() {
        val file = document("Handle test", 1)
        val screen = reader(file)
        val beta = screen.word(file, "Beta")
        val gamma = screen.word(file, "Gamma")
        screen.hold(beta)
        assertNotNull(screen.find("Selected text: Beta"))
        val finger = 48 * context.resources.displayMetrics.density
        val end = screen.bounds("End of the selection")
        for (area in listOf(end, screen.bounds("Start of the selection"))) {
            assertEquals(finger, area.width().toFloat(), 2f)
            assertEquals(finger, area.height().toFloat(), 2f)
        }

        // Beside the drop, near the edge of what takes the finger.
        screen.drag(PointF(end.right - finger / 6, end.exactCenterY()), gamma.x - beta.x, 0f)
        assertNotNull(screen.find("Selected text: Beta Gamma"))
        // A tap there is a tap on the page.
        val now = screen.bounds("End of the selection")
        screen.tap(now.right - finger / 6, now.exactCenterY())
        assertTrue(screen.gone("Selected text"))
    }

    @Test
    fun aHandleWaitsForAFingerThatRestsFirst() {
        val file = document("Resting test", 1) { document ->
            PDPageContentStream(document, document.getPage(0), PDPageContentStream.AppendMode.APPEND, true).use { stream ->
                stream.beginText()
                stream.setFont(PDType1Font.HELVETICA, 24f)
                stream.newLineAtOffset(72f, 500f)
                stream.showText("Delta")
                stream.endText()
            }
        }
        val screen = reader(file)
        val delta = screen.word(file, "Delta")
        val beta = screen.word(file, "Beta")
        val gamma = screen.word(file, "Gamma")
        screen.hold(beta)
        assertNotNull(screen.find("Selected text: Beta"))

        // Longer than it takes to hold a word: the selection stays, and the handle still follows.
        val end = screen.bounds("End of the selection")
        screen.hold(PointF(end.exactCenterX(), end.exactCenterY()), gamma.x - beta.x)
        assertNotNull(screen.find("Selected text: Beta Gamma"))

        // Once it is let go, the page can be held again.
        screen.hold(delta)
        assertNotNull(screen.find("Selected text: Delta"))
        assertTrue(screen.gone("Beta"))
    }

    @Test
    fun theHandleUnderTheFingerIsTheOneThatMoves() {
        // The selection ends on the next line, just left of where it starts: the two touch areas lie over each other.
        val file = document("Close lines test", 1) { document ->
            PDPageContentStream(document, document.getPage(0), PDPageContentStream.AppendMode.APPEND, true).use { stream ->
                for ((text, x, y) in listOf(Triple("Harbour View", 220f, 500f), Triple("Finish", 170f, 486f))) {
                    stream.beginText()
                    stream.setFont(PDType1Font.HELVETICA, 12f)
                    stream.newLineAtOffset(x, y)
                    stream.showText(text)
                    stream.endText()
                }
            }
        }
        val screen = reader(file)
        val page = screen.bounds("Page 1")
        val harbour = screen.word(file, "Harbour")
        val view = screen.word(file, "View")
        val finish = screen.word(file, "Finish")
        screen.hold(harbour, finish.x - harbour.x, finish.y - harbour.y)
        assertNotNull(screen.find("Selected text: Harbour View\nFinish"))
        val rect = PdfEngine.words(file, 0).first { it.text == "Harbour" }.rect
        val half = 5 * context.resources.displayMetrics.density
        val drop = PointF(page.left + rect.left * page.width() - half, page.top + rect.bottom * page.width() * 792 / 612 + half)
        val end = screen.bounds("End of the selection")
        assertTrue("$end does not lie over the start's drop at $drop", end.contains(drop.x.toInt(), drop.y.toInt()))

        // A tap on it changes nothing.
        screen.tap(drop.x, drop.y)
        assertNotNull(screen.find("Selected text: Harbour View\nFinish"))
        screen.drag(drop, view.x - harbour.x, 0f)
        assertNotNull(screen.find("Selected text: View\nFinish"))
    }

    @Test
    fun turningThePhoneKeepsThePlace() {
        val screen = reader(document("Turning test", 6))
        screen.rotate(UiAutomation.ROTATION_FREEZE_90)
        // To the lower half of page 3.
        fun page() = Rect().also { bounds -> screen.find("Page 3", wait = 300)?.getBoundsInScreen(bounds) }
        val window = context.resources.displayMetrics
        val middle = PointF(maxOf(window.widthPixels, window.heightPixels) / 2f, minOf(window.widthPixels, window.heightPixels) * 0.7f)
        var tries = 0
        while (tries++ < 60) {
            val counter = screen.find("3 of 6", wait = 0)
            // What is left of page 3 on screen ends near the bottom: its lower part is in the middle.
            if (counter != null && screen.find("Page 4", wait = 0) != null) break
            screen.drag(middle, 0f, -200f)
        }
        assertNotNull(screen.find("3 of 6"))
        assertTrue(page().height() > 0)
        val place = screen.bounds("Page 4").top

        screen.rotate(UiAutomation.ROTATION_FREEZE_0)
        assertNotNull("upright it shows another page", screen.find("3 of 6"))
        screen.rotate(UiAutomation.ROTATION_FREEZE_90)
        assertNotNull("sideways again it shows another page", screen.find("3 of 6"))
        // At the very same place, also after several turns.
        assertEquals(place.toFloat(), screen.bounds("Page 4").top.toFloat(), 6f)
        repeat(2) { screen.rotate(UiAutomation.ROTATION_FREEZE_0); screen.rotate(UiAutomation.ROTATION_FREEZE_90) }
        assertEquals(place.toFloat(), screen.bounds("Page 4").top.toFloat(), 6f)
    }

    @Test
    fun aPageGoneToStaysWhenThePhoneTurns() {
        val screen = reader(document("Turned to test", 8))
        screen.tap("1 of 8")
        screen.shell("input text 5")
        screen.tap("Go")
        assertNotNull(screen.find("5 of 8"))
        val gap = screen.bounds("Page 5").top - screen.bounds("Search in document").bottom

        screen.rotate(UiAutomation.ROTATION_FREEZE_90)

        assertNotNull(screen.find("5 of 8"))
        assertEquals("its top is no longer at the top", gap, screen.bounds("Page 5").top - screen.bounds("Search in document").bottom, 24)
    }

    private fun assertEquals(message: String, expected: Int, actual: Int, within: Int) =
        assertTrue("$message: $actual, not $expected", kotlin.math.abs(expected - actual) <= within)
}
