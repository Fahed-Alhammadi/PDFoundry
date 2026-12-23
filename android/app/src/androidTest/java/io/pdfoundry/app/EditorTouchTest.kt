package io.pdfoundry.app

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PointF
import android.graphics.RectF
import android.graphics.pdf.PdfDocument
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.requiredHeight
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.pdfoundry.app.data.InkStroke
import io.pdfoundry.app.data.MarkInfo
import io.pdfoundry.app.data.MarkKind
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.ui.EditMode
import io.pdfoundry.app.ui.MarkLayer
import io.pdfoundry.app.ui.PageEditor
import io.pdfoundry.app.ui.ReaderState
import io.pdfoundry.app.ui.SignaturePad
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Drawing, dragging and leaving the page editor, with real touches. */
@RunWith(AndroidJUnit4::class)
class EditorTouchTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File
    private lateinit var scope: CoroutineScope
    private lateinit var state: ReaderState
    private var screen: Screen? = null

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "touch-test-${System.nanoTime()}").apply { mkdirs() }
        val document = PdfDocument()
        val page = document.startPage(PdfDocument.PageInfo.Builder(600, 600, 1).create())
        page.canvas.drawText("Alpha Beta Gamma", 72f, 96f, Paint().apply { textSize = 24f })
        document.finishPage(page)
        val file = File(folder, "Page.pdf").also { file -> file.outputStream().use { document.writeTo(it) }; document.close() }
        scope = CoroutineScope(Dispatchers.Default)
        state = ReaderState(context.applicationContext, file, scope)
        state.open()
        val deadline = System.currentTimeMillis() + 15_000
        while (state.source == null && System.currentTimeMillis() < deadline) Thread.sleep(20)
    }

    @After
    fun tearDown() {
        screen?.close()
        state.close()
        scope.cancel()
        folder.deleteRecursively()
    }

    private var inked: List<InkStroke>? = null
    private var left = false

    /** The editor in a window of [size]. The page is square and fills the width. */
    private fun editor(mode: EditMode, size: () -> DpSize = { DpSize(360.dp, 600.dp) }): Screen {
        InstrumentationRegistry.getInstrumentation().runOnMainSync { state.begin(mode, 0) }
        return Screen {
            Box(Modifier.requiredSize(size())) {
                PageEditor(state, 0, mode, onCancel = { left = true }, onInk = { inked = it }, onPlace = { _, _ -> })
            }
        }.also { screen = it }
    }

    @Test
    fun aTapDrawsADot() {
        val screen = editor(EditMode.Ink(highlighter = false))
        val title = screen.bounds("Draw")
        val done = screen.bounds("Done")
        val x = (title.left + done.right) / 2f
        screen.tap(x, done.bottom + 500f)
        screen.tap("Done")

        assertNotNull("the tap was not drawn", inked)
        assertEquals(1, inked!!.size)
        PdfEngine.ink(state.file, 0, inked!!)
        assertEquals(1, PdfEngine.marks(state.file, 0).size)
    }

    @Test
    fun aDrawingStaysInPlaceWhenThePhoneIsTurned() {
        var size by mutableStateOf(DpSize(360.dp, 600.dp))
        val screen = editor(EditMode.Ink(highlighter = false)) { size }
        val done = screen.bounds("Done")
        screen.drag(PointF(screen.bounds("Draw").left + 200f, done.bottom + 500f), 300f, 0f)
        screen.tap("Remove last stroke")
        screen.drag(PointF(screen.bounds("Draw").left + 200f, done.bottom + 500f), 300f, 0f)
        InstrumentationRegistry.getInstrumentation().runOnMainSync { size = DpSize(200.dp, 600.dp) }
        screen.settle()
        screen.tap("Done")

        val points = inked!!.single().points
        // The page was 360 dp wide when the line, 300 px long, was drawn.
        val expected = 300f / (360 * context.resources.displayMetrics.density)
        assertEquals("the line is as long as drawn", expected, points.last().x - points.first().x, 0.04f)
    }

    @Test
    fun leavingADrawingAsksFirst() {
        val screen = editor(EditMode.Ink(highlighter = false))
        val done = screen.bounds("Done")
        screen.drag(PointF(done.left - 300f, done.bottom + 500f), 200f, 100f)

        screen.shell("input keyevent 4")

        assertFalse("Back dropped the drawing", left)
        assertNotNull(screen.find("Discard drawing?"))
        screen.tap("Keep Drawing")
        assertFalse(left)
        screen.tap("Cancel")
        screen.tap("Discard")
        assertTrue(left)
    }

    @Test
    fun leavingRedactSaysWhatApplyDoes() {
        InstrumentationRegistry.getInstrumentation().runOnMainSync { state.begin(EditMode.Redact, 0) }
        state.addRedaction(0, RectF(0.1f, 0.1f, 0.5f, 0.2f))
        val screen = Screen { PageEditor(state, 0, EditMode.Redact, onCancel = { }, onInk = { }, onPlace = { _, _ -> }) }.also { screen = it }

        screen.tap("Close Redact")

        assertNotNull(screen.find("Apply the redactions?"))
        assertNotNull("the warning is missing", screen.find("Each redacted page becomes an image"))
    }

    @Test
    fun aSelectedMarkFollowsTheFingerAfterZooming() {
        var side by mutableStateOf(150.dp)
        val mark = MarkInfo("a", MarkKind.Stamp, RectF(0.4f, 0.4f, 0.6f, 0.6f), movable = true)
        var moved: RectF? = null
        val screen = Screen {
            Box(Modifier.requiredSize(side)) { MarkLayer(listOf(mark), mark, true, { }, { }, { moved = it }, { }, { }) }
        }.also { screen = it }
        // Touched before, as by the fingers of a pinch.
        screen.tap("Selected stamp")
        InstrumentationRegistry.getInstrumentation().runOnMainSync { side = 300.dp }
        screen.settle()

        val box = screen.bounds("Selected stamp")
        screen.drag(PointF(box.exactCenterX(), box.exactCenterY()), 0f, 200f)

        val slop = android.view.ViewConfiguration.get(context).scaledTouchSlop
        val expected = (200f - slop) / (300 * context.resources.displayMetrics.density)
        assertEquals("it moves as far as the finger", expected, moved!!.top - 0.4f, 0.03f)
    }

    @Test
    fun aSignatureKeepsItsDots() {
        var made: Bitmap? = null
        val screen = Screen { SignaturePad(onUse = { image, _ -> made = image }) }.also { screen = it }
        val pad = screen.bounds("Signature pad")
        screen.tap(pad.left + 200f, pad.exactCenterY())
        screen.tap(pad.left + 500f, pad.exactCenterY())
        screen.tap("Use signature")

        // Twice the drawn size: the two dots are 300 px apart.
        assertNotNull("two taps drew nothing", made)
        assertEquals(2 * 300f, made!!.width.toFloat(), 60f)
        assertTrue(Color.alpha(made!!.getPixel(24, made!!.height / 2)) > 200)
    }

    @Test
    fun theSignatureButtonIsOnScreenInALowWindow() {
        val screen = Screen { Box(Modifier.requiredHeight(260.dp)) { SignaturePad(onUse = { _, _ -> }) } }.also { screen = it }

        val button = screen.bounds("Use signature")
        assertTrue("the button is squeezed away: $button", button.height() >= 14 * context.resources.displayMetrics.density)
    }
}
