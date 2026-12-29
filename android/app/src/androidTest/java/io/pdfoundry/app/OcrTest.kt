package io.pdfoundry.app

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.graphics.image.LosslessFactory
import io.pdfoundry.app.data.Ocr
import io.pdfoundry.app.data.OcrWord
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.data.UnlockResult
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.CancellationException

/** Make Searchable: Tesseract with the bundled English and Arabic data. */
@RunWith(AndroidJUnit4::class)
class OcrTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "ocr-test-${System.nanoTime()}").apply { mkdirs() }
    }

    @After
    fun tearDown() {
        folder.deleteRecursively()
    }

    /** A "scan": the words drawn into a picture at 200 dpi by Android (so Arabic is shaped), nothing else. */
    private fun scan(text: String): Bitmap = Bitmap.createBitmap(1700, 2200, Bitmap.Config.ARGB_8888).apply {
        eraseColor(Color.WHITE)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK; textSize = 110f; typeface = Typeface.create(Typeface.SERIF, Typeface.NORMAL) }
        val x = if (text.any { it in '؀'..'ۿ' }) 1700f - 200f - paint.measureText(text) else 200f
        Canvas(this).drawText(text, x, 500f, paint)
    }

    /**
     * Page 1: a scan of "Invoice total"; page 2: real text; page 3: a scan of "فاتورة رقم". Two words, as on page 1: with
     * "فاتورة" alone, Tesseract took one letter for another as soon as the word was drawn a little differently, as
     * Android 8 draws it (the same picture was misread on Android 15, and at other sizes both were).
     */
    private fun makeMixed(name: String): File {
        val file = File(folder, "$name.pdf")
        PDDocument().use { document ->
            for (index in 0 until 3) {
                val page = PDPage(PDRectangle.LETTER)
                document.addPage(page)
                PDPageContentStream(document, page).use { stream ->
                    when (index) {
                        1 -> {
                            stream.beginText()
                            stream.setFont(PDType1Font.HELVETICA, 18f)
                            stream.newLineAtOffset(72f, 600f)
                            stream.showText("Typed page with real text")
                            stream.endText()
                        }
                        else -> stream.drawImage(LosslessFactory.createFromImage(document, scan(if (index == 0) "Invoice total" else "فاتورة رقم")), 0f, 0f, 612f, 792f)
                    }
                }
            }
            document.save(file)
        }
        return file
    }

    private fun render(file: File, page: Int, password: String? = null): Bitmap {
        val view = if (password == null) file else File(folder, "view-${System.nanoTime()}.pdf").also { PdfEngine.unlock(file, password, it) }
        return PdfSource(view).use { source -> runBlocking { source.render(page, source.sizes[page].width) }!! }
    }

    private fun differentPixels(a: Bitmap, b: Bitmap): Double {
        var n = 0
        for (x in 0 until a.width) for (y in 0 until a.height) {
            val p = a.getPixel(x, y); val q = b.getPixel(x, y)
            if (Math.abs(Color.red(p) - Color.red(q)) > 8 || Math.abs(Color.green(p) - Color.green(q)) > 8 || Math.abs(Color.blue(p) - Color.blue(q)) > 8) n++
        }
        return n.toDouble() / (a.width * a.height)
    }

    @Test
    fun mixedDocumentBecomesSearchable() {
        val file = makeMixed("Mixed")
        assertEquals(listOf(0, 2), Ocr.pagesNeedingText(file))
        val before = render(file, 0)
        val beforeArabic = render(file, 2)
        val steps = mutableListOf<Pair<Int, Int>>()

        val pages = Ocr.run(file, Ocr.pagesNeedingText(file), progress = { done, total -> steps += done to total })

        assertEquals(2, pages)
        assertEquals(listOf(0 to 2, 1 to 2, 2 to 2), steps)
        val english = PdfEngine.search(file, "Invoice")
        assertEquals("found on page 1: $english", listOf(0), english.map { it.page })
        val arabic = PdfEngine.search(file, "فاتورة")
        assertEquals("found on page 3: $arabic (page text: ${PdfEngine.words(file, 2).map { it.text }})", listOf(2), arabic.map { it.page })
        // The real text page is left alone and still found.
        assertEquals(listOf(1), PdfEngine.search(file, "real text").map { it.page })
        // The pages look exactly as they did.
        assertTrue(differentPixels(before, render(file, 0)) <= 0.01)
        assertTrue(differentPixels(beforeArabic, render(file, 2)) <= 0.01)
        // Now every page has text.
        assertEquals(emptyList<Int>(), Ocr.pagesNeedingText(file))
        // And the words can be selected for markup where they are.
        val invoice = PdfEngine.words(file, 0).first { it.text.contains("Invoice") }
        assertTrue("near the top of the page: ${invoice.rect}", invoice.rect.top in 0.15f..0.26f)
    }

    @Test
    fun ocrCancelChangesNothing() {
        val file = makeMixed("Cancelled")
        val bytes = file.readBytes()
        var calls = 0
        try {
            Ocr.run(file, listOf(0, 2), isCancelled = { ++calls > 1 })
            org.junit.Assert.fail("cancelled")
        } catch (e: CancellationException) {
            // expected
        }
        assertTrue("the file is byte for byte the same", bytes.contentEquals(file.readBytes()))
        assertEquals("no work files are left", listOf(file.name), folder.list()!!.toList())
    }

    @Test
    fun nothingFoundChangesNothing() {
        val file = File(folder, "Blank.pdf")
        PDDocument().use { it.addPage(PDPage(PDRectangle.LETTER)); it.save(file) }
        val bytes = file.readBytes()
        assertEquals(0, Ocr.run(file, listOf(0)))
        assertTrue(bytes.contentEquals(file.readBytes()))
    }

    @Test
    fun ocrKeepsPassword() {
        val file = File(folder, "Locked.pdf")
        PdfEngine.protect(makeMixed("Locked plain"), "pw", file)
        // As the reader does it: on the unlocked copy, which is then saved with the password.
        val copy = File(folder, "Unlocked copy")
        PdfEngine.unlock(file, "pw", copy)
        assertEquals(listOf(0, 2), Ocr.pagesNeedingText(copy))

        assertEquals(1, Ocr.run(copy, listOf(0)))
        PdfEngine.protect(copy, "pw", file)

        assertTrue(PdfEngine.isProtected(file))
        assertEquals(UnlockResult.Full, PdfEngine.access(file, "pw"))
        PdfEngine.unlock(file, "pw", copy)
        assertEquals(listOf(2), Ocr.pagesNeedingText(copy))
    }

    @Test
    fun inTheReaderItIsOneUndoStep() {
        val file = makeMixed("Reader")
        val before = file.readBytes()
        val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Default)
        val state = io.pdfoundry.app.ui.ReaderState(context.applicationContext, file, scope)
        fun waitUntil(done: () -> Boolean) {
            val deadline = System.currentTimeMillis() + 120_000
            while (!done() && System.currentTimeMillis() < deadline) Thread.sleep(50)
            assertTrue("timed out", done())
        }
        try {
            state.open()
            waitUntil { state.source != null && !state.busy }
            // Cancelled before it starts its first page: nothing changes.
            var result: Int? = -1
            state.makeSearchable(listOf(0, 2)) { result = it }
            state.cancelOcr()
            waitUntil { result != -1 && state.ocrProgress == null }
            assertEquals(null, result)
            assertTrue(before.contentEquals(file.readBytes()))

            result = -1
            state.makeSearchable(listOf(0, 2)) { result = it }
            waitUntil { result != -1 }
            Thread.sleep(200)
            waitUntil { !state.busy }
            assertEquals(2, result)
            assertEquals(listOf(0), PdfEngine.search(file, "Invoice").map { it.page })
            state.undo()
            Thread.sleep(200)
            waitUntil { !state.busy }
            assertTrue("Undo puts the file back as it was", before.contentEquals(file.readBytes()))
        } finally {
            state.close()
            Thread.sleep(300)
            scope.cancel()
        }
    }

    /** A page with nothing but [lines] recognised on it, each a list of words in reading order. */
    private fun recognised(name: String, lines: List<List<String>>): File {
        val file = File(folder, "$name.pdf")
        PDDocument().use { document ->
            document.addPage(PDPage(PDRectangle.LETTER))
            val words = lines.flatMapIndexed { row, line ->
                val rightToLeft = line.any { word -> word.any { it in '\u0600'..'\u06FF' } }
                line.mapIndexed { place, word ->
                    val left = (if (rightToLeft) 1800 - place * 420 else 200 + place * 420)
                    OcrWord(word, left, 150 + row * 120, left + 380, 220 + row * 120)
                }
            }
            Ocr.addWords(document, mapOf(0 to (words to 300f / 72f)))
            document.save(file)
        }
        return file
    }

    /** Each word alone on its line, read the three ways it can leave the app. */
    private fun assertReadsBack(words: List<String>) {
        val file = recognised("Words", words.map { listOf(it) })
        val lines = PDDocument.load(file).use { com.tom_roush.pdfbox.text.PDFTextStripper().getText(it) }.lines().filter { it.isNotBlank() }
        assertEquals("every word is on the page, as PdfBox reads it", words, lines.map { it.trim() })
        val selected = io.pdfoundry.app.ui.readingText(PdfEngine.words(file, 0), 612f / 792f).lines()
        assertEquals("as it is copied", words, selected)
        for (word in words) assertTrue("search finds $word", PdfEngine.search(file, word).isNotEmpty())
    }

    @Test
    fun arabicNumbersAndMixedWordsReadBackAsRecognised() =
        assertReadsBack(listOf("٢٠٢٦", "2026م", "م2026", "١٢/١٢/٢٠٢٦", "٥٠%", "٥٠٪", "(فاتورة)", "«فاتورة»", "فاتورة:", "رقم:٤٥", "فاتورة"))

    @Test
    fun arabicMarksStayWithTheirLetters() = assertReadsBack(listOf("مُحَمَّد", "ابَ", "شُكْرًا"))

    @Test
    fun noWordIsLeftOutForALetterTheFontLacks() = assertReadsBack(listOf("čeština", "−5", "≤10", "Ελλάδα", "“Total”", "Café", "a\\b(c)"))

    @Test
    fun aRecognisedLineReadsInOrderAndLiesWhereItIsSeen() {
        val lines = listOf(listOf("المبلغ", "٥٠٠", "ريال"), listOf("Total", "500", "AED"))
        val file = recognised("Lines", lines)
        val words = PdfEngine.words(file, 0)
        assertEquals(lines.joinToString("\n") { it.joinToString(" ") }, io.pdfoundry.app.ui.readingText(words, 612f / 792f))
        // The box of "Total": 200 to 580 and 270 to 340 pixels of 2550 x 3300.
        val total = words.first { it.text == "Total" }.rect
        assertEquals(200f / 2550, total.left, 0.003f)
        assertEquals(580f / 2550, total.right, 0.003f)
        assertEquals(270f / 3300, total.top, 0.003f)
        assertEquals(340f / 3300, total.bottom, 0.003f)
    }

    @Test
    fun withoutEnoughMemoryTheDocumentStaysAsItWas() {
        val file = makeMixed("No memory")
        val before = file.readBytes()
        var crash: Throwable? = null
        val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Default + kotlinx.coroutines.CoroutineExceptionHandler { _, e -> crash = e })
        val state = io.pdfoundry.app.ui.ReaderState(context.applicationContext, file, scope)
        fun waitUntil(done: () -> Boolean) {
            val deadline = System.currentTimeMillis() + 20_000
            while (!done() && System.currentTimeMillis() < deadline) Thread.sleep(20)
            assertTrue("timed out", done())
        }
        try {
            state.open()
            waitUntil { state.source != null && !state.busy }
            io.pdfoundry.app.data.noMemoryForTest = true
            var answer: Int? = -1
            state.makeSearchable(listOf(0, 2)) { answer = it }
            waitUntil { answer != -1 || crash != null }
            assertEquals("the app would have closed", null, crash)
            assertEquals(null, answer)
            assertEquals("There isn't enough memory for this change. Nothing was changed.", state.message)
            assertEquals(null, state.ocrProgress)
            assertFalse(state.canUndo)
            assertTrue(before.contentEquals(file.readBytes()))
        } finally {
            io.pdfoundry.app.data.noMemoryForTest = false
            state.close()
            Thread.sleep(300)
            scope.cancel()
        }
    }

    @Test
    fun theSheetClosesSoTheMessageAboutMemoryIsSeen() {
        val file = makeMixed("Sheet")
        val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Default)
        val state = io.pdfoundry.app.ui.ReaderState(context.applicationContext, file, scope)
        val shown = androidx.compose.runtime.mutableStateOf(true)
        try {
            state.open()
            val deadline = System.currentTimeMillis() + 20_000
            while ((state.source == null || state.busy) && System.currentTimeMillis() < deadline) Thread.sleep(20)
            Screen { if (shown.value) io.pdfoundry.app.ui.OcrSheet(state) { shown.value = false } }.use { screen ->
                assertTrue(screen.find("2 of 3 pages") != null)
                io.pdfoundry.app.data.noMemoryForTest = true
                screen.tap("Make Searchable", last = true)
                assertTrue("the sheet covers the message", screen.gone("Make Searchable"))
                assertEquals("There isn't enough memory for this change. Nothing was changed.", state.message)
            }
        } finally {
            io.pdfoundry.app.data.noMemoryForTest = false
            state.close()
            Thread.sleep(300)
            scope.cancel()
        }
    }
}
