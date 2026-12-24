package io.pdfoundry.app

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.RectF
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSInteger
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSObject
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.cos.COSString
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.PDResources
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDDocumentOutline
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineItem
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDAcroForm
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDTextField
import com.tom_roush.pdfbox.text.PDFTextStripper
import io.pdfoundry.app.data.PagePoint
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.data.Redaction
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Pages that are not in a file must not be found in it, whatever pointed at them, and the pages that are
 * in it keep all they had.
 */
@RunWith(AndroidJUnit4::class)
class PageRemovalTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File
    private val words = listOf("Alphaword", "Bravoword", "Charlieword", "Deltaword")

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "removal-test-${System.nanoTime()}").apply { mkdirs() }
    }

    @After
    fun tearDown() {
        folder.deleteRecursively()
    }

    private fun name(text: String) = COSName.getPDFName(text)
    private fun dict(vararg entries: Pair<String, COSBase>) = COSDictionary().apply { entries.forEach { (key, value) -> setItem(name(key), value) } }
    private fun array(vararg items: COSBase) = COSArray().apply { items.forEach { add(it) } }
    private fun text(value: String) = COSString(value)

    private fun plain(pages: Int = 4): PDDocument = PDDocument().also { document ->
        repeat(pages) { index ->
            val page = PDPage(PDRectangle.LETTER)
            document.addPage(page)
            PDPageContentStream(document, page).use { stream ->
                stream.beginText()
                stream.setFont(PDType1Font.HELVETICA, 24f)
                stream.newLineAtOffset(72f, 600f)
                stream.showText("Text ${words[index]} end")
                stream.endText()
            }
        }
    }

    private fun save(document: PDDocument, name: String) = File(folder, "$name.pdf").also { file -> document.use { it.save(file) } }

    private fun link(target: COSBase, key: String = "Dest") = dict("Type" to COSName.ANNOT, "Subtype" to name("Link"), "Rect" to array(COSInteger.get(72), COSInteger.get(500), COSInteger.get(172), COSInteger.get(520)), key to target)

    /**
     * Four pages, everything linked with everything: links by page, by action and by name, bookmarks, a form
     * with a field on every page and one group, a structure tree with spoken text, article threads.
     */
    private fun linked(): File {
        val document = plain()
        val pages = (0..3).map { document.getPage(it).cosObject }
        fun to(index: Int) = array(pages[index], name("Fit"))
        val catalog = document.documentCatalog
        catalog.cosObject.setItem(name("Names"), dict("Dests" to dict("Kids" to array(
            dict("Limits" to array(text("a"), text("b ${words[1]}")), "Names" to array(text("a"), to(0), text("b ${words[1]}"), to(1))),
            dict("Limits" to array(text("c"), text("d")), "Names" to array(text("c"), dict("D" to to(2)), text("d"), to(3)))
        ))))
        for (index in 0..3) {
            val marks = COSArray()
            for (other in 0..3) if (other != index) {
                marks.add(link(to(other)))
                marks.add(link(dict("S" to name("GoTo"), "D" to to(other)), "A"))
            }
            marks.add(link(dict("S" to name("GoTo"), "D" to text("b ${words[1]}")), "A"))
            marks.add(link(text("c")))
            marks.add(link(dict("S" to name("URI"), "URI" to text("https://example.com")), "A"))
            pages[index].setItem(COSName.ANNOTS, marks)
        }
        catalog.documentOutline = PDDocumentOutline().apply {
            fun item(title: String, index: Int) = PDOutlineItem().apply { this.title = title; cosObject.setItem(name("Dest"), to(index)) }
            addLast(item("First", 0))
            // The second page's entry has one under it for the third page.
            addLast(item("Chapter", 1).also { it.addLast(item("Section", 2)) })
            addLast(item("About ${words[1]}", 1))
            addLast(item("Last", 3))
        }
        val form = PDAcroForm(document)
        catalog.acroForm = form
        form.defaultResources = PDResources().apply { put(name("Helv"), PDType1Font.HELVETICA) }
        form.defaultAppearance = "/Helv 12 Tf 0 g"
        val fields = (0..3).map { index ->
            PDTextField(form).apply {
                partialName = "field$index"
                val widget = widgets.first()
                widget.rectangle = PDRectangle(72f, 400f, 200f, 24f)
                widget.page = document.getPage(index)
                (pages[index].getDictionaryObject(COSName.ANNOTS) as COSArray).add(cosObject)
            }
        }
        form.fields = fields
        fields.forEachIndexed { index, field -> field.setValue("Value ${words[index]}") }
        // The fields of the first three pages are one group.
        val group = dict("T" to text("group"), "Kids" to array(*fields.take(3).map { it.cosObject }.toTypedArray()))
        fields.take(3).forEach { it.cosObject.setItem(COSName.PARENT, group) }
        form.cosObject.setItem(COSName.FIELDS, array(group, fields[3].cosObject))
        form.cosObject.setItem(name("CO"), array(fields[0].cosObject, fields[1].cosObject, fields[3].cosObject))
        // The structure: a paragraph per page, one that runs from page 2 to page 3, and the tables that lead back to them.
        val root = dict("Type" to name("StructTreeRoot"))
        val paragraphs = (0..3).map { index -> dict("Type" to name("StructElem"), "S" to name("P"), "P" to root, "Pg" to pages[index], "K" to COSInteger.get(0), "ActualText" to text("Spoken ${words[index]}")) }
        val across = dict("Type" to name("StructElem"), "S" to name("P"), "P" to root, "Pg" to pages[1], "ActualText" to text("Spoken ${words[1]} on"),
            "K" to array(COSInteger.get(1), dict("Type" to name("MCR"), "Pg" to pages[2], "MCID" to COSInteger.get(1))))
        root.setItem(name("K"), array(*paragraphs.toTypedArray(), across))
        root.setItem(name("ParentTree"), dict("Nums" to array(COSInteger.get(0), array(paragraphs[0]), COSInteger.get(1), array(paragraphs[1], across), COSInteger.get(2), array(paragraphs[2], across), COSInteger.get(3), array(paragraphs[3]))))
        catalog.cosObject.setItem(name("StructTreeRoot"), root)
        pages.forEachIndexed { index, page -> page.setInt(name("StructParents"), index) }
        // An article that runs through all pages.
        val beads = pages.map { dict("P" to it) }
        beads.forEachIndexed { index, bead -> bead.setItem(name("N"), beads[(index + 1) % 4]); pages[index].setItem(name("B"), array(bead)) }
        catalog.cosObject.setItem(name("Threads"), array(dict("F" to beads[0])))
        return save(document, "Linked")
    }

    private fun load(file: File, password: String? = null) = if (password == null) PDDocument.load(file) else PDDocument.load(file, password)

    /** Where [word] still is: decoded streams and strings, in every object of the file. */
    private fun traces(file: File, word: String, password: String? = null): List<String> {
        val found = mutableListOf<String>()
        load(file, password).use { document ->
            val seen = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<Any, Boolean>())
            fun visit(base: COSBase?, where: String) {
                val value = (base as? COSObject)?.`object` ?: base
                if (value == null || !seen.add(value)) return
                if (value is COSStream) {
                    val decoded = runCatching { value.createInputStream().use { it.readBytes() } }.getOrDefault(ByteArray(0))
                    if (String(decoded, Charsets.ISO_8859_1).contains(word)) found += "stream in $where"
                }
                when (value) {
                    is COSDictionary -> value.entrySet().forEach { (key, item) -> if (key.name.contains(word)) found += "name in $where"; visit(item, "$where/${key.name}") }
                    is COSArray -> for (i in 0 until value.size()) visit(value.get(i), "$where[$i]")
                    is COSString -> if (value.string.contains(word)) found += "string in $where"
                    else -> Unit
                }
            }
            document.document.objects.forEach { visit(it, "object ${it.objectNumber}") }
            visit(document.document.trailer, "trailer")
        }
        return found
    }

    private fun pageText(file: File, page: Int, password: String? = null) = load(file, password).use { document ->
        PDFTextStripper().apply { startPage = page + 1; endPage = page + 1 }.getText(document).trim()
    }

    private val blue = Bitmap.createBitmap(60, 30, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.BLUE) }

    @Test
    fun anExtractedPageBringsNothingOfTheOthers() {
        val file = linked()
        PdfEngine.stamp(file, 0, blue, RectF(0.1f, 0.1f, 0.3f, 0.2f))
        for (word in words) assertTrue("control", traces(file, word).isNotEmpty())
        val out = File(folder, "Out.pdf")

        PdfEngine.extract(file, listOf(0, 2), out)

        assertEquals(emptyList<String>(), traces(out, words[1]))
        assertEquals(emptyList<String>(), traces(out, words[3]))
        assertEquals("Text ${words[0]} end", pageText(out, 0))
        assertEquals("Text ${words[2]} end", pageText(out, 1))
        assertEquals("the mark came along and can be changed", 1, PdfEngine.marks(out, 0).count { it.movable })
        assertEquals("the values of the form fields too", listOf("Value ${words[0]}", "Value ${words[2]}"), PdfEngine.fields(out).map { it.value })
        PdfEngine.setField(out, "group.field2", "Changed")
        assertEquals("Changed", PdfEngine.fields(out).last().value)
        load(out).use { document ->
            val first = document.getPage(0).cosObject
            val targets = links(first)
            // Between the two pages, by page, by action and by name ("c"); and the web address.
            assertEquals(4, targets.size)
            assertEquals(3, targets.count { target -> (target as? COSArray)?.getObject(0) === document.getPage(1).cosObject })
        }
    }

    /** Where the links of a page lead. */
    private fun links(page: COSDictionary): List<COSBase?> = (page.getDictionaryObject(COSName.ANNOTS) as COSArray).toList()
        .map { ((it as? COSObject)?.`object` ?: it) as COSDictionary }.filter { it.getNameAsString(COSName.SUBTYPE) == "Link" }
        .map { link -> link.getDictionaryObject(name("Dest")) ?: (link.getDictionaryObject(COSName.A) as COSDictionary).let { it.getDictionaryObject(COSName.D) ?: it.getDictionaryObject(name("URI")) } }

    @Test
    fun partsOfAProtectedFileBringNothingOfTheOthers() {
        val file = linked()
        val locked = File(folder, "Locked.pdf")
        PdfEngine.protect(file, "pw", locked)
        val parts = (0..3).map { File(folder, "part$it.pdf") }

        PdfEngine.split(locked, (0..3).map { listOf(it) }, parts, "pw")

        parts.forEachIndexed { index, part ->
            for ((other, word) in words.withIndex()) if (other != index) assertEquals(emptyList<String>(), traces(part, word, "pw"))
            assertEquals("Text ${words[index]} end", pageText(part, 0, "pw"))
            val open = File(folder, "open$index.pdf")
            PdfEngine.unlock(part, "pw", open)
            assertEquals(listOf("Value ${words[index]}"), PdfEngine.fields(open).map { it.value })
        }
    }

    @Test
    fun aDeletedPageIsGoneWithEverythingThatLedToIt() {
        val file = linked()

        PdfEngine.delete(file, listOf(1))

        assertEquals(emptyList<String>(), traces(file, words[1]))
        assertEquals(listOf(0, 2, 3).map { "Text ${words[it]} end" }, (0..2).map { pageText(file, it) })
        // The entry with another one under it stays and leads there.
        assertEquals(listOf("First" to 0, "Chapter" to 1, "Section" to 1, "Last" to 2), PdfEngine.outline(file).map { it.title to it.page })
        assertEquals(listOf("group.field0", "group.field2", "field3"), PdfEngine.fields(file).map { it.name })
        load(file).use { document ->
            val pages = (0..2).map { document.getPage(it).cosObject }
            // Two pages by page and by action, "c" by its name, and the web address.
            for (page in pages) assertEquals(6, links(page).size)
            assertNotNull(document.documentCatalog.names.dests.getValue("c"))
            assertNull(document.documentCatalog.names.dests.getValue("b ${words[1]}"))
            // The structure of the other pages is still there, without the spoken text of the paragraph that lost a part.
            val root = document.documentCatalog.cosObject.getDictionaryObject(name("StructTreeRoot")) as COSDictionary
            val elements = (root.getDictionaryObject(name("K")) as COSArray).let { all -> (0 until all.size()).map { all.getObject(it) as COSDictionary } }
            assertEquals(listOf("Spoken ${words[0]}", "Spoken ${words[2]}", "Spoken ${words[3]}", null), elements.map { it.getString(name("ActualText")) })
        }
        // And everything still works.
        PdfEngine.setField(file, "group.field2", "Changed")
        PdfEngine.delete(file, listOf(0, 1))
        assertEquals(listOf("Last"), PdfEngine.outline(file).map { it.title })
        for (word in words.take(3)) assertEquals(emptyList<String>(), traces(file, word))
    }

    @Test
    fun aPageDeletedByAnOlderVersionGoesWithTheNextOne() {
        // As version 1.3.2 left it: the page is out of the list, and a bookmark still leads to it.
        val document = plain()
        val page = document.getPage(1)
        document.documentCatalog.documentOutline = PDDocumentOutline().apply { addLast(PDOutlineItem().apply { title = "Old"; setDestination(page) }) }
        document.removePage(page)
        val file = save(document, "Old")
        assertTrue(traces(file, words[1]).isNotEmpty())

        PdfEngine.delete(file, listOf(2))

        assertEquals(emptyList<String>(), traces(file, words[1]))
        assertEquals(emptyList<String>(), traces(file, words[3]))
    }

    /** Every page draws its text from a form in one list of resources that sits on the page tree. */
    private fun shared(): File {
        val document = PDDocument()
        val list = PDResources()
        repeat(3) { index ->
            val form = com.tom_roush.pdfbox.pdmodel.graphics.form.PDFormXObject(document).apply { bBox = PDRectangle.LETTER; resources = list }
            form.cosObject.createOutputStream().use { it.write("BT /F1 24 Tf 72 600 Td (Text ${words[index]} end) Tj ET".toByteArray()) }
            list.put(name("X#$index"), form)
            val page = PDPage(PDRectangle.LETTER)
            page.setContents(com.tom_roush.pdfbox.pdmodel.common.PDStream(document, "q /X#23$index Do Q".byteInputStream()))
            document.addPage(page)
        }
        list.put(name("F1"), PDType1Font.HELVETICA)
        document.pages.cosObject.setItem(COSName.RESOURCES, list)
        document.pages.cosObject.setItem(COSName.MEDIA_BOX, PDRectangle(500f, 700f))
        document.pages.forEach { it.cosObject.removeItem(COSName.MEDIA_BOX) }
        return save(document, "Shared")
    }

    @Test
    fun pagesKeepTheFontsAndPicturesOfThePageTree() {
        val file = shared()
        val out = File(folder, "Out.pdf")

        PdfEngine.extract(file, listOf(1), out)

        assertEquals("Text ${words[1]} end", pageText(out, 0))
        load(out).use { assertEquals(500f, it.getPage(0).mediaBox.width, 0.01f) }
        for (word in listOf(words[0], words[2])) assertEquals(emptyList<String>(), traces(out, word))

        PdfEngine.delete(file, listOf(1))
        assertEquals(listOf(0, 2).map { "Text ${words[it]} end" }, (0..1).map { pageText(file, it) })
        assertEquals(emptyList<String>(), traces(file, words[1]))
    }

    @Test
    fun aRedactedPagesTextIsNotLeftInSharedResources() {
        val file = shared()
        Redaction.apply(file, mapOf(1 to listOf(RectF(0f, 0f, 1f, 1f))))
        assertEquals(emptyList<String>(), traces(file, words[1]))
        assertEquals("Text ${words[2]} end", pageText(file, 2))
    }

    @Test
    fun aMovedPageKeepsWhatItTookFromItsPlace() {
        // Two groups of pages with a size and fonts of their own.
        val document = plain(2)
        val tree = document.pages.cosObject
        val nodes = (0..1).map { index ->
            val page = document.getPage(index).cosObject
            val node = dict("Type" to name("Pages"), "Parent" to tree, "Kids" to array(page), "Count" to COSInteger.get(1), "Resources" to page.getDictionaryObject(COSName.RESOURCES), "MediaBox" to PDRectangle(300f + index * 100, 700f).cosArray)
            page.setItem(COSName.PARENT, node)
            listOf(COSName.RESOURCES, COSName.MEDIA_BOX).forEach { page.removeItem(it) }
            node
        }
        tree.setItem(COSName.KIDS, array(*nodes.toTypedArray()))
        val file = save(document, "Groups")

        PdfEngine.move(file, listOf(0), 1)

        load(file).use { assertEquals(listOf(400f, 300f), listOf(it.getPage(0).mediaBox.width, it.getPage(1).mediaBox.width)) }
        assertEquals("Text ${words[0]} end", pageText(file, 1))
    }

    // Duplicating -------------------------------------------------------------------------------------

    @Test
    fun marksOnADuplicatedPageAreItsOwn() {
        val file = save(plain(2), "Marks")
        PdfEngine.stamp(file, 0, blue, RectF(0.1f, 0.1f, 0.3f, 0.2f))
        PdfEngine.comment(file, 0, PagePoint(0.5f, 0.5f), "First")

        PdfEngine.duplicate(file, listOf(0))

        val (stamp, comment) = PdfEngine.marks(file, 1)
        val before = PdfEngine.marks(file, 0)
        assertEquals(2, before.size)
        assertTrue("other names", before.none { it.id == stamp.id || it.id == comment.id })
        PdfEngine.moveMark(file, 1, stamp.id, RectF(0.5f, 0.6f, 0.7f, 0.7f))
        PdfEngine.updateComment(file, 1, comment.id, "Second")
        assertEquals(before, PdfEngine.marks(file, 0))
        assertEquals(0.5f, PdfEngine.marks(file, 1).first { it.id == stamp.id }.rect.left, 0.01f)
        assertEquals("First", PdfEngine.commentText(file, 0, before[1].id))
        assertEquals("Second", PdfEngine.commentText(file, 1, comment.id))
        // A new mark lands on one page only.
        PdfEngine.stamp(file, 0, blue, RectF(0.1f, 0.8f, 0.3f, 0.9f))
        assertEquals(listOf(3, 2, 0), (0..2).map { PdfEngine.marks(file, it).size })
    }

    @Test
    fun aMarkSharedByAnOlderVersionMovesOnItsOwnPageOnly() {
        val file = save(plain(2), "Shared mark")
        PdfEngine.stamp(file, 0, blue, RectF(0.1f, 0.1f, 0.3f, 0.2f))
        load(file).use { document ->
            // As version 1.3.2 duplicated a page.
            document.getPage(1).cosObject.setItem(COSName.ANNOTS, COSArray().apply { add((document.getPage(0).cosObject.getDictionaryObject(COSName.ANNOTS) as COSArray).get(0)) })
            document.save(file)
        }
        val mark = PdfEngine.marks(file, 1).single()

        PdfEngine.moveMark(file, 1, mark.id, RectF(0.5f, 0.6f, 0.7f, 0.7f))

        assertEquals(0.1f, PdfEngine.marks(file, 0).single().rect.left, 0.01f)
        assertEquals(0.5f, PdfEngine.marks(file, 1).single().rect.left, 0.01f)
    }

    @Test
    fun formFieldsOfADuplicatedPageShowOnBothPages() {
        val file = File(folder, "Form.pdf").also { FormFixture.write(it) }
        PdfEngine.setField(file, "name", "Sara")
        val original = PdfEngine.fields(file)

        PdfEngine.duplicate(file, listOf(0))

        for (page in 0..1) assertEquals(original.map { it.name to it.rect }.toSet(), PdfEngine.fields(file).filter { it.page == page }.map { it.name to it.rect }.toSet())
        PdfEngine.setField(file, "name", "Omar")
        assertEquals(listOf("Omar", "Omar"), PdfEngine.fields(file).filter { it.name == "name" }.map { it.value })
        val large = PdfEngine.fields(file).last { it.onValue == "L" }
        PdfEngine.setField(file, "size", "L", large.widget)
        assertEquals(listOf("L", "L"), PdfEngine.fields(file).filter { it.checked }.map { it.onValue })
        // And one of the two pages can go again.
        PdfEngine.delete(file, listOf(0))
        assertEquals(original.map { it.name }, PdfEngine.fields(file).map { it.name })
        assertEquals("Omar", PdfEngine.fields(file).first { it.name == "name" }.value)
    }

    @Test
    fun aCopiedPartOfAGroupKeepsTheRightOptions() {
        val file = File(folder, "Group.pdf").also { FormFixture.write(it) }
        // Four boxes, two on each page, with what they stand for listed beside them.
        PdfEngine.duplicate(file, listOf(0))
        PDDocument.load(file).use { document ->
            document.documentCatalog.acroForm.getField("size").cosObject.setItem(COSName.OPT, array(text("Alpha"), text("Beta"), text("Gamma"), text("Delta")))
            document.save(file)
        }
        fun options(of: File) = PdfEngine.fields(of).filter { it.name == "size" }.map { it.onValue }
        assertEquals(listOf("Alpha", "Beta", "Gamma", "Delta"), options(file))

        val out = File(folder, "Out.pdf")
        PdfEngine.extract(file, listOf(1), out)
        assertEquals(listOf("Gamma", "Delta"), options(out))
        assertEquals(emptyList<String>(), traces(out, "Alpha"))
        PdfEngine.extract(file, listOf(1, 0), out)
        assertEquals(setOf("Alpha", "Beta", "Gamma", "Delta"), options(out).toSet())
    }

    // A blank page -------------------------------------------------------------------------------------

    @Test
    fun aBlankPageLooksLikeItsNeighbour() {
        val document = PDDocument()
        document.addPage(PDPage(PDRectangle(600f, 800f)).apply { rotation = 90 })
        document.addPage(PDPage(PDRectangle(600f, 800f)).apply { cropBox = PDRectangle(50f, 50f, 300f, 400f) })
        val file = save(document, "Turned")
        PdfEngine.addBlankPage(file, 1)
        PdfEngine.addBlankPage(file, 0)
        val sizes = PdfSource(file).use { it.sizes }
        assertEquals(sizes[0], sizes[1])
        assertEquals(sizes[2], sizes[3])

        // Turned by the page tree, which the new page is part of as well.
        val tree = PDDocument()
        tree.addPage(PDPage(PDRectangle(600f, 800f)))
        tree.pages.cosObject.setInt(COSName.ROTATE, 90)
        val inherited = save(tree, "Tree")
        PdfEngine.addBlankPage(inherited, 0)
        assertEquals(1, PdfSource(inherited).use { it.sizes }.toSet().size)
    }

    // A very long page ----------------------------------------------------------------------------------

    @Test
    fun aVeryLongPageIsDrawnWithinWhatAndroidCanShow() {
        val document = PDDocument()
        document.addPage(PDPage(PDRectangle(600f, 9000f)))
        val file = save(document, "Receipt")
        val picture = PdfSource(file).use { source -> runBlocking { source.render(0, 3000) }!! }
        assertTrue("${picture.byteCount} bytes", picture.byteCount <= 100 * 1024 * 1024)
        assertEquals(15f, picture.height.toFloat() / picture.width, 0.1f)
        assertFalse(picture.isRecycled)
    }
}
