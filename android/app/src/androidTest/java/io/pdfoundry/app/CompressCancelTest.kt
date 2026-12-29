package io.pdfoundry.app

import android.graphics.Bitmap
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.graphics.image.LosslessFactory
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfItem
import io.pdfoundry.app.ui.CompressSheet
import io.pdfoundry.app.ui.PickedDocument
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Compress: Cancel, pressed in the real sheet while it works. */
@RunWith(AndroidJUnit4::class)
class CompressCancelTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    @Test
    fun cancelStopsAndLeavesNoFile() {
        PdfEngine.init(context)
        val root = File(context.cacheDir, "compress-cancel-${System.nanoTime()}").apply { mkdirs() }
        val name = "Pictures ${System.nanoTime()}"
        val file = File(root, "$name.pdf")
        // Many different pictures, each of which takes a moment.
        val random = java.util.Random(7)
        PDDocument().use { document ->
            repeat(40) {
                val picture = Bitmap.createBitmap(IntArray(1000 * 1000) { random.nextInt() or (0xFF shl 24) }, 1000, 1000, Bitmap.Config.ARGB_8888)
                val page = PDPage(PDRectangle.LETTER)
                document.addPage(page)
                PDPageContentStream(document, page).use { it.drawImage(LosslessFactory.createFromImage(document, picture), 0f, 0f, 200f, 200f) }
                picture.recycle()
            }
            document.save(file)
        }
        val before = file.length() to file.lastModified()
        val library = context.app.store.file(name).parentFile!!
        // Only what Compress makes of this file: on a new device the welcome guide is written meanwhile.
        fun left() = library.list().orEmpty().filter { name in it }
        var made: File? = null
        var shown by mutableStateOf(true)
        try {
            Screen {
                if (shown) CompressSheet(PickedDocument(PdfItem(file, pages = 40, size = 0, modified = 0, locked = false), temporary = false), null, onDismiss = { shown = false }, onDone = { made = it })
            }.use { screen ->
                screen.tap("Compress", last = true)
                screen.tap("Cancel")
                assertTrue("it still works", screen.gone("Cancel"))
                assertEquals("it can be started again", true, screen.find("Compress") != null && shown)
                assertEquals("it was finished before Cancel", null, screen.find("Saved", wait = 500))
                assertEquals(null, made)
            }
            assertEquals("no file is left behind", emptyList<String>(), left())
            assertEquals(before, file.length() to file.lastModified())
        } finally {
            left().forEach { File(library, it).delete() }
            root.deleteRecursively()
        }
    }
}
