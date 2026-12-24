package io.pdfoundry.app

import android.content.Intent
import android.content.pm.ActivityInfo
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import io.pdfoundry.app.data.DocumentStore
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.data.Skipped
import io.pdfoundry.app.ui.ReaderState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Files and photos that come from other apps, and what leaves the app. */
@RunWith(AndroidJUnit4::class)
class HandoverTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File
    private lateinit var outside: FolderFiles
    private lateinit var store: DocumentStore
    private val scope = CoroutineScope(Dispatchers.Default)

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "handover-test-${System.nanoTime()}").apply { mkdirs() }
        outside = FolderFiles(context)
        store = DocumentStore(context, outside, File(folder, "app").apply { mkdirs() })
    }

    @After
    fun tearDown() {
        scope.cancel()
        folder.deleteRecursively()
    }

    private fun makePdf(name: String, pages: Int = 1) = File(folder, "$name.pdf").also { file ->
        PDDocument().use { document ->
            repeat(pages) { document.addPage(PDPage(PDRectangle.LETTER)) }
            document.save(file)
        }
    }

    private fun waitUntil(done: () -> Boolean) {
        val deadline = System.currentTimeMillis() + 20_000
        while (!done() && System.currentTimeMillis() < deadline) Thread.sleep(20)
        assertTrue("timed out", done())
    }

    private fun reader(file: File) = ReaderState(context.applicationContext, file, scope, store).also { state ->
        state.open()
        waitUntil { state.source != null }
    }

    // Intents ------------------------------------------------------------------------------------------

    @Test
    fun theAppIsOfferedForPdfsAndPhotos() {
        fun offered(action: String, type: String): ActivityInfo? = context.packageManager
            .queryIntentActivities(Intent(action).setType(type).addCategory(Intent.CATEGORY_DEFAULT), 0).map { it.activityInfo }.firstOrNull { it.packageName == context.packageName }
        for (action in listOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE)) {
            assertTrue(offered(action, "application/pdf") != null)
            assertTrue(offered(action, "image/jpeg") != null)
            assertNull(offered(action, "text/plain"))
        }
    }

    @Test
    fun whatIsPassedOnToTheScreenIsTakenOnce() {
        val foreign = Uri.parse("content://no.such.app/b")
        for (incoming in listOf(Incoming(listOf(foreign), photos = true), Incoming(emptyList(), photos = false))) {
            val intent = incoming.passOn(context)
            assertEquals(incoming, Incoming.passedOn(intent))
            // The same as the app icon's, or the icon would open a second screen.
            assertTrue(intent.filterEquals(Intent.makeMainActivity(intent.component)))
            // Access the app was not given can't be passed on.
            assertNull(intent.clipData)
            // Opened from the list of recent apps, which starts the app with the same intent again.
            assertNull(Incoming.passedOn(intent.addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY)))
        }
        assertNull(Incoming.passedOn(Intent.makeMainActivity(android.content.ComponentName(context, MainActivity::class.java))))
    }

    @Test
    fun whatAnotherAppHandsOverIsRead() {
        val a = Uri.parse("content://x/a")
        val b = Uri.parse("content://x/b")
        assertNull(Incoming.from(Intent(Intent.ACTION_MAIN)))
        assertEquals(Incoming(listOf(a), photos = false), Incoming.from(Intent(Intent.ACTION_VIEW).setDataAndType(a, "application/pdf")))
        assertEquals(Incoming(listOf(a), photos = true), Incoming.from(Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, a)))
        assertEquals(Incoming(listOf(a, b), photos = false), Incoming.from(Intent(Intent.ACTION_SEND_MULTIPLE).setType("application/pdf").putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(a, b))))
        assertEquals(Incoming(emptyList(), photos = false), Incoming.from(Intent(Intent.ACTION_SEND).setType("application/pdf")))
    }

    @Test
    fun aFileThatCantBeOpenedSaysWhy() = runBlocking {
        val notes = File(folder, "Notes.pdf").apply { writeText("plain text") }
        val gone = File(folder, "Gone.pdf")
        fun problem(vararg files: File): String? {
            val skipped = mutableListOf<Skipped>()
            runBlocking { store.receive(files.map { Uri.fromFile(it) }, skipped) }
            return handoverProblem(skipped, files.size)
        }
        assertEquals("That file isn't a PDF.", problem(notes))
        assertEquals("That file couldn't be read.", problem(gone))
        assertNull(problem(makePdf("Good")))
        assertEquals("1 of 2 files couldn't be opened and was skipped.", problem(makePdf("Good"), notes))
        assertEquals("The other app didn't hand over a file.", handoverProblem(emptyList(), 0))
    }

    @Test
    fun aCopyOfThePickedFileSaysSoWhenItIsOpened() {
        outside.handover = true
        val report = makePdf("Report")
        val copy = runBlocking { store.open(listOf(Uri.fromFile(report))).single() }
        val state = reader(copy)
        waitUntil { state.message != null }
        assertEquals("“Report” can't be changed where it is, so PDFoundry works on a copy in Documents.", state.message)
        state.close()
        assertNull("said once", store.takeNotice(copy))

        outside.handover = false
        val inPlace = runBlocking { store.open(listOf(Uri.fromFile(makePdf("Lease")))).single() }
        assertNull(store.takeNotice(inPlace))
    }

    // Create from Photos ---------------------------------------------------------------------------------

    @Test
    fun photosThatCantBeReadAreCounted() = runBlocking {
        fun photo(name: String, color: Int) = File(folder, name).apply {
            val bitmap = Bitmap.createBitmap(3000, 1500, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }
            outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 80, it) }
        }
        val good = listOf(photo("1.jpg", Color.RED), photo("2.jpg", Color.BLUE)).map { Uri.fromFile(it) }
        val bad = Uri.fromFile(File(folder, "3.jpg").apply { writeText("not a picture") })
        val steps = mutableListOf<Int>()

        val some = store.createFromImages(listOf(good[0], bad, good[1]), "Photos") { steps += it }

        assertEquals("1 of 3 photos couldn't be read and was left out.", some.problem)
        assertEquals(listOf(0, 1, 2), steps)
        assertEquals(2, PdfEngine.pageCount(some.file!!))
        PDDocument.load(some.file!!).use { document ->
            val image = document.getPage(0).resources.let { it.getXObject(it.xObjectNames.first()) } as com.tom_roush.pdfbox.pdmodel.graphics.image.PDImageXObject
            assertEquals(2400 to 1200, image.width to image.height)
        }

        val none = store.createFromImages(listOf(bad), "None")
        assertNull(none.file)
        assertEquals("That photo couldn't be read.", none.problem)
        assertFalse(store.file("None").exists())
        assertNull(store.createFromImages(good, "All").problem)
    }

    // The reader -----------------------------------------------------------------------------------------

    @Test
    fun whatIsSharedHasTheLastChange() {
        val real = makePdf("Slow")
        val working = runBlocking { store.open(listOf(Uri.fromFile(real))).single() }
        val state = reader(working)
        outside.writeDelay = 700
        repeat(2) { state.edit { PdfEngine.addBlankPage(it, 0) } }

        runBlocking { state.saved() }

        assertEquals(3, PdfEngine.pageCount(working))
        assertEquals(3, PdfEngine.pageCount(real))
        state.close()
    }

    @Test
    fun aCompressedCopyHasTheLastChange() {
        val file = File(store.directory, "Photos.pdf")
        fun photo(seed: Int) = Bitmap.createBitmap(1600, 1600, Bitmap.Config.ARGB_8888).apply {
            val random = java.util.Random(seed.toLong())
            setPixels(IntArray(1600 * 1600) { random.nextInt() or (0xFF shl 24) }, 0, 1600, 0, 0, 1600, 1600)
        }
        PdfEngine.imagesToPdf(1, file) { photo(it) }
        val state = reader(file)
        var started = false
        state.edit {
            started = true
            Thread.sleep(700)
            PdfEngine.addBlankPage(it, 0)
        }
        waitUntil { started }

        val copy = runBlocking { store.compress(file, io.pdfoundry.app.data.CompressLevel.Smallest, null) }!!

        assertEquals(2, PdfEngine.pageCount(copy))
        state.close()
    }

    @Test
    fun pagesExtractedFromAnUnlockedDocumentHaveItsName() {
        val file = File(store.directory, "Payslip.pdf")
        PdfEngine.protect(makePdf("Plain", pages = 2), "secret", file)
        val state = ReaderState(context.applicationContext, file, scope, store)
        state.open()
        waitUntil { state.locked }
        state.unlock("secret") { }
        waitUntil { state.source != null }

        assertEquals("Payslip extract", runBlocking { state.extract(listOf(1)) }.nameWithoutExtension)
        state.close()
    }

    @Test
    fun fieldsAndMarksAreReadFromTheOpenDocument() = runBlocking {
        val form = File(folder, "Form.pdf").also { FormFixture.write(it) }
        PdfEngine.setField(form, "name", "Sara")
        PdfEngine.stamp(form, 0, Bitmap.createBitmap(20, 20, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.BLUE) }, android.graphics.RectF(0.1f, 0.1f, 0.2f, 0.2f))
        PdfSource(form).use { source ->
            source.render(0, 300)
            assertEquals(PdfEngine.fields(form), source.fields())
            assertEquals(PdfEngine.allMarks(form), source.marks())
            assertFalse(source.restricted)
        }
    }

    @Test
    fun theListSeesAChangedFile() = runBlocking {
        val report = File(store.directory, "Report.pdf").also { makePdf("Report").copyTo(it) }
        store.start()
        assertEquals(1, store.items.first { it.file == report }.pages)
        PdfEngine.addBlankPage(report, 0)
        // A second screen starting does not clean up again.
        val picked = store.temporaryCopy(Uri.fromFile(report))!!
        store.start()
        assertTrue(picked.exists())
        assertEquals(2, store.items.first { it.file == report }.pages)
        store.discardTemporary(picked)
    }
}
