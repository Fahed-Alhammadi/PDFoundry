package io.pdfoundry.app.data

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.PDResources
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.common.PDStream
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotation
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAppearanceDictionary
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAppearanceStream
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDAcroForm
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDTextField
import com.tom_roush.pdfbox.rendering.ImageType
import com.tom_roush.pdfbox.rendering.PDFRenderer
import java.io.Closeable
import java.io.File

/**
 * Draws a page's marks (annotations) over a page that PdfRenderer rendered.
 *
 * PdfRenderer draws page content only, never annotations (checked on API 35; see AnnotationTest), so
 * the marks are rendered here with PdfBox from their appearance streams: once for marks drawn normally,
 * once for marks that multiply (highlights), which are blended onto the page pixel by pixel so the text
 * under them stays dark. Links and popups are left to the reader. So are form fields where PdfRenderer draws them
 * ([rendererDrawsFields]); elsewhere, or with [widgets], they are drawn here too.
 *
 * The document is loaded once, read-only; its pages' content is emptied in memory so only the marks are
 * drawn. Nothing is ever written back.
 */
class AnnotationLayer(file: File, private val widgets: Boolean = false, private val strict: Boolean = false) : Closeable {
    // Loaded at once, when the page renderer opens the same file, so both read the same version of it
    // (changes replace a file by renaming a new one over it: a file already open keeps its contents).
    private var document: PDDocument? = try {
        PDDocument.load(file, MemoryUsageSetting.setupTempFileOnly())
    } catch (e: Throwable) {
        if (strict) throw e
        null
    }
    private val emptied = HashSet<Int>()

    private fun document(): PDDocument? = document

    val encrypted: Boolean = document?.isEncrypted == true

    /** Reads something else from the loaded document (never its pages' content, which is emptied here). Null when it could not be loaded. */
    fun <T> read(block: (PDDocument) -> T): T? = document?.let(block)

    /** True when the page has marks to draw. */
    private fun marksOn(document: PDDocument, pageIndex: Int): List<PDAnnotation> =
        runCatching { document.getPage(pageIndex).annotations }.getOrDefault(emptyList()).filter { drawn(it) || (it.subtype == "Widget" && !it.isHidden && !it.isNoView && it.normalAppearanceStream != null && (widgets || !rendererDrawsFields)) }

    /** Paints the marks of [pageIndex] onto [page], a rendering of the displayed page at any size. */
    fun draw(pageIndex: Int, page: Bitmap) {
        try {
            val document = document() ?: return
            if (pageIndex !in 0 until document.numberOfPages) return
            val marks = marksOn(document, pageIndex)
            if (marks.isEmpty()) return
            if (failForTest) throw java.io.IOException("Drawing failed (test)")
            if (emptied.add(pageIndex)) document.getPage(pageIndex).setContents(PDStream(document))
            val frame = PageFrame(document.getPage(pageIndex))
            val scale = page.width / frame.width
            val renderer = PDFRenderer(document)
            val multiplied = marks.filter { multiplies(it) }.toSet()
            if (marks.any { it !in multiplied }) {
                renderer.setAnnotationsFilter { it.cosObject in marks.filter { m -> m !in multiplied }.map { m -> m.cosObject } }
                val layer = renderer.renderImage(pageIndex, scale, ImageType.ARGB)
                Canvas(page).drawBitmap(layer, null, Rect(0, 0, page.width, page.height), Paint(Paint.FILTER_BITMAP_FLAG))
                layer.recycle()
            }
            if (multiplied.isNotEmpty()) {
                val cos = multiplied.map { it.cosObject }
                renderer.setAnnotationsFilter { it.cosObject in cos }
                val rendered = renderer.renderImage(pageIndex, scale, ImageType.ARGB)
                val layer = if (rendered.width == page.width && rendered.height == page.height) rendered else Bitmap.createScaledBitmap(rendered, page.width, page.height, true)
                multiply(layer, page)
                if (layer !== rendered) layer.recycle()
                rendered.recycle()
            }
        } catch (e: Throwable) {
            // A mark that can't be drawn must not keep the page from showing. In [strict] mode (redaction,
            // which deletes the marks it presses into the page) the change fails instead.
            // Too little memory: the caller tries again with a smaller picture.
            if (strict || e is OutOfMemoryError) throw e
        }
    }

    override fun close() {
        runCatching { document?.close() }
        document = null
    }

    companion object {
        private val skipped = setOf("Widget", "Link", "Popup")

        /**
         * Whether this phone's PdfRenderer shows what is filled in: it does on Android 15 and not on Android 10. Which
         * versions do is not documented, so it is tried once, with a black field on a small page.
         */
        private val rendererDrawsFields: Boolean by lazy {
            val file = File.createTempFile("fields", ".pdf")
            try {
                PDDocument().use { document ->
                    val page = PDPage(PDRectangle(20f, 20f))
                    document.addPage(page)
                    val form = PDAcroForm(document)
                    document.documentCatalog.acroForm = form
                    val field = PDTextField(form).apply { partialName = "black" }
                    val look = PDAppearanceStream(document).apply { bBox = PDRectangle(20f, 20f); resources = PDResources() }
                    PDPageContentStream(document, look).use { it.addRect(0f, 0f, 20f, 20f); it.fill() }
                    field.widgets.first().apply {
                        rectangle = PDRectangle(20f, 20f)
                        this.page = page
                        appearance = PDAppearanceDictionary().apply { setNormalAppearance(look) }
                        page.annotations = listOf(this)
                    }
                    form.fields = listOf(field)
                    document.save(file)
                }
                val shown = Bitmap.createBitmap(20, 20, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.WHITE) }
                ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
                    PdfRenderer(descriptor).use { renderer -> renderer.openPage(0).use { it.render(shown, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY) } }
                }
                Color.red(shown.getPixel(10, 10)) < 100
            } catch (e: Exception) {
                // Drawn twice looks the same; not drawn would hide what was filled in.
                false
            } finally {
                file.delete()
            }
        }

        /** Tests only: makes drawing a page's marks fail, as a damaged appearance would. */
        @androidx.annotation.VisibleForTesting
        @Volatile var failForTest = false

        fun drawn(a: PDAnnotation): Boolean =
            a.subtype !in skipped && !a.isHidden && !a.isNoView && a.normalAppearanceStream != null

        /** A highlight, or a mark whose appearance multiplies (the freehand highlighter). */
        fun multiplies(a: PDAnnotation): Boolean {
            if (a.subtype == "Highlight") return true
            val states = a.normalAppearanceStream?.resources?.cosObject?.getDictionaryObject(COSName.EXT_G_STATE) as? COSDictionary ?: return false
            return states.values.any { (it.let { s -> (s as? com.tom_roush.pdfbox.cos.COSObject)?.`object` ?: s } as? COSDictionary)?.getNameAsString(COSName.BM) == "Multiply" }
        }

        /**
         * [page] = page × (1 − a) + (page × layer) × a, per channel: a multiply blend of the (unpremultiplied)
         * layer colour, weighted by its alpha.
         */
        fun multiply(layer: Bitmap, page: Bitmap) {
            val w = page.width
            val h = page.height
            val top = IntArray(w)
            val bottom = IntArray(w)
            for (y in 0 until h) {
                layer.getPixels(top, 0, w, 0, y, w, 1)
                page.getPixels(bottom, 0, w, 0, y, w, 1)
                var changed = false
                for (x in 0 until w) {
                    val s = top[x]
                    val a = s ushr 24
                    if (a == 0) continue
                    val d = bottom[x]
                    fun mix(sc: Int, dc: Int) = (dc * (255 - a) + dc * sc / 255 * a) / 255
                    val r = mix((s shr 16) and 0xFF, (d shr 16) and 0xFF)
                    val g = mix((s shr 8) and 0xFF, (d shr 8) and 0xFF)
                    val b = mix(s and 0xFF, d and 0xFF)
                    bottom[x] = (d and 0xFF000000.toInt()) or (r shl 16) or (g shl 8) or b
                    changed = true
                }
                if (changed) page.setPixels(bottom, 0, w, 0, y, w, 1)
            }
        }
    }
}
