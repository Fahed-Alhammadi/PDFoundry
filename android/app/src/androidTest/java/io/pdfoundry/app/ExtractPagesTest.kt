package io.pdfoundry.app

import android.graphics.Paint
import android.graphics.pdf.PdfDocument
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.graphics.optionalcontent.PDOptionalContentGroup
import com.tom_roush.pdfbox.pdmodel.graphics.optionalcontent.PDOptionalContentProperties
import io.pdfoundry.app.data.DocumentStore
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfSource
import java.io.File
import java.security.MessageDigest
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Extract Pages from the Tools tab: a new document with the chosen pages; the source is never changed. */
@RunWith(AndroidJUnit4::class)
class ExtractPagesTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File
    private lateinit var outsideFolder: File
    private lateinit var root: File
    private lateinit var outside: FolderFiles
    private lateinit var store: DocumentStore

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "extract-test-${System.nanoTime()}")
        outsideFolder = File(folder, "Contracts").apply { mkdirs() }
        root = File(folder, "app").apply { mkdirs() }
        outside = FolderFiles(context)
        store = DocumentStore(context, outside, root)
    }

    @After
    fun tearDown() {
        folder.deleteRecursively()
    }

    private fun makePdf(name: String, pages: Int, into: File = outsideFolder): File {
        val document = PdfDocument()
        val paint = Paint().apply { textSize = 24f }
        repeat(pages) { index ->
            val page = document.startPage(PdfDocument.PageInfo.Builder(612, 792, index + 1).create())
            page.canvas.drawText("$name page ${index + 1}", 72f, 96f, paint)
            document.finishPage(page)
        }
        return File(into, "$name.pdf").also { file ->
            file.outputStream().use { document.writeTo(it) }
            document.close()
        }
    }

    private fun md5(file: File) = MessageDigest.getInstance("MD5").digest(file.readBytes()).joinToString("") { "%02x".format(it) }
    private fun pageCount(file: File) = PdfSource(file).use { it.pageCount }

    @Test
    fun extractingFromAFileOpenedInPlaceLeavesItUnchanged() = runBlocking {
        val lease = makePdf("Lease", 3)
        val working = store.open(listOf(Uri.fromFile(lease))).single()
        val realBefore = md5(lease)
        val workingBefore = working.readBytes()
        val stampBefore = lease.lastModified()

        val extracted = store.extractPages(working, listOf(0, 2))

        assertEquals("the real file is untouched", realBefore, md5(lease))
        assertEquals(stampBefore, lease.lastModified())
        assertArrayEquals("the working copy is untouched", workingBefore, working.readBytes())
        assertEquals(listOf("Lease.pdf"), outsideFolder.list()!!.toList())

        // The new document is in the library with the chosen pages, in order.
        assertEquals(store.directory, extracted.parentFile)
        assertEquals("named like on iOS", "Lease (pages)", extracted.nameWithoutExtension)
        assertEquals(2, pageCount(extracted))
        assertEquals(listOf(0), PdfEngine.search(extracted, "Lease page 1").map { it.page })
        assertEquals(listOf(1), PdfEngine.search(extracted, "Lease page 3").map { it.page })
        // The source is not added to the library a second time: only the extract is new there.
        assertEquals(listOf(extracted), store.directory.listFiles()!!.toList())
        assertEquals(2, store.items.size)
        assertTrue(store.items.any { it.file == extracted && !it.inPlace })
    }

    @Test
    fun aFileChangedByAnotherAppIsShownAndExtractedAsItIsNow() = runBlocking {
        val lease = makePdf("Lease", 2)
        val working = store.open(listOf(Uri.fromFile(lease))).single()
        // Another app adds a page; the working copy has not caught up yet.
        PdfEngine.addBlankPage(lease, 1)
        lease.setLastModified(lease.lastModified() + 5_000)
        val realBefore = md5(lease)

        // The page picker brings the working copy up to date first, so the pages shown are the pages extracted.
        assertTrue(store.syncForReading(working))
        assertEquals(3, pageCount(working))
        val extracted = store.extractPages(working, listOf(0, 1, 2))

        assertEquals(3, pageCount(extracted))
        assertEquals(realBefore, md5(lease))
    }

    @Test
    fun aHalfWrittenRealFileIsNeitherReadNorWritten() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = store.open(listOf(Uri.fromFile(lease))).single()
            PdfEngine.addBlankPage(working, 0)
            // The save to the real file is cut short: it is now half-written.
            outside.cutShort = true
            assertThrows(java.io.IOException::class.java) { runBlocking { store.push(working) } }
            outside.cutShort = false
            val halfWritten = md5(lease)
            lease.setLastModified(lease.lastModified() + 5_000)

            assertTrue(store.syncForReading(working))

            assertEquals("the real file is not touched (finishing the save is the reader's job)", halfWritten, md5(lease))
            assertEquals("the working copy keeps the full document", 2, pageCount(working))
            assertEquals(2, pageCount(store.extractPages(working, listOf(0, 1))))
        }
    }

    @Test
    fun aFilePickedFromFilesForExtractingIsNotListed() = runBlocking {
        val lease = makePdf("Lease", 3)
        val before = md5(lease)

        val picked = store.temporaryCopy(Uri.fromFile(lease))!!
        val extracted = store.extractPages(picked, listOf(1))
        store.discardTemporary(picked)

        assertEquals(before, md5(lease))
        assertEquals("Lease (pages)", extracted.nameWithoutExtension)
        assertEquals(1, pageCount(extracted))
        // Only the new document is listed: the picked file was neither opened in place nor imported.
        assertEquals(listOf(extracted), store.items.map { it.file })
        assertEquals(emptySet<Uri>(), outside.kept())
        assertTrue(!picked.exists())
    }

    @Test
    fun aPickedFileThatIsNotAPdfIsRefused() = runBlocking {
        val notes = File(outsideFolder, "Notes.pdf").apply { writeText("plain text") }
        assertEquals(null, store.temporaryCopy(Uri.fromFile(notes)))
    }

    @Test
    fun filesPickedFromFilesForAMergeAreUsedForThatMergeOnly() = runBlocking {
        val first = makePdf("First", 1)
        val second = makePdf("Second", 2)
        val before = md5(first) to md5(second)

        val picked = listOf(first, second).map { store.itemFor(store.temporaryCopy(Uri.fromFile(it))!!) }
        assertEquals(listOf("First", "Second"), picked.map { it.name })
        assertEquals(listOf(1, 2), picked.map { it.pages })
        val merged = store.merge(picked, "Joined", deleteOriginals = false)
        picked.forEach { store.discardTemporary(it.file) }

        assertEquals(3, pageCount(merged))
        assertEquals("only the merged document is listed", listOf(merged), store.items.map { it.file })
        assertEquals(emptySet<Uri>(), outside.kept())
        assertEquals(before, md5(first) to md5(second))
        picked.forEach { assertTrue(!it.file.exists()) }
    }

    @Test
    fun aLockedFileThatCannotBeOpenedLeavesNothingOpen() {
        val locked = File(folder, "Locked.pdf")
        com.tom_roush.pdfbox.pdmodel.PDDocument().use { document ->
            document.addPage(com.tom_roush.pdfbox.pdmodel.PDPage())
            document.protect(com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy("owner", "secret", com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission()))
            document.save(locked)
        }
        fun openFiles() = File("/proc/self/fd").list()!!.size
        repeat(5) { runCatching { PdfSource(locked) } }
        val before = openFiles()

        repeat(40) { assertTrue(runCatching { PdfSource(locked) }.isFailure) }

        assertTrue("open files went from $before to ${openFiles()}", openFiles() - before < 5)
    }

    @Test
    fun leftoverTemporaryFilesAreClearedAtStart() = runBlocking {
        val picked = File(context.cacheDir, "picked/left-over/Old.pdf").apply { parentFile!!.mkdirs(); writeText("x") }
        val download = File(context.cacheDir, "extract-left-over.pdf").apply { writeText("x") }

        store.start()

        assertTrue(!picked.exists())
        assertTrue(!download.exists())
    }

    @Test
    fun extractingFromALibraryDocumentLeavesItUnchanged() = runBlocking {
        val report = makePdf("Report", 4, into = store.directory)
        store.refresh()
        val before = md5(report)

        val extracted = store.extractPages(report, listOf(3, 1))

        assertEquals(before, md5(report))
        assertEquals(2, pageCount(extracted))
        assertEquals("Report (pages)", extracted.nameWithoutExtension)
        assertEquals(listOf(0), PdfEngine.search(extracted, "Report page 2").map { it.page })
    }

    @Test
    fun aLayerThatIsOffStaysOff() = runBlocking {
        val plan = File(store.directory, "Plan.pdf")
        PDDocument().use { document ->
            val draft = PDOptionalContentGroup("Draft")
            document.documentCatalog.ocProperties = PDOptionalContentProperties().apply { addGroup(draft); setGroupEnabled("Draft", false) }
            repeat(2) {
                val page = PDPage(PDRectangle.LETTER)
                document.addPage(page)
                PDPageContentStream(document, page).use { content ->
                    content.beginMarkedContent(COSName.OC, draft)
                    content.addRect(100f, 100f, 300f, 300f)
                    content.fill()
                    content.endMarkedContent()
                }
            }
            document.save(plan)
        }

        for (made in listOf(store.extractPages(plan, listOf(1))) + store.split(plan, listOf(listOf(0), listOf(1)), null)) {
            PDDocument.load(made).use { document ->
                val layers = document.documentCatalog.ocProperties
                assertTrue("nothing says that the layer is off", layers != null && !layers.isGroupEnabled("Draft"))
                val used = document.getPage(0).resources.let { it.getProperties(it.propertiesNames.single()) }
                assertTrue("the page uses another copy of the layer", layers.getGroup("Draft").cosObject === used.cosObject)
            }
            val shown = PdfSource(made).use { it.render(0, 612) }!!
            assertEquals("the hidden layer shows", android.graphics.Color.WHITE, shown.getPixel(250, 542))
        }
    }

    @Test
    fun layersOfOtherPagesStayBehind() = runBlocking {
        val plan = File(store.directory, "Plan.pdf")
        PDDocument().use { document ->
            val groups = listOf("Electricity", "Offer Smith", "Print only").map { PDOptionalContentGroup(it) }
            val properties = PDOptionalContentProperties().apply { groups.forEach { addGroup(it) } }
            properties.setGroupEnabled("Electricity", false)
            properties.setGroupEnabled("Offer Smith", false)
            val shown = properties.cosObject.getDictionaryObject(COSName.D) as com.tom_roush.pdfbox.cos.COSDictionary
            fun list(vararg items: com.tom_roush.pdfbox.cos.COSBase) = com.tom_roush.pdfbox.cos.COSArray().apply { items.forEach { add(it) } }
            shown.setItem("Order", list(com.tom_roush.pdfbox.cos.COSString("Heading of the plan"), list(*groups.map { it.cosObject }.toTypedArray())))
            shown.setItem("RBGroups", list(list(groups[0].cosObject, groups[1].cosObject)))
            shown.setItem("AS", list(com.tom_roush.pdfbox.cos.COSDictionary().apply { setName("Event", "Print"); setItem("Category", list(COSName.getPDFName("Print"))); setItem("OCGs", list(groups[1].cosObject, groups[2].cosObject)) }))
            properties.cosObject.setItem("Configs", list(com.tom_roush.pdfbox.cos.COSDictionary().apply { setString("Name", "Set for the bank") }))
            document.documentCatalog.ocProperties = properties
            // One list of resources for all pages, as many programs write it.
            val shared = com.tom_roush.pdfbox.pdmodel.PDResources()
            for (group in listOf(groups[0], groups[1], null)) {
                val page = PDPage(PDRectangle.LETTER).apply { resources = shared }
                document.addPage(page)
                PDPageContentStream(document, page).use { content ->
                    group?.let { content.beginMarkedContent(COSName.OC, it) }
                    content.addRect(100f, 100f, 300f, 300f)
                    content.fill()
                    group?.let { content.endMarkedContent() }
                }
            }
            // A mark on the first page is on a layer too.
            document.getPage(0).annotations = listOf(com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationLink().apply { rectangle = PDRectangle(10f, 10f, 50f, 50f); cosObject.setItem(COSName.OC, groups[2]) })
            document.save(plan)
        }
        fun raw(file: File) = PDDocument.load(file).use { document ->
            java.io.ByteArrayOutputStream().also { document.save(it) }.toString("ISO-8859-1")
        }
        for (label in listOf("Offer Smith", "Heading of the plan", "Set for the bank")) assertTrue("the test must see $label", raw(plan).contains(label))

        val first = store.extractPages(plan, listOf(0))
        for (label in listOf("Offer Smith", "Heading of the plan", "Set for the bank")) assertTrue("$label went along", !raw(first).contains(label))
        PDDocument.load(first).use { document ->
            val layers = document.documentCatalog.ocProperties
            assertEquals(setOf("Electricity", "Print only"), layers.groupNames.toSet())
            assertTrue(!layers.isGroupEnabled("Electricity"))
            assertTrue(layers.isGroupEnabled("Print only"))
        }
        assertEquals("the hidden layer shows", android.graphics.Color.WHITE, PdfSource(first).use { it.render(0, 612) }!!.getPixel(250, 542))
        // A page without layers says nothing about any.
        val last = store.split(plan, listOf(listOf(2)), null).single()
        PDDocument.load(last).use { assertTrue(it.documentCatalog.cosObject.getDictionaryObject("OCProperties") == null) }
    }
}
