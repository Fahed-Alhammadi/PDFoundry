package io.pdfoundry.app

import android.net.Uri
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import io.pdfoundry.app.data.DocumentStore
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.data.Skipped
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** A PDF may have something else before "%PDF-", as long as that comes in the first 1024 bytes. */
@RunWith(AndroidJUnit4::class)
class PdfHeaderTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File
    private lateinit var store: DocumentStore

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "pdf-header-${System.nanoTime()}").apply { mkdirs() }
        store = DocumentStore(context, FolderFiles(context), File(folder, "app").apply { mkdirs() })
    }

    @After
    fun tearDown() {
        folder.deleteRecursively()
    }

    /** Two pages, with [before] bytes ahead of the header. With [counted], the file's own offsets know about them. */
    private fun pdf(name: String, before: Int, counted: Boolean = false): File {
        val plain = java.io.ByteArrayOutputStream()
        PDDocument().use { document ->
            repeat(2) { index ->
                val page = PDPage()
                document.addPage(page)
                PDPageContentStream(document, page).use {
                    it.addRect(100f, 500f, 200f, 100f)
                    it.fill()
                    it.beginText()
                    it.setFont(PDType1Font.HELVETICA, 18f)
                    it.newLineAtOffset(72f, 700f)
                    it.showText("Header page ${index + 1}")
                    it.endText()
                }
            }
            document.save(plain)
        }
        var text = String(plain.toByteArray(), Charsets.ISO_8859_1)
        if (counted) {
            text = Regex("(\\d{10}) (\\d{5}) n").replace(text) { "%010d %s n".format(it.groupValues[1].toLong() + before, it.groupValues[2]) }
            text = Regex("startxref\\s+(\\d+)").replace(text) { "startxref\n${it.groupValues[1].toLong() + before}" }
        }
        val junk = "junk before the file\n".repeat(60).take((before - 1).coerceAtLeast(0)) + if (before > 0) "\n" else ""
        return File(folder, "$name.pdf").apply { writeBytes((junk + text).toByteArray(Charsets.ISO_8859_1)) }
    }

    private fun dark(file: File) = PdfSource(file).use { source -> android.graphics.Color.red(runBlocking { source.render(0, 612) }!!.getPixel(200, 242)) < 50 }

    @Test
    fun aPdfWithSomethingBeforeItsHeaderOpensAndCanBeChanged() = runBlocking {
        for (counted in listOf(false, true)) for (before in listOf(1, 300, 1019)) {
            val name = "Before $before $counted"
            val picked = pdf(name, before, counted)
            val skipped = mutableListOf<Skipped>()
            val file = store.import(listOf(Uri.fromFile(picked)), skipped = skipped).singleOrNull()
            assertTrue("$name was refused: $skipped", file != null)
            val item = store.items.single { it.file == file }
            Log.i("PdfHeaderTest", "$name: ${item.pages} pages, locked ${item.locked}")
            assertEquals("$name: pages", 2, item.pages)
            assertTrue("$name is not drawn", dark(file!!))
            assertEquals(name, listOf(1), PdfEngine.search(file, "Header page 2").map { it.page })
            PdfEngine.addBlankPage(file, 0)
            assertEquals("$name after a change", 3, PdfSource(file).use { it.pageCount })
            assertTrue("$name is not drawn after a change", dark(file))
        }
    }

    @Test
    fun aHeaderAfterTheFirst1024BytesIsNotAPdf() = runBlocking {
        val skipped = mutableListOf<Skipped>()
        assertEquals(emptyList<File>(), store.import(listOf(Uri.fromFile(pdf("Late", 1020))), skipped = skipped))
        for (text in listOf("", "%PD", "%PDF", "plain text")) {
            val file = File(folder, "Short.pdf").apply { writeText(text) }
            assertEquals("“$text”", emptyList<File>(), store.import(listOf(Uri.fromFile(file)), skipped = skipped))
        }
        assertEquals(List(5) { Skipped.NotPdf }, skipped)
        assertEquals(0, store.items.size)
    }

    @Test
    fun aDamagedFileWithALateHeaderSaysSoAndNothingCrashes() {
        val file = runBlocking { store.import(listOf(Uri.fromFile(File(folder, "Broken.pdf").apply { writeText("junk\n%PDF-1.4\nnothing else") }))) }.single()
        assertEquals(0, store.items.single().pages)
        val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Default)
        val state = io.pdfoundry.app.ui.ReaderState(context.applicationContext, file, scope)
        try {
            state.open()
            val deadline = System.currentTimeMillis() + 20_000
            while (!state.unreadable && System.currentTimeMillis() < deadline) Thread.sleep(20)
            assertTrue("the reader does not say that it can't be read", state.unreadable)
        } finally {
            state.close()
            Thread.sleep(300)
            scope.cancel()
        }
        // One good file still opens after it.
        assertTrue(dark(pdf("Good", 0)))
    }
}
