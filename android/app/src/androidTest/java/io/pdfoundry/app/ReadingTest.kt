package io.pdfoundry.app

import android.content.res.XmlResourceParser
import android.graphics.RectF
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSInteger
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSString
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission
import com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.interactive.action.PDActionURI
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationLink
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageXYZDestination
import io.pdfoundry.app.data.DocumentStore
import io.pdfoundry.app.data.FieldKind
import io.pdfoundry.app.data.FormField
import io.pdfoundry.app.data.LinkTarget
import io.pdfoundry.app.data.NumberFormat
import io.pdfoundry.app.data.PageNumberStyle
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.data.TextWord
import io.pdfoundry.app.ui.PageDrag
import io.pdfoundry.app.ui.readingText
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** What reading needs from a document: its links, where searched words are, the text to copy, the page last read. */
@RunWith(AndroidJUnit4::class)
class ReadingTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "reading-test-${System.nanoTime()}").apply { mkdirs() }
    }

    @After
    fun tearDown() {
        folder.deleteRecursively()
    }

    /** Letter pages that each say "Page N of the report", changed by [edit] before saving. */
    private fun makePdf(pages: Int = 3, rotation: Int = 0, edit: (PDDocument) -> Unit = { }): File {
        val file = File(folder, "${System.nanoTime()}.pdf")
        PDDocument().use { document ->
            repeat(pages) { index ->
                val page = PDPage(PDRectangle.LETTER)
                page.rotation = rotation
                document.addPage(page)
                PDPageContentStream(document, page).use { stream ->
                    stream.beginText()
                    stream.setFont(PDType1Font.HELVETICA, 20f)
                    stream.newLineAtOffset(72f, 500f)
                    stream.showText("Page ${index + 1} of the report")
                    stream.endText()
                }
            }
            edit(document)
            document.save(file)
        }
        return file
    }

    private fun link(document: PDDocument, page: Int, y: Float, set: (PDAnnotationLink) -> Unit) {
        val target = document.getPage(page)
        target.annotations = target.annotations + PDAnnotationLink().apply { rectangle = PDRectangle(72f, y, 100f, 20f); set(this) }
    }

    private fun links(file: File) = runBlocking { PdfSource(file).use { it.links() } }

    @Test
    fun linksLeadToPagesAndAddresses() {
        val file = makePdf { document ->
            link(document, 0, 700f) { it.destination = PDPageXYZDestination().apply { page = document.getPage(2); top = 396 } }
            link(document, 0, 650f) { it.cosObject.setItem(COSName.DEST, COSString("chapter")) }
            link(document, 0, 600f) { it.action = PDActionURI().apply { uri = "https://example.com/a?b=c" } }
            link(document, 0, 550f) { it.action = PDActionURI().apply { uri = "MAILTO:someone@example.com" } }
            link(document, 0, 500f) { it.action = PDActionURI().apply { uri = "file:///etc/hosts" } }
            link(document, 0, 450f) { it.action = PDActionURI().apply { uri = "javascript:alert(1)" } }
            link(document, 0, 400f) { it.cosObject.setItem(COSName.DEST, COSString("missing")) }
            // A name from the catalog's old list of names.
            document.documentCatalog.cosObject.setItem(COSName.DESTS, COSDictionary().apply {
                setItem(COSName.getPDFName("chapter"), COSArray().apply { add(document.getPage(1).cosObject); add(COSName.getPDFName("Fit")) })
            })
        }
        PDDocument.load(file).use { document ->
            // Names in a string are looked up in the name tree.
            document.documentCatalog.cosObject.removeItem(COSName.DESTS)
            document.documentCatalog.cosObject.setItem(COSName.NAMES, COSDictionary().apply {
                setItem(COSName.DESTS, COSDictionary().apply {
                    setItem(COSName.NAMES, COSArray().apply {
                        add(COSString("chapter"))
                        add(COSArray().apply { add(document.getPage(1).cosObject); add(COSName.getPDFName("Fit")) })
                    })
                })
            })
            document.save(file)
        }

        val found = links(file)

        assertEquals(setOf(0), found.keys)
        val targets = found.getValue(0).map { it.target }
        assertEquals(LinkTarget.Page(2, 0.5f), targets[0])
        assertEquals(LinkTarget.Page(1), targets[1])
        assertEquals(LinkTarget.Address("https://example.com/a?b=c"), targets[2])
        assertEquals(LinkTarget.Address("MAILTO:someone@example.com"), targets[3])
        for (other in 4..6) assertTrue("${targets[other]}", targets[other] is LinkTarget.Nowhere)
        val area = found.getValue(0)[0].areas.single()
        assertEquals(72f / 612, area.left, 0.001f)
        assertEquals(1f - 720f / 792, area.top, 0.001f)
    }

    @Test
    fun aLinkOnTwoLinesIsTwoPlaces() {
        val file = makePdf(1, rotation = 90) { document ->
            link(document, 0, 100f) {
                it.rectangle = PDRectangle(100f, 100f, 200f, 60f)
                it.action = PDActionURI().apply { uri = "https://example.com" }
                it.cosObject.setItem(COSName.getPDFName("QuadPoints"), COSArray().apply {
                    listOf(200, 160, 300, 160, 200, 140, 300, 140, 100, 120, 150, 120, 100, 100, 150, 100).forEach { number -> add(COSInteger.get(number.toLong())) }
                })
            }
        }
        val areas = links(file).getValue(0).single().areas

        assertEquals(2, areas.size)
        // Turned a quarter: up the page is to the right, and its left is the top.
        fun same(area: RectF, left: Float, top: Float, right: Float, bottom: Float) =
            assertTrue("$area", listOf(area.left * 792 - left, area.top * 612 - top, area.right * 792 - right, area.bottom * 612 - bottom).all { kotlin.math.abs(it) < 0.1f })
        same(areas[0], 140f, 200f, 160f, 300f)
        same(areas[1], 100f, 100f, 120f, 150f)
    }

    @Test
    fun searchSaysWhereTheWordsAre() {
        for (rotation in listOf(0, 90)) {
            val file = makePdf(rotation = rotation)
            val hits = PdfEngine.search(file, "The  Report")
            assertEquals(listOf(0, 1, 2), hits.map { it.page })
            val words = PdfEngine.words(file, 1).filter { it.text == "the" || it.text == "report" }
            val expected = RectF(words[0].rect).apply { union(words[1].rect) }
            val place = RectF(hits[1].words.first().rect).apply { hits[1].words.forEach { union(it.rect) } }
            assertEquals(expected.left, place.left, 0.002f)
            assertEquals(expected.right, place.right, 0.002f)
            assertEquals(expected.top, place.top, 0.002f)
            assertEquals(expected.bottom, place.bottom, 0.002f)
        }
    }

    @Test
    fun aSearchNobodyWaitsForStops() {
        var pages = 0
        assertEquals(0, PdfEngine.search(makePdf(3), "report") { pages++ > 0 }.drop(1).size)
        assertEquals(2, pages)
    }

    private fun word(text: String, left: Float, top: Float = 0.1f) = TextWord(text, RectF(left, top, left + 0.1f, top + 0.02f))

    @Test
    fun copiedTextReadsAsOnThePage() {
        assertEquals("Alpha Beta\nGamma", readingText(listOf(word("Alpha", 0.1f), word("Beta", 0.21f), word("Gamma", 0.1f, 0.2f)), 0.77f))
        // Arabic is drawn from the left: the last letter of the last word comes first.
        val drawn = listOf(word("مالس", 0.1f), word("ابحرم", 0.21f))
        assertEquals("مرحبا سلام", readingText(drawn, 0.77f))
        // The words themselves may be in reading order already, from right to left.
        assertEquals("مرحبا سلام", readingText(listOf(word("ابحرم", 0.21f), word("مالس", 0.1f)), 0.77f))
        // One letter for two, as many fonts draw them.
        assertEquals("final", readingText(listOf(word("\uFB01nal", 0.1f)), 0.77f))
    }

    @Test
    fun anAuthorCanRefuseCopying() {
        val file = makePdf { document ->
            document.protect(StandardProtectionPolicy("owner", "", AccessPermission().apply { setCanExtractContent(false) }))
        }
        assertFalse(PdfSource(file).use { it.copyable })
        assertTrue(PdfSource(makePdf()).use { it.copyable })
        assertFalse(PdfEngine.allowsCopying(file, ""))
        assertTrue(PdfEngine.allowsCopying(file, "owner"))
    }

    @Test
    fun severalPagesMoveTogether() {
        fun order(pages: List<Int>, to: Int): List<Int> {
            val file = makePdf(6)
            PdfEngine.move(file, pages, to)
            return PDDocument.load(file).use { document ->
                (1..document.numberOfPages).map { page ->
                    com.tom_roush.pdfbox.text.PDFTextStripper().apply { startPage = page; endPage = page }.getText(document).trim().removePrefix("Page ").substringBefore(' ').toInt()
                }
            }
        }
        assertEquals(listOf(6, 1, 2, 3, 4, 5), order(listOf(5), 0))
        assertEquals(listOf(2, 5, 1, 3, 4, 6), order(listOf(1, 4), 0))
        assertEquals(listOf(1, 3, 2, 5, 4, 6), order(listOf(1, 4), 2))
        assertEquals(listOf(3, 4, 5, 6, 1, 2), order(listOf(0, 1), 4))
        assertEquals("too far is the end", listOf(2, 3, 4, 5, 6, 1), order(listOf(0), 40))
        assertEquals((1..6).toList(), order((0..5).toList(), 0))
    }

    @Test
    fun draggedPagesTakeThePlaceUnderTheFinger() {
        val start = PageDrag((0..5).toList(), setOf(1, 4))
        assertEquals(listOf(1, 4, 0, 2, 3, 5), start.over(0).order)
        assertEquals(listOf(0, 2, 3, 1, 4, 5), start.over(3).order)
        assertEquals(3, start.over(3).place)
        assertEquals(listOf(0, 2, 3, 5, 1, 4), start.over(3).over(5).order)
        assertEquals("over itself nothing changes", start, start.over(4))
    }

    @Test
    fun theLastPageReadIsKept() = runBlocking {
        val store = DocumentStore(context, root = folder)
        val file = File(store.directory, "Manual.pdf")
        makePdf(5).copyTo(file)
        store.refresh()
        assertEquals(0, store.lastPage(file))

        store.rememberPage(file, 3)

        assertEquals("after the app was closed", 3, DocumentStore(context, root = folder).lastPage(file))
        store.rename(store.items.single(), "Handbook")
        val renamed = File(store.directory, "Handbook.pdf")
        assertEquals(3, store.lastPage(renamed))
        // Only the number and which document it is.
        assertEquals("{\"doc:Handbook.pdf\":3}", File(folder, "pages.json").readText())
        store.delete(store.items)
        assertEquals("{}", File(folder, "pages.json").readText())
    }

    @Test
    fun formatExamplesUseThisDocument() {
        assertEquals("1 of 7", PageNumberStyle(format = NumberFormat.Of).example(7))
        assertEquals("Page 3 of 8", PageNumberStyle(format = NumberFormat.PageOf, startAt = 3, skipFirst = true).example(7))
        assertEquals("Page 1", PageNumberStyle(format = NumberFormat.Page, skipFirst = true).example(1))
    }

    @Test
    fun fieldsHaveNamesForPeople() {
        fun field(name: String, tooltip: String? = null, on: String? = null, widget: Int = 0, widgets: Int = 1) =
            FormField(name, FieldKind.Radio, 0, RectF(), "", onValue = on, tooltip = tooltip, widget = widget, widgets = widgets)
        assertEquals("f1_1", field("topmostSubform[0].Page1[0].f1_1[0]").title)
        assertEquals("First name", field("a.b", tooltip = "First name").title)
        assertEquals("Yes, 1 of 2", field("a", on = "Yes", widgets = 2).option)
        assertEquals("2 of 2", field("a", on = "1", widget = 1, widgets = 2).option)
        assertEquals(null, field("a", on = "Yes").option)
    }

    /** The elements of a rules file with their section, domain, path and flags. */
    private fun rules(id: Int): List<List<String?>> {
        val found = mutableListOf<List<String?>>()
        var section: String? = null
        context.resources.getXml(id).use { xml ->
            while (xml.next() != XmlResourceParser.END_DOCUMENT) if (xml.eventType == XmlResourceParser.START_TAG) {
                if (xml.name == "include" || xml.name == "exclude") {
                    found += listOf(section, xml.name, xml.getAttributeValue(null, "domain"), xml.getAttributeValue(null, "path"), xml.getAttributeValue(null, "requireFlags"))
                } else section = xml.name
            }
        }
        return found
    }

    @Test
    fun onlyTheSettingsAreBackedUpToTheCloud() {
        val cloud = rules(R.xml.data_extraction_rules).filter { it[0] == "cloud-backup" }
        assertEquals(listOf(listOf("cloud-backup", "include", "sharedpref", "settings.xml", null)), cloud)
        // Android 9 to 11: everything but the settings only goes from phone to phone.
        val older = rules(R.xml.backup_rules).filter { it[1] == "include" && it[4] != "deviceToDeviceTransfer" }
        assertEquals(listOf(listOf("full-backup-content", "include", "sharedpref", "settings.xml", null)), older)
    }
}
