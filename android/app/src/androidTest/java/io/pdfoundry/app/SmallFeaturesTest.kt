package io.pdfoundry.app

import android.graphics.RectF
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.common.PDMetadata
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageFitDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDDocumentOutline
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineItem
import io.pdfoundry.app.data.DocumentStore
import io.pdfoundry.app.data.MetadataEdit
import io.pdfoundry.app.data.OutlineEntry
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.ui.ReaderState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Redo, outline, document info, pins and crop. */
@RunWith(AndroidJUnit4::class)
class SmallFeaturesTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File
    private lateinit var root: File
    private lateinit var outside: FolderFiles
    private lateinit var store: DocumentStore

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "small-features-${System.nanoTime()}").apply { mkdirs() }
        root = File(folder, "app").apply { mkdirs() }
        outside = FolderFiles(context)
        store = DocumentStore(context, outside, root)
    }

    @After
    fun tearDown() {
        folder.deleteRecursively()
    }

    private fun blank(file: File, pages: Int = 1, width: Float = 600f, height: Float = 800f, rotation: Int = 0, block: (PDDocument) -> Unit = {}): File {
        PDDocument().use { document ->
            repeat(pages) { document.addPage(PDPage(PDRectangle(width, height)).apply { this.rotation = rotation }) }
            block(document)
            document.save(file)
        }
        return file
    }

    private fun pageCount(file: File) = PdfSource(file).use { it.pageCount }

    // Redo ---------------------------------------------------------------------------------------

    private fun ReaderState.settled(after: Int) {
        val deadline = System.currentTimeMillis() + 15_000
        while ((version <= after || busy) && System.currentTimeMillis() < deadline) Thread.sleep(20)
        assertTrue("the reader did not finish", version > after && !busy)
    }

    private fun ReaderState.run(action: ReaderState.() -> Unit) {
        val before = version
        action()
        settled(before)
    }

    @Test
    fun redoPutsBackWhatUndoTookAwayAndANewEditClearsIt() {
        val file = blank(File(store.directory, "Report.pdf"))
        val scope = CoroutineScope(Dispatchers.Default)
        val state = ReaderState(context.applicationContext, file, scope, store)
        try {
            state.open()
            state.settled(0)
            assertFalse(state.canRedo)

            state.run { edit { PdfEngine.addBlankPage(it, 0) } }
            state.run { edit { PdfEngine.addBlankPage(it, 0) } }
            assertEquals(3, pageCount(file))
            assertFalse(state.canRedo)

            state.run { undo() }
            state.run { undo() }
            assertEquals(1, pageCount(file))
            assertTrue(state.canRedo)
            assertFalse(state.canUndo)

            state.run { redo() }
            assertEquals(2, pageCount(file))
            assertTrue(state.canUndo)
            assertTrue(state.canRedo)

            state.run { edit { PdfEngine.rotate(it, listOf(0), 90) } }
            assertFalse(state.canRedo)
            // Nothing to redo now: Undo goes back to before the rotation, not to the redone page.
            state.run { undo() }
            assertEquals(2, pageCount(file))
            assertTrue(state.canRedo)
        } finally {
            state.close()
            scope.cancel()
        }
    }

    @Test
    fun redoIsSavedToAFileOpenedInPlace() {
        val real = blank(File(folder, "Lease.pdf"))
        val working = runBlocking { store.open(listOf(Uri.fromFile(real))).single() }
        val scope = CoroutineScope(Dispatchers.Default)
        val state = ReaderState(context.applicationContext, working, scope, store)
        try {
            state.open()
            state.settled(0)
            state.run { edit { PdfEngine.addBlankPage(it, 0) } }
            state.run { undo() }
            assertEquals(1, pageCount(real))
            state.run { redo() }
            assertEquals(2, pageCount(real))
        } finally {
            state.close()
            scope.cancel()
        }
    }

    // Outline ------------------------------------------------------------------------------------

    @Test
    fun theOutlineIsReadNestedWithItsPages() {
        val file = blank(File(folder, "Book.pdf"), pages = 4) { document ->
            fun item(title: String, page: Int) = PDOutlineItem().apply {
                this.title = title
                destination = PDPageFitDestination().apply { this.page = document.getPage(page) }
            }
            val outline = PDDocumentOutline()
            val one = item("Chapter 1", 0).apply { addLast(item("Section 1.1", 1)) }
            outline.addLast(one)
            outline.addLast(item("Chapter 2", 3))
            document.documentCatalog.documentOutline = outline
        }

        assertEquals(
            listOf(OutlineEntry("Chapter 1", 0, 0), OutlineEntry("Section 1.1", 1, 1), OutlineEntry("Chapter 2", 3, 0)),
            PdfEngine.outline(file)
        )
    }

    @Test
    fun aDocumentWithoutAnOutlineHasNone() {
        assertEquals(emptyList<OutlineEntry>(), PdfEngine.outline(blank(File(folder, "Plain.pdf"))))
    }

    // Document info ------------------------------------------------------------------------------

    @Test
    fun metadataRoundTripKeepsOtherKeysAndEmptyFieldsRemoveTheirs() {
        val xmp = "<?xpacket begin='' id='W5M0MpCehiHzreSzNTczkc9d'?><x:xmpmeta xmlns:x='adobe:ns:meta/'/><?xpacket end='w'?>"
        val file = blank(File(folder, "Info.pdf"), pages = 2) { document ->
            document.documentInformation.apply {
                title = "Old title"
                author = "Someone"
                subject = "Old subject"
                producer = "A producer"
                setCustomMetadataValue("Department", "Legal")
            }
            document.documentCatalog.metadata = PDMetadata(document, xmp.byteInputStream())
        }

        PdfEngine.setMetadata(file, MetadataEdit(title = "New title", author = "", subject = "  Fresh  ", keywords = "one, two"))

        val info = PdfEngine.info(file)
        assertEquals("New title", info.title)
        assertEquals("", info.author)
        assertEquals("Fresh", info.subject)
        assertEquals("one, two", info.keywords)
        assertEquals("A producer", info.producer)
        assertEquals(2, info.pages)
        assertEquals(600f, info.firstPage!!.width, 0.01f)
        PDDocument.load(file).use { document ->
            val dictionary = document.documentInformation.cosObject
            assertFalse(dictionary.containsKey(COSName.AUTHOR))
            assertEquals("Legal", document.documentInformation.getCustomMetadataValue("Department"))
            assertEquals(xmp, document.documentCatalog.metadata.exportXMPMetadata().bufferedReader().readText())
        }
    }

    @Test
    fun metadataUpdatesTheMatchingXmpPropertiesAndKeepsTheRest() {
        val xmp = """<?xpacket begin='' id='W5M0MpCehiHzreSzNTczkc9d'?>
<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
<rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:xmp="http://ns.adobe.com/xap/1.0/">
<dc:format>application/pdf</dc:format>
<dc:title><rdf:Alt><rdf:li xml:lang="x-default">Old title</rdf:li></rdf:Alt></dc:title>
<dc:creator><rdf:Seq><rdf:li>Someone</rdf:li></rdf:Seq></dc:creator>
<xmp:CreatorTool>A writer app</xmp:CreatorTool>
</rdf:Description>
<rdf:Description rdf:about="" xmlns:pdf="http://ns.adobe.com/pdf/1.3/" pdf:Keywords="old, words" pdf:Producer="A producer"/>
</rdf:RDF></x:xmpmeta><?xpacket end='w'?>"""
        val file = blank(File(folder, "Xmp.pdf")) { document ->
            document.documentInformation.title = "Old title"
            document.documentCatalog.metadata = PDMetadata(document, xmp.byteInputStream())
        }

        PdfEngine.setMetadata(file, MetadataEdit(title = "New title", author = "", subject = "About it", keywords = "one, two"))

        val written = PDDocument.load(file).use { it.documentCatalog.metadata.exportXMPMetadata().bufferedReader().readText() }
        val parsed = javax.xml.parsers.DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
            .newDocumentBuilder().parse(written.byteInputStream())
        fun texts(namespace: String, name: String): List<String> {
            val nodes = parsed.getElementsByTagNameNS(namespace, name)
            return (0 until nodes.length).map { nodes.item(it).textContent.trim() }
        }
        val dc = "http://purl.org/dc/elements/1.1/"
        val pdf = "http://ns.adobe.com/pdf/1.3/"
        assertEquals(listOf("New title"), texts(dc, "title"))
        assertEquals(emptyList<String>(), texts(dc, "creator"))
        assertEquals(listOf("About it"), texts(dc, "description"))
        assertEquals(listOf("application/pdf"), texts(dc, "format"))
        assertEquals(listOf("A writer app"), texts("http://ns.adobe.com/xap/1.0/", "CreatorTool"))
        // Keywords written as an attribute are updated in place; other attributes stay.
        val keywords = texts(pdf, "Keywords") + (0 until parsed.getElementsByTagNameNS("http://www.w3.org/1999/02/22-rdf-syntax-ns#", "Description").length).mapNotNull {
            (parsed.getElementsByTagNameNS("http://www.w3.org/1999/02/22-rdf-syntax-ns#", "Description").item(it) as org.w3c.dom.Element)
                .getAttributeNodeNS(pdf, "Keywords")?.value
        }
        assertEquals(listOf("one, two"), keywords)
        assertTrue(written.contains("A producer"))
        assertTrue(written.contains("xpacket begin"))
        assertTrue(written.contains("xpacket end"))
        val title = parsed.getElementsByTagNameNS(dc, "title").item(0) as org.w3c.dom.Element
        assertEquals("x-default", (title.getElementsByTagNameNS("http://www.w3.org/1999/02/22-rdf-syntax-ns#", "li").item(0) as org.w3c.dom.Element)
            .getAttributeNS("http://www.w3.org/XML/1998/namespace", "lang"))
    }

    // Pins ---------------------------------------------------------------------------------------

    @Test
    fun pinsKeepTheirOrderAndSurviveARestart() = runBlocking {
        blank(File(store.directory, "A.pdf"))
        blank(File(store.directory, "B.pdf"))
        blank(File(store.directory, "C.pdf"))
        store.refresh()
        val (a, b, _) = store.items.sortedBy { it.name }

        store.pin(b)
        store.pin(a)
        assertEquals(listOf("B", "A"), store.pinned().map { it.name })
        assertTrue(a in store.pinned())

        val restarted = DocumentStore(context, outside, root)
        restarted.refresh()
        assertEquals(listOf("B", "A"), restarted.pinned().map { it.name })

        restarted.unpin(restarted.items.first { it.name == "B" })
        assertEquals(listOf("A"), restarted.pinned().map { it.name })
    }

    @Test
    fun aPinIsDroppedWithItsFileAndFollowsARename() = runBlocking {
        blank(File(store.directory, "A.pdf"))
        val real = blank(File(folder, "Lease.pdf"))
        store.open(listOf(Uri.fromFile(real)))
        store.refresh()
        store.items.forEach { store.pin(it) }
        assertEquals(2, store.pinned().size)

        store.rename(store.items.first { it.name == "A" }, "Renamed")
        assertEquals(listOf("Renamed", "Lease").sorted(), store.pinned().map { it.name }.sorted())

        // Removing the link, or the file disappearing, drops the pin.
        store.delete(store.items.filter { it.inPlace })
        File(store.directory, "Renamed.pdf").delete()
        store.refresh()
        assertEquals(emptyList<String>(), store.pinned().map { it.name })
        assertTrue("pinning never touches the real file", real.exists())
    }

    // Crop ---------------------------------------------------------------------------------------

    private fun cropBox(file: File, page: Int = 0): PDRectangle = PDDocument.load(file).use { it.getPage(page).cropBox }

    @Test
    fun cropSetsTheBoxInUnrotatedCoordinates() {
        val file = blank(File(folder, "Plain.pdf"))
        // The top-left quarter as displayed.
        PdfEngine.crop(file, listOf(0), RectF(0f, 0f, 0.5f, 0.5f))
        val box = cropBox(file)
        assertEquals(0f, box.lowerLeftX, 0.01f)
        assertEquals(400f, box.lowerLeftY, 0.01f)
        assertEquals(300f, box.upperRightX, 0.01f)
        assertEquals(800f, box.upperRightY, 0.01f)
    }

    @Test
    fun cropOnARotatedPageFollowsWhatIsShown() {
        // 600 x 800 turned 90° clockwise: shown 800 wide and 600 tall; its left half is the page's bottom half.
        val file = blank(File(folder, "Turned.pdf"), rotation = 90)
        PdfEngine.crop(file, listOf(0), RectF(0f, 0f, 0.5f, 1f))
        val box = cropBox(file)
        assertEquals(0f, box.lowerLeftX, 0.01f)
        assertEquals(0f, box.lowerLeftY, 0.01f)
        assertEquals(600f, box.upperRightX, 0.01f)
        assertEquals(400f, box.upperRightY, 0.01f)
        PdfSource(file).use { assertEquals(android.util.Size(400, 600), it.sizes[0]) }

        // 270°: the left half shown is the page's top half.
        val other = blank(File(folder, "Turned270.pdf"), rotation = 270)
        PdfEngine.crop(other, listOf(0), RectF(0f, 0f, 0.5f, 1f))
        val top = cropBox(other)
        assertEquals(400f, top.lowerLeftY, 0.01f)
        assertEquals(800f, top.upperRightY, 0.01f)
    }

    @Test
    fun cropIsClampedToTheMediaBoxAndResetPutsItBack() {
        val file = blank(File(folder, "Pages.pdf"), pages = 3)
        PdfEngine.crop(file, listOf(0, 2), RectF(-0.2f, 0.1f, 1.3f, 0.9f))
        val box = cropBox(file)
        assertEquals(0f, box.lowerLeftX, 0.01f)
        assertEquals(600f, box.upperRightX, 0.01f)
        assertEquals(80f, box.lowerLeftY, 0.01f)
        assertEquals(720f, box.upperRightY, 0.01f)
        assertEquals(800f, cropBox(file, 1).height, 0.01f)
        assertEquals(640f, cropBox(file, 2).height, 0.01f)

        PdfEngine.resetCrop(file, listOf(0, 1, 2))
        (0..2).forEach { page ->
            val reset = cropBox(file, page)
            assertEquals(600f, reset.width, 0.01f)
            assertEquals(800f, reset.height, 0.01f)
        }
        assertNotNull(PdfEngine.info(file).firstPage)
    }
}
