package io.pdfoundry.app

import android.graphics.Paint
import android.graphics.pdf.PdfDocument
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission
import com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import io.pdfoundry.app.data.DocumentStore
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfException
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.ui.ReaderState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** The document store and the reader's saves in less common situations. */
@RunWith(AndroidJUnit4::class)
class DocumentCareTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File
    private lateinit var outsideFolder: File
    private lateinit var outside: FolderFiles
    private lateinit var store: DocumentStore
    private val scope = CoroutineScope(Dispatchers.Default)

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "care-test-${System.nanoTime()}")
        outsideFolder = File(folder, "Contracts").apply { mkdirs() }
        outside = FolderFiles(context)
        store = DocumentStore(context, outside, File(folder, "app").apply { mkdirs() })
    }

    @After
    fun tearDown() {
        scope.cancel()
        folder.deleteRecursively()
    }

    private fun makePdf(name: String, pages: Int = 1, into: File = outsideFolder): File {
        val document = PdfDocument()
        repeat(pages) { index ->
            val page = document.startPage(PdfDocument.PageInfo.Builder(612, 792, index + 1).create())
            page.canvas.drawText("Page ${index + 1}", 72f, 96f, Paint().apply { textSize = 24f })
            document.finishPage(page)
        }
        return File(into, "$name.pdf").also { file ->
            file.outputStream().use { document.writeTo(it) }
            document.close()
        }
    }

    private fun pageCount(file: File) = PdfSource(file).use { it.pageCount }

    private fun waitUntil(what: String, done: () -> Boolean) {
        val deadline = System.currentTimeMillis() + 20_000
        while (!done() && System.currentTimeMillis() < deadline) Thread.sleep(20)
        assertTrue("timed out: $what", done())
    }

    private fun reader(file: File) = ReaderState(context.applicationContext, file, scope, store).also { state ->
        state.open()
        waitUntil("open") { state.source != null }
    }

    private fun ReaderState.change(change: () -> Unit) {
        val before = version
        change()
        waitUntil("change") { version > before && !busy }
    }

    @Test
    fun aFileWithAuthorRestrictionsCantBeMerged() {
        val plain = makePdf("Plain")
        val restricted = File(folder, "Restricted.pdf")
        PDDocument.load(makePdf("Source")).use { document ->
            document.protect(StandardProtectionPolicy("owner", "", AccessPermission().apply { setCanModify(false) }))
            document.save(restricted)
        }
        val merged = File(folder, "Merged.pdf")

        val error = assertThrows(PdfException::class.java) { PdfEngine.merge(listOf(plain, restricted), merged) }

        assertEquals("“Restricted” can't be merged. Its author has restricted changes to it.", error.message)
        assertFalse(merged.exists())
    }

    @Test
    fun aFileWithTheContentsOfAnotherDocumentIsNotMistakenForIt() = runBlocking {
        val form = makePdf("Template")
        val template = store.import(listOf(Uri.fromFile(form))).single()
        val before = template.readBytes()
        val arrived = File(outsideFolder, "Contract Ali.pdf").also { form.copyTo(it) }

        val opened = store.import(listOf(Uri.fromFile(arrived))).single()

        assertEquals("Contract Ali", opened.nameWithoutExtension)
        PdfEngine.addBlankPage(opened, 0)
        assertArrayEquals(before, template.readBytes())
        // The same file once more is still the document that is there already.
        assertEquals(template, store.import(listOf(Uri.fromFile(form))).single())
    }

    @Test
    fun longNamesInAnyScriptCanBeOpenedChangedAndUndone() {
        for (letter in listOf("合", "ع", "a")) {
            // As long as Android lets a file name be.
            val real = makePdf(letter.repeat(250 / letter.toByteArray().size))
            val working = runBlocking { store.open(listOf(Uri.fromFile(real))).single() }
            assertTrue(working.name.toByteArray().size <= 200)
            val state = reader(working)
            state.change { state.edit { PdfEngine.addBlankPage(it, 0) } }
            assertEquals(null, state.message)
            assertEquals(2, pageCount(real))
            state.change { state.undo() }
            assertEquals(null, state.message)
            assertEquals(1, pageCount(real))
            state.close()
            // A change made elsewhere is read again.
            PdfEngine.addBlankPage(File(folder, "other.pdf").also { real.copyTo(it, overwrite = true) }, 0)
            File(folder, "other.pdf").copyTo(real, overwrite = true)
            real.setLastModified(real.lastModified() + 5_000)
            assertTrue(runBlocking { store.sync(working) })
            assertEquals(2, pageCount(working))
            val parts = runBlocking { store.split(working, listOf(listOf(0), listOf(1)), null) }
            assertTrue(parts.map { it.name }.toString(), parts[0].name.endsWith(" (part 1).pdf") && parts[1].name.endsWith(" (part 2).pdf"))
        }
    }

    @Test
    fun aDocumentOpenedAgainWhileItsLastChangeIsSavedKeepsUndoAndRevert() {
        val real = makePdf("Slow")
        val working = runBlocking { store.open(listOf(Uri.fromFile(real))).single() }
        val first = reader(working)
        outside.writeDelay = 1_500
        // On the main thread, as in the app: there the change has its turn before the document is opened again.
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            first.edit { PdfEngine.addBlankPage(it, 0) }
            first.close()
        }

        val second = reader(working)
        assertEquals("the earlier change is there", 2, second.pageCount)
        second.change { second.edit { PdfEngine.addBlankPage(it, 0) } }
        outside.writeDelay = 0

        assertEquals(3, pageCount(real))
        assertTrue(second.canRevert)
        second.change { second.undo() }
        assertEquals(null, second.message)
        assertEquals(2, pageCount(real))
        second.change { second.revertToOriginal() }
        assertEquals(null, second.message)
        assertEquals(2, pageCount(real))
        second.close()
    }

    @Test
    fun filesLeftByARunThatWasCutShortAreRemovedAtTheNextStart() = runBlocking {
        val document = makePdf("Kept", into = store.directory)
        val old = listOf(File(context.cacheDir, "PDFBox123456789.tmp"), File(store.directory, ".abc.tmp"), File(store.directory, "Kept.pdf.123.unlocked"))
        old.forEach { it.writeText("secret"); it.setLastModified(1_000) }
        document.setLastModified(1_000)
        val inUse = File(context.cacheDir, "PDFBox987654321.tmp").apply { writeText("in use") }

        store.start()

        old.forEach { assertFalse(it.path, it.exists()) }
        assertTrue(inUse.exists())
        assertTrue(document.exists())
        inUse.delete()
        Unit
    }
}
