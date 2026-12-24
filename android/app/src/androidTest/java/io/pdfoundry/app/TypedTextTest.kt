package io.pdfoundry.app

import android.graphics.Color
import android.graphics.RectF
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDResources
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDAcroForm
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDNonTerminalField
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDTextField
import io.pdfoundry.app.data.MarkInfo
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfException
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.data.TextColor
import io.pdfoundry.app.data.TypedText
import io.pdfoundry.app.ui.EditMode
import io.pdfoundry.app.ui.ReaderState
import io.pdfoundry.app.ui.limited
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Text typed on a page: its real size, what the file keeps of it, and Edit. And the limits of form fields. */
@RunWith(AndroidJUnit4::class)
class TypedTextTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "text-test-${System.nanoTime()}").apply { mkdirs() }
    }

    @After
    fun tearDown() {
        folder.deleteRecursively()
    }

    private fun blank(rotation: Int = 0): File = File(folder, "Blank-$rotation.pdf").also { file ->
        PDDocument().use { document ->
            document.addPage(PDPage(PDRectangle.LETTER).apply { this.rotation = rotation })
            document.save(file)
        }
    }

    /** Places [typed] with its top-left corner at (0.1, 0.1), as the reader does. */
    private fun place(file: File, typed: TypedText, width: Float = 612f, height: Float = 792f): MarkInfo {
        val picture = typed.picture(width * PdfEngine.TEXT_WIDTH)
        PdfEngine.stamp(file, 0, picture.image, RectF(0.1f, 0.1f, 0.1f + picture.width / width, 0.1f + picture.height / height), typed)
        return PdfEngine.marks(file, 0).last()
    }

    private fun entry(file: File, read: (COSDictionary) -> Any?): Any? = PDDocument.load(file).use { read(it.getPage(0).annotations.last().cosObject) }

    @Test
    fun textHasTheSameSizeWhateverItsLength() {
        val short = TypedText("5").picture(550f)
        val long = TypedText("12 Example Street, Springfield").picture(550f)

        assertEquals(short.height, long.height, 0.01f)
        assertTrue("a 12-point line is 12 to 20 points high: ${short.height}", short.height in 12f..20f)
        assertTrue("a digit is not wide: ${short.width}", short.width < 20f)
        assertEquals(short.image.height / short.height, long.image.height / long.height, 0.3f)
        // Lines: as typed, and broken where the page ends.
        assertTrue(TypedText("a\nb\nc").picture(550f).height > short.height * 2.4f)
        val wrapped = TypedText("word ".repeat(80).trim()).picture(550f)
        assertTrue(wrapped.width <= 550f && wrapped.height > short.height * 2)
        // Very much of it: still one picture of a bearable size.
        val huge = TypedText("word ".repeat(400).trim(), 36f).picture(550f).image
        assertTrue(huge.width.toLong() * huge.height <= 6_100_000)
    }

    @Test
    fun theFileKeepsTextSizeAndColour() {
        val file = blank()
        val typed = TypedText("Zeile 1\nسطر 2", 14f, TextColor.Blue)

        val mark = place(file, typed)

        assertEquals(typed, mark.typed)
        assertEquals("Zeile 1\nسطر 2", entry(file) { it.getString(COSName.CONTENTS) })
        assertEquals(14f, entry(file) { it.getFloat("PDFoundryTextSize") })
        assertEquals(COSName.getPDFName("blue"), entry(file) { it.getDictionaryObject("PDFoundryTextColor") })
        // Drawn in its colour.
        val page = PdfSource(file).use { source -> runBlocking { source.render(0, 1224) }!! }
        val blue = (100 until 400).any { x -> (150 until 260).any { y -> page.getPixel(x, y).let { Color.blue(it) > 120 && Color.red(it) < 60 } } }
        assertTrue(blue)
    }

    @Test
    fun resizedTextKeepsATrueSize() {
        val file = blank()
        val mark = place(file, TypedText("Approved"))

        PdfEngine.moveMark(file, 0, mark.id, RectF(0.1f, 0.1f, 0.1f + mark.rect.width() * 2, 0.1f + mark.rect.height() * 2))

        assertEquals(24f, PdfEngine.marks(file, 0).single().typed!!.size, 0.11f)
    }

    @Test
    fun editChangesTheSameMark() {
        for (rotation in listOf(0, 90)) {
            val file = blank(rotation)
            val (width, height) = if (rotation == 0) 612f to 792f else 792f to 612f
            val mark = place(file, TypedText("Approved"), width, height)
            val changed = TypedText("Refused\nfor now", 24f, TextColor.Red)

            PdfEngine.updateText(file, 0, mark.id, changed)

            val after = PdfEngine.marks(file, 0).single()
            assertEquals(mark.id, after.id)
            assertEquals(changed, after.typed)
            assertEquals(mark.rect.left, after.rect.left, 0.002f)
            assertEquals(mark.rect.top, after.rect.top, 0.002f)
            assertEquals(changed.picture(550f).height / height, after.rect.height(), 0.002f)
            val page = PdfSource(file).use { source -> runBlocking { source.render(0, width.toInt()) }!! }
            val r = after.rect
            val red = ((r.left * width).toInt() until (r.right * width).toInt()).sumOf { x -> ((r.top * height).toInt() until (r.bottom * height).toInt()).count { y -> page.getPixel(x, y).let { Color.red(it) > 150 && Color.green(it) < 110 } } }
            assertTrue("drawn in red where it is ($red)", red > 50)
            file.delete()
        }
    }

    @Test
    fun textNearTheEdgeStaysOnThePageWhenItGrows() {
        val file = blank()
        val mark = place(file, TypedText("Hi"))
        PdfEngine.moveMark(file, 0, mark.id, RectF(1f - mark.rect.width(), 1f - mark.rect.height(), 1f, 1f))

        PdfEngine.updateText(file, 0, mark.id, TypedText("A much longer text than before", 36f))

        val rect = PdfEngine.marks(file, 0).single().rect
        assertTrue("$rect", rect.left >= -0.001f && rect.top >= -0.001f && rect.right <= 1.001f && rect.bottom <= 1.001f)
    }

    @Test
    fun olderTextStaysMovableAndIsEditableWhenItsTextIsThere() {
        // Before 1.4 the text was only in the picture.
        val file = blank()
        PdfEngine.stamp(file, 0, PdfEngine.textBitmap("Old"), RectF(0.1f, 0.1f, 0.4f, 0.15f))
        val old = PdfEngine.marks(file, 0).single()
        assertTrue(old.movable)
        assertNull(old.typed)
        assertThrows(PdfException::class.java) { PdfEngine.updateText(file, 0, old.id, TypedText("New")) }

        // With /Contents alone, a size is worked out from its height.
        PDDocument.load(file).use { document ->
            document.getPage(0).annotations.single().contents = "Old"
            document.save(file)
        }
        val typed = PdfEngine.marks(file, 0).single().typed!!
        assertEquals("Old", typed.text)
        assertEquals(TextColor.Black, typed.color)
        assertEquals(0.05f * 792 / 1.3f, typed.size, 1f)
        PdfEngine.updateText(file, 0, old.id, TypedText("New", 10f))
        assertEquals(TypedText("New", 10f), PdfEngine.marks(file, 0).single().typed)
        PdfEngine.deleteMark(file, 0, old.id)
        assertTrue(PdfEngine.marks(file, 0).isEmpty())
    }

    @Test
    fun placingLargerTextKeepsItsSizeAndEditCanBeUndone() {
        val scope = CoroutineScope(Dispatchers.Default)
        val state = ReaderState(context.applicationContext, blank(), scope)
        try {
            state.open()
            val deadline = System.currentTimeMillis() + 15_000
            while (state.source == null && System.currentTimeMillis() < deadline) Thread.sleep(20)
            val typed = TypedText("Hello")
            val picture = typed.picture(550f)
            state.begin(EditMode.Place(picture.image, "text", picture.width / 612, typed), 0)
            // Made half as large again before it was placed.
            state.place(picture.image, RectF(0.1f, 0.1f, 0.1f + 1.5f * picture.width / 612, 0.1f + 1.5f * picture.height / 792))
            runBlocking { state.saved() }
            val mark = PdfEngine.marks(state.file, 0).single()
            assertEquals(18f, mark.typed!!.size, 0.05f)

            state.updateText(0, mark.id, TypedText("Bye", 18f))
            runBlocking { state.saved() }
            assertEquals("Bye", PdfEngine.marks(state.file, 0).single().typed!!.text)
            state.undo()
            runBlocking { state.saved() }
            assertEquals("Hello", PdfEngine.marks(state.file, 0).single().typed!!.text)
        } finally {
            state.close()
            scope.cancel()
        }
    }

    @Test
    fun aFieldTakesNoMoreThanItsLimit() {
        val file = File(folder, "Form.pdf")
        PDDocument().use { document ->
            val page = PDPage(PDRectangle.LETTER)
            document.addPage(page)
            val acro = PDAcroForm(document)
            document.documentCatalog.acroForm = acro
            acro.defaultResources = PDResources().apply { put(COSName.getPDFName("Helv"), PDType1Font.HELVETICA) }
            acro.defaultAppearance = "/Helv 12 Tf 0 g"
            val boxes = PDTextField(acro).apply { partialName = "Boxes"; maxLen = 8 }
            val free = PDTextField(acro).apply { partialName = "Free" }
            // The limit of a group counts for the fields in it.
            val group = PDNonTerminalField(acro).apply { partialName = "Group"; cosObject.setInt(COSName.MAX_LEN, 3) }
            val child = PDTextField(acro).apply { partialName = "Child"; cosObject.setItem(COSName.PARENT, group.cosObject) }
            group.children = listOf(child)
            listOf(boxes, free, child).forEachIndexed { i, field -> field.widgets.first().apply { rectangle = PDRectangle(72f, 600f - i * 50, 200f, 24f); this.page = page } }
            acro.fields = listOf(boxes, free, group)
            page.annotations = listOf(boxes, free, child).map { it.widgets.first() }
            document.save(file)
        }
        val limits = PdfEngine.fields(file).associate { it.name to it.maxLength }
        assertEquals(mapOf("Boxes" to 8, "Free" to null, "Group.Child" to 3), limits)

        val before = file.readBytes()
        assertThrows(PdfException::class.java) { PdfEngine.setField(file, "Boxes", "123456789") }
        assertTrue("the file is as it was", before.contentEquals(file.readBytes()))
        PdfEngine.setField(file, "Boxes", "12345678")
        assertEquals("12345678", PdfEngine.fields(file).first { it.name == "Boxes" }.value)
    }

    @Test
    fun typingStopsAtTheLimit() {
        assertEquals("12345678", limited("12345678", "123456789", 8))
        assertEquals("pasted text is cut", "12345678", limited("", "1234567890", 8))
        assertEquals("a longer value from before may get shorter", "123456789", limited("1234567890", "123456789", 8))
        assertEquals("1234567890", limited("1234567890", "12345678901", 8))
        assertEquals("anything goes", limited("", "anything goes", null))
        // A character outside the basic plane counts once and is never cut in half.
        assertEquals("😀😀", limited("", "😀😀😀", 2))
    }
}
