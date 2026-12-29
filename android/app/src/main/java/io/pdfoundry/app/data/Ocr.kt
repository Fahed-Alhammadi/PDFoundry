package io.pdfoundry.app.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import com.googlecode.tesseract.android.TessBaseAPI
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDFont
import com.tom_roush.pdfbox.pdmodel.font.PDType0Font
import com.tom_roush.pdfbox.pdmodel.graphics.state.RenderingMode
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.tom_roush.pdfbox.util.Matrix
import java.io.File
import java.text.Bidi
import java.util.Locale
import java.util.concurrent.CancellationException

/** One recognised word: its text (in reading order) and its box in pixels of the page picture. */
data class OcrWord(val text: String, val left: Int, val top: Int, val right: Int, val bottom: Int)

/**
 * Make Searchable: recognises the words on pages that have no text and adds them as invisible text over
 * the words (text render mode 3), so search, selection and copy work while the page looks exactly the
 * same. Tesseract runs on the device with the bundled English and Arabic "fast" models; nothing is
 * downloaded.
 */
object Ocr {
    const val DPI = 300
    const val LANGUAGES = "eng+ara"
    private const val MAX_PIXELS = 12_000_000L
    private var appContext: Context? = null

    fun init(context: Context) {
        appContext = context.applicationContext
    }

    /** The pages (0-based) with no extractable text: the ones Make Searchable would process. */
    fun pagesNeedingText(file: File): List<Int> =
        PDDocument.load(file, MemoryUsageSetting.setupTempFileOnly()).use { document ->
            val stripper = PDFTextStripper()
            (0 until document.numberOfPages).filter { index ->
                stripper.startPage = index + 1
                stripper.endPage = index + 1
                runCatching { stripper.getText(document) }.getOrDefault("").isBlank()
            }
        }

    /** The bundled language data, copied once from the app's assets to its private files. */
    private fun dataPath(context: Context): String {
        val root = File(context.filesDir, "tesseract")
        val folder = File(root, "tessdata").apply { mkdirs() }
        for (name in LANGUAGES.split("+").map { "$it.traineddata" }) {
            val target = File(folder, name)
            val size = context.assets.openFd("tessdata/$name").use { it.length }
            if (target.length() == size) continue
            val temp = File(folder, "$name.tmp")
            context.assets.open("tessdata/$name").use { input -> temp.outputStream().use { input.copyTo(it) } }
            if (!temp.renameTo(target)) { temp.copyTo(target, overwrite = true); temp.delete() }
        }
        return root.path
    }

    /**
     * Recognises [pages] of [file] and adds their text. The work is done on a copy; [file] is replaced
     * only when every page is done and some text was found, so Cancel ([isCancelled], checked between
     * and during pages) or a failure leaves it exactly as it was. Returns how many pages got text (0: nothing changed).
     */
    fun run(file: File, pages: List<Int>, progress: (Int, Int) -> Unit = { _, _ -> }, isCancelled: () -> Boolean = { false }): Int {
        val context = appContext ?: throw PdfException("Text recognition isn't ready.")
        if (pages.isEmpty()) return 0
        val result = file.temporary()
        try {
            val found = HashMap<Int, Pair<List<OcrWord>, Float>>()
            val api = TessBaseAPI()
            try {
                if (!api.init(dataPath(context), LANGUAGES, TessBaseAPI.OEM_LSTM_ONLY)) throw PdfException("Text recognition could not start.")
                api.pageSegMode = TessBaseAPI.PageSegMode.PSM_AUTO
                ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
                    pdfRenderer(file, descriptor).use { renderer ->
                        pages.filter { it in 0 until renderer.pageCount }.forEachIndexed { done, index ->
                            if (isCancelled()) throw CancellationException()
                            progress(done, pages.size)
                            val (picture, scale) = renderer.openPage(index).use { page ->
                                var scale = DPI / 72f
                                val pixels = page.width.toLong() * page.height * scale * scale
                                if (pixels > MAX_PIXELS) scale *= kotlin.math.sqrt(MAX_PIXELS.toDouble() / pixels).toFloat()
                                val bitmap = Bitmap.createBitmap(Math.round(page.width * scale).coerceAtLeast(1), Math.round(page.height * scale).coerceAtLeast(1), Bitmap.Config.ARGB_8888)
                                bitmap.eraseColor(Color.WHITE)
                                page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                                bitmap to scale
                            }
                            try {
                                val words = recognise(api, picture, isCancelled)
                                if (words.isNotEmpty()) found[index] = words to scale
                            } finally {
                                picture.recycle()
                            }
                        }
                    }
                }
            } finally {
                api.recycle()
            }
            if (isCancelled()) throw CancellationException()
            progress(pages.size, pages.size)
            if (found.isEmpty()) return 0
            PDDocument.load(file, MemoryUsageSetting.setupTempFileOnly()).use { document ->
                addWords(document, found)
                document.save(result)
            }
            if (isCancelled()) throw CancellationException()
            if (!result.renameTo(file)) result.copyTo(file, overwrite = true)
            return found.size
        } finally {
            result.delete()
        }
    }

    private fun recognise(api: TessBaseAPI, picture: Bitmap, isCancelled: () -> Boolean): List<OcrWord> {
        api.setImage(picture)
        // Recognising one page takes seconds: Cancel stops Tesseract in the middle of it.
        val done = java.util.concurrent.atomic.AtomicBoolean(false)
        val watcher = Thread {
            while (!done.get()) {
                if (isCancelled()) {
                    api.stop()
                    return@Thread
                }
                try { Thread.sleep(50) } catch (e: InterruptedException) { return@Thread }
            }
        }.apply { isDaemon = true; start() }
        try {
            // getHOCRText runs recognition with Tesseract's progress monitor, which is what stop() cancels.
            api.getHOCRText(0)
        } finally {
            done.set(true)
            watcher.interrupt()
            watcher.join()
        }
        if (isCancelled()) throw CancellationException()
        val words = mutableListOf<OcrWord>()
        val iterator = api.resultIterator ?: return words
        try {
            iterator.begin()
            do {
                val text = iterator.getUTF8Text(TessBaseAPI.PageIteratorLevel.RIL_WORD)?.trim().orEmpty()
                val confidence = iterator.confidence(TessBaseAPI.PageIteratorLevel.RIL_WORD)
                val box = iterator.getBoundingRect(TessBaseAPI.PageIteratorLevel.RIL_WORD)
                if (text.isNotEmpty() && confidence >= 30f && box.width() > 0 && box.height() > 0) {
                    words += OcrWord(text, box.left, box.top, box.right, box.bottom)
                }
            } while (iterator.next(TessBaseAPI.PageIteratorLevel.RIL_WORD))
        } finally {
            iterator.delete()
        }
        api.clear()
        return words
    }

    /**
     * A word as it is drawn from left to right: the parts written from right to left turned round, numbers and
     * Latin letters in them as they are. Text extraction (PdfBox, the reader's own selection, other apps) does the
     * same again, letter by letter, which gives the word as recognised. So a mark comes before its letter here, and
     * a bracket is the one that is seen.
     */
    internal fun visualOrder(word: String): String {
        val bidi = Bidi(word, Bidi.DIRECTION_DEFAULT_LEFT_TO_RIGHT)
        if (bidi.isLeftToRight) return word
        val runs = (0 until bidi.runCount).toList().toTypedArray<Any>()
        Bidi.reorderVisually(ByteArray(runs.size) { bidi.getRunLevel(it).toByte() }, 0, runs, 0, runs.size)
        return runs.joinToString("") { run ->
            val part = word.substring(bidi.getRunStart(run as Int), bidi.getRunLimit(run))
            if (bidi.getRunLevel(run) % 2 == 0) part else part.reversed().map { mirrored[it] ?: it }.joinToString("")
        }
    }

    /**
     * Writes the words of each page in [found] (boxes in pixels of a picture of the displayed page, at so many pixels
     * per point) as invisible text, each word stretched to its box, on the page as displayed (rotation and crop box).
     */
    internal fun addWords(document: PDDocument, found: Map<Int, Pair<List<OcrWord>, Float>>) {
        val font = GlyphlessFont(document, found.values.flatMap { (words, _) -> words.map { it.text } })
        for ((index, value) in found) addInvisibleText(document, index, value.first, value.second, font)
    }

    private fun addInvisibleText(document: PDDocument, pageIndex: Int, words: List<OcrWord>, scale: Float, font: GlyphlessFont) {
        val page = document.getPage(pageIndex)
        val frame = PageFrame(page)
        PDPageContentStream(document, page, PDPageContentStream.AppendMode.APPEND, true, true).use { stream ->
            stream.transform(frame.toPage)
            stream.beginText()
            stream.setRenderingMode(RenderingMode.NEITHER)
            for (word in words) {
                val codes = font.codes(visualOrder(word.text))
                if (codes.isEmpty()) continue
                val left = word.left / scale
                val right = word.right / scale
                val bottom = frame.height - word.bottom / scale
                val height = (word.bottom - word.top) / scale
                val size = height.coerceAtLeast(1f)
                stream.setFont(font.font, size)
                stream.setHorizontalScaling((right - left) / (codes.size * GlyphlessFont.ADVANCE * size) * 100f)
                // The baseline a fifth of the way up the box: the rest is for letters that hang below it.
                stream.setTextMatrix(Matrix(1f, 0f, 0f, 1f, left, bottom + height * 0.2f))
                // PdfBox can only write text in fonts that have the letters.
                @Suppress("DEPRECATION")
                stream.appendRawCommands(codes.joinToString("", "<", "> Tj\n") { "%04X".format(Locale.ROOT, it) })
            }
            stream.endText()
        }
    }
}

/** Brackets and quotes that are seen the other way round in text written from right to left. */
internal val mirrored = "()[]{}<>«»".chunked(2).flatMap { listOf(it[0] to it[1], it[1] to it[0]) }.toMap()

/**
 * A font without any glyphs for the letters in [texts], as Tesseract uses it in its own PDFs: nothing is ever drawn
 * with it, it only says which letter each code stands for. So every script works, and no font goes into the file.
 */
private class GlyphlessFont(document: PDDocument, texts: List<String>) {
    // Code n + 1 is the n-th letter. A code has two bytes, far more than one document has different letters.
    private val codes = LinkedHashMap<Int, Int>().apply { texts.forEach { text -> text.codePoints().forEach { if (size < 0xFFFF) putIfAbsent(it, size + 1) } } }

    val font: PDFont

    init {
        fun name(text: String) = COSName.getPDFName(text)
        val descriptor = COSDictionary().apply {
            setItem(COSName.TYPE, COSName.FONT_DESC)
            setName(COSName.FONT_NAME, NAME)
            setInt(COSName.FLAGS, 5)
            setItem(COSName.FONT_BBOX, PDRectangle(500f, 1000f))
            setInt(COSName.ITALIC_ANGLE, 0)
            setInt(COSName.ASCENT, 1000)
            setInt(COSName.DESCENT, 0)
            setInt(COSName.CAP_HEIGHT, 1000)
            setInt(COSName.STEM_V, 80)
        }
        val descendant = COSDictionary().apply {
            setItem(COSName.TYPE, COSName.FONT)
            setItem(COSName.SUBTYPE, COSName.CID_FONT_TYPE2)
            setName(COSName.BASE_FONT, NAME)
            setItem(COSName.CIDSYSTEMINFO, COSDictionary().apply { setString(COSName.REGISTRY, "Adobe"); setString(COSName.ORDERING, "Identity"); setInt(COSName.SUPPLEMENT, 0) })
            setItem(COSName.FONT_DESC, descriptor)
            setInt(COSName.DW, (ADVANCE * 1000).toInt())
            setItem(COSName.CID_TO_GID_MAP, COSName.IDENTITY)
        }
        val letters = document.document.createCOSStream()
        letters.createOutputStream(COSName.FLATE_DECODE).use { it.write(toUnicode().toByteArray(Charsets.US_ASCII)) }
        font = PDType0Font(COSDictionary().apply {
            setItem(COSName.TYPE, COSName.FONT)
            setItem(COSName.SUBTYPE, COSName.TYPE0)
            setName(COSName.BASE_FONT, NAME)
            setItem(COSName.ENCODING, name("Identity-H"))
            setItem(COSName.DESCENDANT_FONTS, COSArray().apply { add(descendant) })
            setItem(COSName.TO_UNICODE, letters)
        })
    }

    fun codes(text: String): List<Int> = text.codePoints().toArray().toList().mapNotNull { codes[it] }

    /** The letter of each code, as UTF-16. */
    private fun toUnicode() = buildString {
        append("/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n")
        append("/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n")
        append("1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n")
        for (part in codes.entries.chunked(100)) {
            append("${part.size} beginbfchar\n")
            for ((letter, code) in part) append("<${hex(code)}> <${String(Character.toChars(letter)).map { hex(it.code) }.joinToString("")}>\n")
            append("endbfchar\n")
        }
        append("endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n")
    }

    private fun hex(value: Int) = "%04X".format(Locale.ROOT, value)

    companion object {
        /** Every letter is half as wide as the text is high. */
        const val ADVANCE = 0.5f
        private const val NAME = "GlyphLessFont"
    }
}
