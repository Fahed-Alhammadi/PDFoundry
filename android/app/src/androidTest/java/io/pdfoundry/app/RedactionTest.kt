package io.pdfoundry.app

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.RectF
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSObject
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.cos.COSString
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDAcroForm
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDTextField
import com.tom_roush.pdfbox.text.PDFTextStripper
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.data.Redaction
import io.pdfoundry.app.ui.EditMode
import io.pdfoundry.app.ui.ReaderState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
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

/** Redaction removes what is under the boxes from the whole file, and nothing else. */
@RunWith(AndroidJUnit4::class)
class RedactionTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File
    private val secret = "Swordfish"

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "redaction-test-${System.nanoTime()}").apply { mkdirs() }
    }

    @After
    fun tearDown() {
        folder.deleteRecursively()
    }

    /** Three pages of Helvetica (so the words are plain bytes in the content streams); the secret is on page 2. */
    private fun makePdf(name: String, rotateMiddle: Int = 0, cropMiddle: Boolean = false, form: Boolean = false): File {
        val file = File(folder, "$name.pdf")
        PDDocument().use { document ->
            val lines = listOf("Page one public text", "The code word is $secret here", "Page three public text")
            lines.forEachIndexed { index, line ->
                val page = PDPage(PDRectangle.LETTER)
                if (index == 1) {
                    page.rotation = rotateMiddle
                    if (cropMiddle) page.cropBox = PDRectangle(36f, 36f, 540f, 700f)
                }
                document.addPage(page)
                PDPageContentStream(document, page).use { stream ->
                    stream.beginText()
                    stream.setFont(PDType1Font.HELVETICA, 24f)
                    stream.newLineAtOffset(72f, 600f)
                    stream.showText(line)
                    stream.endText()
                }
            }
            if (form) {
                val acro = PDAcroForm(document)
                document.documentCatalog.acroForm = acro
                val field = PDTextField(acro)
                field.partialName = "Code"
                val widget = field.widgets.first()
                widget.rectangle = PDRectangle(72f, 500f, 200f, 24f)
                widget.page = document.getPage(1)
                document.getPage(1).annotations = listOf(widget)
                acro.fields = listOf(field)
                acro.defaultResources = com.tom_roush.pdfbox.pdmodel.PDResources().apply { put(COSName.getPDFName("Helv"), PDType1Font.HELVETICA) }
                acro.defaultAppearance = "/Helv 12 Tf 0 g"
                field.setValue(secret)
            }
            document.save(file)
        }
        return file
    }

    private fun text(file: File, page: Int, password: String? = null): String =
        (if (password == null) PDDocument.load(file) else PDDocument.load(file, password)).use { document ->
            PDFTextStripper().apply { startPage = page + 1; endPage = page + 1 }.getText(document)
        }

    /** Every place the word could still be: decoded streams, strings, anywhere in the file's objects. */
    private fun traces(file: File, password: String? = null): List<String> {
        val found = mutableListOf<String>()
        (if (password == null) PDDocument.load(file) else PDDocument.load(file, password)).use { document ->
            val seen = HashSet<Any>()
            fun visit(base: COSBase?, where: String) {
                val value = (base as? COSObject)?.`object` ?: base
                if (value == null || !seen.add(value)) return
                when (value) {
                    is COSStream -> {
                        val decoded = runCatching { value.createInputStream().use { it.readBytes() } }.getOrDefault(ByteArray(0))
                        if (String(decoded, Charsets.ISO_8859_1).contains(secret)) found += "stream in $where"
                        value.entrySet().forEach { (k, v) -> visit(v, "$where/${k.name}") }
                    }
                    is COSDictionary -> value.entrySet().forEach { (k, v) -> visit(v, "$where/${k.name}") }
                    is COSArray -> for (i in 0 until value.size()) visit(value.get(i), "$where[$i]")
                    is COSName -> if (value.name.contains(secret)) found += "name in $where"
                    is COSString -> if (value.string.contains(secret)) found += "string in $where"
                    else -> Unit
                }
            }
            // Every object in the file, referenced or not.
            document.document.objects.forEach { visit(it, "object ${it.objectNumber}") }
            visit(document.document.trailer, "trailer")
        }
        if (password == null && String(file.readBytes(), Charsets.ISO_8859_1).contains(secret)) found += "raw file bytes"
        return found
    }

    private fun secretRect(file: File): RectF = PdfEngine.words(file, 1).first { it.text == secret }.rect

    @Test
    fun redactedWordIsGoneFromTheWholeFile() {
        val file = makePdf("Three pages", form = true)
        val firstBefore = text(file, 0)
        val thirdBefore = text(file, 2)
        assertTrue("control: the word is in the file before", traces(file).isNotEmpty())

        Redaction.apply(file, mapOf(1 to listOf(secretRect(file))))

        // (a) Text extraction finds nothing on the page, and no trace of the word anywhere.
        assertFalse(text(file, 1).contains(secret))
        assertEquals("the redacted page is an image: no text at all", "", text(file, 1).trim())
        PDDocument.load(file).use { assertFalse(PDFTextStripper().getText(it).contains(secret)) }
        assertTrue(PdfEngine.search(file, secret).isEmpty())
        // (b) Not in any stream, string or object of the file (the form field's value included).
        assertEquals(emptyList<String>(), traces(file))
        // (c) The other pages are untouched.
        assertEquals(firstBefore, text(file, 0))
        assertEquals(thirdBefore, text(file, 2))
        assertEquals(3, PdfEngine.pageCount(file))
        PDDocument.load(file).use { document ->
            assertTrue("the field on the redacted page is gone", document.documentCatalog.acroForm.fields.isEmpty())
            assertEquals(0, document.getPage(1).annotations.size)
        }
    }

    @Test
    fun redactedPageKeepsSizeAndRotation() {
        val file = makePdf("Turned", rotateMiddle = 90, cropMiddle = true)
        val (media, crop) = PDDocument.load(file).use { it.getPage(1).mediaBox.toString() to it.getPage(1).cropBox.toString() }
        val rect = secretRect(file)

        Redaction.apply(file, mapOf(1 to listOf(rect)))

        PDDocument.load(file).use { document ->
            val page = document.getPage(1)
            assertEquals(90, page.rotation)
            assertEquals(media, page.mediaBox.toString())
            assertEquals(crop, page.cropBox.toString())
        }
        // The black box is where the word was shown; the rest of the page is white.
        val page = PdfSource(file).use { source -> runBlocking { source.render(1, source.sizes[1].width) }!! }
        fun black(x: Float, y: Float) = page.getPixel((x * page.width).toInt(), (y * page.height).toInt()).let { Color.red(it) < 30 && Color.green(it) < 30 && Color.blue(it) < 30 }
        assertTrue("the box is black", black(rect.centerX(), rect.centerY()))
        assertFalse("away from it is not", black(0.05f, 0.05f))
        assertFalse(traces(file).isNotEmpty())
    }

    @Test
    fun marksArePressedIntoTheRedactedPage() {
        val file = makePdf("Marked")
        val blue = Bitmap.createBitmap(60, 30, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.BLUE) }
        PdfEngine.stamp(file, 1, blue, RectF(0.6f, 0.8f, 0.8f, 0.9f))
        Redaction.apply(file, mapOf(1 to listOf(secretRect(file))))

        PDDocument.load(file).use { assertEquals(0, it.getPage(1).annotations.size) }
        val page = PdfSource(file).use { source -> runBlocking { source.render(1, source.sizes[1].width) }!! }
        val p = page.getPixel((0.7f * page.width).toInt(), (0.85f * page.height).toInt())
        assertTrue("the stamp is now part of the picture", Color.blue(p) > 200 && Color.red(p) < 60)
    }

    @Test
    fun redactionKeepsPassword() {
        val plain = makePdf("Plain")
        val rect = secretRect(plain)
        val file = File(folder, "Protected.pdf")
        PdfEngine.protect(plain, "pw", file)

        // As the reader does it: on the unlocked copy, which is then saved with the password.
        val copy = File(folder, "Unlocked copy")
        PdfEngine.unlock(file, "pw", copy)
        Redaction.apply(copy, mapOf(1 to listOf(rect)))
        PdfEngine.protect(copy, "pw", file)

        assertTrue(PdfEngine.isProtected(file))
        assertEquals(io.pdfoundry.app.data.UnlockResult.Full, PdfEngine.access(file, "pw"))
        assertFalse(text(file, 1, "pw").contains(secret))
        assertEquals(emptyList<String>(), traces(file, "pw"))
    }

    private fun waitUntil(done: () -> Boolean) {
        val deadline = System.currentTimeMillis() + 20_000
        while (!done() && System.currentTimeMillis() < deadline) Thread.sleep(20)
        assertTrue("timed out", done())
    }

    private fun idle(state: ReaderState) {
        Thread.sleep(100)
        waitUntil { !state.busy }
        Thread.sleep(100)
        waitUntil { !state.busy }
    }

    private fun withReader(file: File, password: String? = null, block: (ReaderState) -> Unit) {
        val scope = CoroutineScope(Dispatchers.Default)
        val state = ReaderState(context.applicationContext, file, scope)
        try {
            state.open()
            waitUntil { state.source != null || state.locked }
            idle(state)
            if (password != null) {
                state.unlock(password) {}
                waitUntil { state.source != null && !state.locked }
                idle(state)
            }
            block(state)
        } finally {
            state.close()
            Thread.sleep(300)
            scope.cancel()
        }
    }

    @Test
    fun undoRedactionRestoresText() {
        val file = makePdf("Undo")
        val rect = secretRect(file)
        withReader(file) { state ->
            state.begin(EditMode.Redact, 1)
            state.addRedaction(1, rect)
            assertEquals(1, state.pendingCount)
            // Pending boxes are never written.
            assertTrue(text(file, 1).contains(secret))
            state.applyRedactions()
            idle(state)
            assertEquals(null, state.editMode)
            assertEquals(0, state.pendingCount)
            assertFalse(text(file, 1).contains(secret))
            state.undo()
            idle(state)
            assertTrue(text(file, 1).contains(secret))
        }
    }

    @Test
    fun discardingChangesNothing() {
        val file = makePdf("Discard")
        val before = file.readBytes()
        withReader(file) { state ->
            state.begin(EditMode.Redact, 1)
            state.addRedaction(1, secretRect(file))
            state.discardRedactions()
            idle(state)
            assertEquals(0, state.pendingCount)
            assertTrue(before.contentEquals(file.readBytes()))
        }
    }

    @Test
    fun redactingAnUnlockedDocumentKeepsItsPassword() {
        val plain = makePdf("Reader plain")
        val rect = secretRect(plain)
        val file = File(folder, "Reader protected.pdf")
        PdfEngine.protect(plain, "pw", file)
        withReader(file, password = "pw") { state ->
            state.begin(EditMode.Redact, 1)
            state.addRedaction(1, rect)
            state.applyRedactions()
            idle(state)
        }
        assertTrue(PdfEngine.isProtected(file))
        assertEquals(io.pdfoundry.app.data.UnlockResult.Full, PdfEngine.access(file, "pw"))
        assertFalse(text(file, 1, "pw").contains(secret))
        assertEquals(emptyList<String>(), traces(file, "pw"))
    }

    // What tells about the page from elsewhere in the file ---------------------------------------------

    private fun key(text: String) = COSName.getPDFName(text)
    private fun dict(vararg entries: Pair<String, COSBase>) = COSDictionary().apply { entries.forEach { (name, value) -> setItem(key(name), value) } }
    private fun array(vararg items: COSBase) = COSArray().apply { items.forEach { add(it) } }

    /** Adds what [block] does to a file made by [makePdf]. */
    private fun change(file: File, block: (PDDocument) -> Unit) = file.also {
        val next = File(folder, "next")
        PDDocument.load(file).use { document -> block(document); document.save(next) }
        next.copyTo(file, overwrite = true)
        next.delete()
    }

    @Test
    fun bookmarksToARedactedPageAreCalledByItsNumber() {
        val file = change(makePdf("Contents")) { document ->
            val pages = (0..2).map { document.getPage(it).cosObject }
            fun to(index: Int) = array(pages[index], key("Fit"))
            fun entry(title: String, name: String, target: COSBase) = dict("Title" to COSString(title), name to target)
            val catalog = document.documentCatalog.cosObject
            catalog.setItem(key("Names"), dict("Dests" to dict("Names" to array(COSString("two"), dict("D" to to(1)), COSString("three"), to(2)))))
            catalog.setItem(key("Dests"), dict("old" to to(1)))
            val top = dict("Type" to key("Outlines"))
            val entries = listOf(
                entry("Opening", "Dest", to(0)),
                entry("$secret by page", "Dest", to(1)),
                entry("$secret by name", "Dest", COSString("two")),
                entry("$secret by old name", "Dest", key("old")),
                entry("$secret by action", "A", dict("S" to key("GoTo"), "D" to to(1))),
                entry("$secret by action and name", "A", dict("S" to key("GoTo"), "D" to COSString("two"))),
                entry("Ending", "Dest", COSString("three")),
                entry("Web", "A", dict("S" to key("URI"), "URI" to COSString("https://example.com")))
            )
            val under = entry("$secret under another", "Dest", to(1)).apply { setItem(key("Parent"), entries[0]) }
            entries[0].apply { setItem(key("First"), under); setItem(key("Last"), under); setInt(key("Count"), 1) }
            entries.forEachIndexed { index, item ->
                item.setItem(key("Parent"), top)
                if (index > 0) item.setItem(key("Prev"), entries[index - 1])
                if (index < entries.lastIndex) item.setItem(key("Next"), entries[index + 1])
            }
            top.setItem(key("First"), entries.first())
            top.setItem(key("Last"), entries.last())
            top.setInt(key("Count"), entries.size + 1)
            catalog.setItem(key("Outlines"), top)
        }
        val before = PdfEngine.outline(file)
        assertEquals("control", listOf(0, 1, 1, 1, 1, 1, 1, 2, null), before.map { it.page })

        Redaction.apply(file, mapOf(1 to listOf(secretRect(file))))

        val after = PdfEngine.outline(file)
        assertEquals(listOf("Opening", "Page 2", "Page 2", "Page 2", "Page 2", "Page 2", "Page 2", "Ending", "Web"), after.map { it.title })
        assertEquals("each still leads where it did, at its place", before.map { it.page to it.depth }, after.map { it.page to it.depth })
        assertEquals(emptyList<String>(), traces(file))
    }

    @Test
    fun hiddenInformationAboutTheDocumentGoesAndTheVisibleStays() {
        val file = change(makePdf("Hidden")) { document ->
            document.documentInformation = document.documentInformation.apply { title = "Quarterly report"; author = "Sara" }
            val catalog = document.documentCatalog
            catalog.metadata = com.tom_roush.pdfbox.pdmodel.common.PDMetadata(document, "<x:xmpmeta xmlns:x='adobe:ns:meta/'>$secret</x:xmpmeta>".byteInputStream())
            catalog.cosObject.setItem(key("PieceInfo"), dict("App" to dict("Private" to COSString("draft about $secret"))))
            val thread = dict("Type" to key("Thread"), "I" to dict("Title" to COSString("Story of $secret")))
            val beads = (0..2).map { dict("Type" to key("Bead"), "T" to thread, "P" to document.getPage(it).cosObject) }
            beads.forEachIndexed { index, bead ->
                bead.setItem(key("N"), beads[(index + 1) % 3])
                bead.setItem(key("V"), beads[(index + 2) % 3])
                document.getPage(index).cosObject.setItem(key("B"), array(bead))
            }
            thread.setItem(key("F"), beads[0])
            catalog.cosObject.setItem(key("Threads"), array(thread))
        }
        assertTrue("control", traces(file).size > 3)

        Redaction.apply(file, mapOf(1 to listOf(secretRect(file))))

        assertEquals(emptyList<String>(), traces(file))
        PDDocument.load(file).use { document ->
            for (name in listOf("Metadata", "PieceInfo", "Threads")) assertFalse(name, document.documentCatalog.cosObject.containsKey(key(name)))
        }
        assertEquals("Quarterly report" to "Sara", PdfEngine.info(file).let { it.title to it.author })
    }

    @Test
    fun layersOnlyTheRedactedPageUsedGo() {
        val file = File(folder, "Layers.pdf")
        fun group(name: String) = com.tom_roush.pdfbox.pdmodel.graphics.optionalcontent.PDOptionalContentGroup(name)
        PDDocument().use { document ->
            val own = group("Offer $secret")
            val inside = group("Inside $secret")
            val both = group("Both pages")
            val other = group("Last page")
            val unused = group("Not used")
            val all = com.tom_roush.pdfbox.pdmodel.graphics.optionalcontent.PDOptionalContentProperties().apply {
                listOf(own, inside, both, other, unused).forEach { addGroup(it) }
                listOf(own, both).forEach { setGroupEnabled(it, false) }
            }
            val shown = all.cosObject.getDictionaryObject(COSName.D) as COSDictionary
            shown.setItem("Order", array(array(COSString("Heading of $secret"), own.cosObject, inside.cosObject), both.cosObject, array(other.cosObject, unused.cosObject)))
            shown.setItem("RBGroups", array(array(own.cosObject, both.cosObject)))
            shown.setItem("AS", array(dict("Event" to key("Print"), "OCGs" to array(own.cosObject)), dict("Event" to key("View"), "OCGs" to array(own.cosObject, other.cosObject))))
            all.cosObject.setItem("Configs", array(dict("Name" to COSString("For the bank"), "OFF" to array(inside.cosObject))))
            document.documentCatalog.ocProperties = all
            // One list of resources for all pages, as many programs write it.
            val shared = com.tom_roush.pdfbox.pdmodel.PDResources()
            for (layers in listOf(listOf(both), listOf(own, both), listOf(other))) {
                val page = PDPage(PDRectangle.LETTER).apply { resources = shared }
                document.addPage(page)
                PDPageContentStream(document, page).use { stream ->
                    for (layer in layers) {
                        stream.beginMarkedContent(COSName.OC, layer)
                        stream.addRect(100f, 100f, 50f, 50f)
                        stream.fill()
                        stream.endMarkedContent()
                    }
                }
            }
            // A drawing on the second page is on a layer as a whole.
            val drawing = com.tom_roush.pdfbox.pdmodel.graphics.form.PDFormXObject(document).apply { bBox = PDRectangle(10f, 10f); cosObject.setItem(COSName.OC, inside) }
            PDPageContentStream(document, document.getPage(1), PDPageContentStream.AppendMode.APPEND, true).use { it.drawForm(drawing) }
            document.save(file)
        }
        assertTrue("control", traces(file).size > 2)
        fun shown() = PdfSource(file).use { source -> runBlocking { source.render(0, 612) }!! }.getPixel(125, 667)
        val before = shown()
        // Android 8 and 10 show this one at any time: they don't get along with the list of settings (Configs).
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) assertEquals("control: the layer is hidden", Color.WHITE, before)

        Redaction.apply(file, mapOf(1 to listOf(RectF(0.1f, 0.1f, 0.5f, 0.5f))))

        assertEquals(emptyList<String>(), traces(file))
        PDDocument.load(file).use { document ->
            val layers = document.documentCatalog.ocProperties
            assertEquals(listOf("Both pages", "Last page", "Not used"), layers.groupNames.toList())
            assertFalse("still off", layers.isGroupEnabled("Both pages"))
            assertTrue(layers.isGroupEnabled("Last page"))
            assertTrue("the page uses the same layer", document.getPage(0).resources.let { from -> from.propertiesNames.map { from.getProperties(it).cosObject } }.any { it === layers.getGroup("Both pages").cosObject })
        }
        assertEquals("the page looks as before", before, shown())
        // The last pages with layers go too: nothing is left to list but what nobody used.
        Redaction.apply(file, mapOf(0 to listOf(RectF(0f, 0f, 0.1f, 0.1f)), 2 to listOf(RectF(0f, 0f, 0.1f, 0.1f))))
        PDDocument.load(file).use { assertEquals(listOf("Not used"), it.documentCatalog.ocProperties.groupNames.toList()) }
    }

    @Test
    fun aGroupOfButtonsForgetsTheChoicesOnTheRedactedPage() {
        // The fixture's form twice: "size" has two boxes on each page.
        fun form(name: String, chosen: Int): File = File(folder, "$name.pdf").also { file ->
            FormFixture.write(file)
            PdfEngine.duplicate(file, listOf(0))
            change(file) { document ->
                val field = document.documentCatalog.acroForm.getField("size")
                field.cosObject.setItem(COSName.OPT, array(COSString("Small"), COSString("Large"), COSString("$secret one"), COSString("$secret two")))
                // Each box is ticked by its number, as the options ask for.
                field.widgets.forEachIndexed { index, widget ->
                    val looks = widget.appearance.normalAppearance.cosObject as COSDictionary
                    val on = looks.keySet().first { it != COSName.Off }
                    val look = looks.getItem(on)
                    val state = key(if (index < 2) "$index" else "$secret$index")
                    widget.appearance = com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAppearanceDictionary(dict("N" to dict("Off" to looks.getItem(COSName.Off), state.name to look)))
                    widget.setAppearanceState(if (index == chosen) state.name else "Off")
                    if (index == chosen) field.cosObject.setItem(COSName.V, state)
                    if (index == 2) field.cosObject.setItem(COSName.DV, state)
                }
            }
        }
        val gone = form("Gone", chosen = 3)
        assertTrue("control", traces(gone).isNotEmpty())
        Redaction.apply(gone, mapOf(1 to listOf(RectF(0f, 0f, 0.1f, 0.1f))))
        assertEquals(emptyList<String>(), traces(gone))
        PDDocument.load(gone).use { document ->
            val field = document.documentCatalog.acroForm.getField("size").cosObject
            assertEquals(2, (field.getDictionaryObject(COSName.OPT) as COSArray).size())
            assertEquals("nothing is chosen any more", "Off", field.getCOSName(COSName.V)?.name ?: "Off")
            assertFalse(field.containsKey(COSName.DV))
        }
        assertEquals(listOf("Small", "Large"), PdfEngine.fields(gone).filter { it.name == "size" }.map { it.onValue })

        // A choice made on the page that stays is kept.
        val kept = form("Kept", chosen = 1)
        Redaction.apply(kept, mapOf(1 to listOf(RectF(0f, 0f, 0.1f, 0.1f))))
        assertEquals(emptyList<String>(), traces(kept))
        assertEquals(listOf("Large"), PdfEngine.fields(kept).filter { it.name == "size" && it.checked }.map { it.onValue })
        PDDocument.load(kept).use { assertEquals("1", it.documentCatalog.acroForm.getField("size").cosObject.getCOSName(COSName.V).name) }
    }

    @Test
    fun aListKeepsAllItsOptions() {
        val file = File(folder, "List.pdf").also { FormFixture.write(it) }
        PdfEngine.duplicate(file, listOf(0))
        fun options() = PDDocument.load(file).use { document ->
            document.documentCatalog.acroForm.fieldTree.filterIsInstance<com.tom_roush.pdfbox.pdmodel.interactive.form.PDChoice>().map { it.options.toList() to it.widgets.size }
        }
        val before = options()
        assertTrue("control: a list with a box on both pages", before.isNotEmpty() && before.all { it.first.isNotEmpty() && it.second == 2 })
        Redaction.apply(file, mapOf(1 to listOf(RectF(0f, 0f, 0.1f, 0.1f))))
        assertEquals(before.map { it.first to 1 }, options())
    }
}
