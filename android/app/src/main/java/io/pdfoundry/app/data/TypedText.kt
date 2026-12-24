package io.pdfoundry.app.data

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSNumber
import kotlin.math.ceil
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** The colours of typed text; [key] is the name kept in the file, the same in all three apps. */
enum class TextColor(val label: String, val key: String, val argb: Int) {
    Black("Black", "black", Color.BLACK),
    Blue("Blue", "blue", 0xFF0D3399.toInt()),
    Red("Red", "red", 0xFFC62828.toInt())
}

/** Typed text as an image, and its size on the page in points. */
class TextPicture(val image: Bitmap, val width: Float, val height: Float)

/** Text the user typed: what it says, its size in points and its colour. The mark keeps all three, for Edit. */
data class TypedText(val text: String, val size: Float = START_SIZE, val color: TextColor = TextColor.Black) {
    /** The same text after its mark was made [factor] times as large. */
    fun scaled(factor: Float) = copy(size = scaledSize(size, factor))

    /** Written from right to left (its first letter decides). */
    val rightToLeft: Boolean get() = !java.text.Bidi(text, java.text.Bidi.DIRECTION_DEFAULT_LEFT_TO_RIGHT).baseIsLeftToRight()

    /**
     * The text drawn by Android (so every script is shaped correctly), in lines at most [maxWidth] points
     * wide. A very large text gets fewer pixels, never less of the text.
     */
    fun picture(maxWidth: Float): TextPicture {
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = this@TypedText.color.argb
            textSize = size * SHARP
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.NORMAL)
        }
        val longest = text.lines().maxOf { Layout.getDesiredWidth(it, paint) }
        val room = ((maxWidth - 2 * PAD_X) * SHARP).toInt().coerceAtLeast(1)
        val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, (ceil(longest).toInt() + 1).coerceIn(1, room)).setIncludePad(false).build()
        val width = layout.width / SHARP + 2 * PAD_X
        val height = layout.height / SHARP + 2 * PAD_Y
        val scale = minOf(SHARP, 6000f / maxOf(width, height), sqrt(MAX_PIXELS / (width * height)))
        val image = Bitmap.createBitmap(ceil(width * scale).toInt().coerceAtLeast(1), ceil(height * scale).toInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888)
        Canvas(image).apply {
            scale(scale, scale)
            translate(PAD_X, PAD_Y)
            scale(1 / SHARP, 1 / SHARP)
            layout.draw(this)
        }
        return TextPicture(image, width, height)
    }

    /** Writes the text, its size and its colour into its mark. */
    internal fun write(mark: COSDictionary) {
        mark.setString(COSName.CONTENTS, text)
        mark.setFloat(SIZE, size)
        mark.setName(COLOR, color.key)
    }

    companion object {
        const val START_SIZE = 12f
        val Sizes = listOf(8f, 10f, 12f, 14f, 18f, 24f, 36f)

        /** Pixels per point. */
        private const val SHARP = 4f
        private const val MAX_PIXELS = 6_000_000f
        private const val PAD_X = 4f
        private const val PAD_Y = 2f

        private val SIZE = COSName.getPDFName("PDFoundryTextSize")
        private val COLOR = COSName.getPDFName("PDFoundryTextColor")

        private fun scaledSize(size: Float, factor: Float) = (size * factor * 10).roundToInt().coerceAtLeast(1) / 10f

        /**
         * The typed text of one of PDFoundry's marks, [height] points tall as displayed; null when its text is
         * not in the file (images, and text placed before it was kept). Without a size, one is worked out.
         */
        internal fun of(mark: COSDictionary, kind: MarkKind, height: Float): TypedText? {
            if (kind != MarkKind.Stamp && kind != MarkKind.FreeText) return null
            val text = mark.getString(COSName.CONTENTS)?.replace("\r\n", "\n")?.replace('\r', '\n')?.takeIf { it.isNotBlank() } ?: return null
            val size = (mark.getDictionaryObject(SIZE) as? COSNumber)?.floatValue()?.takeIf { it > 0f }
                ?: (height / text.lines().size / 1.3f).roundToInt().coerceIn(6, 72).toFloat()
            // A name; a string is read too.
            val color = mark.getNameAsString(COLOR)
            return TypedText(text, size, TextColor.entries.find { it.key == color } ?: TextColor.Black)
        }

        /** Keeps the size in the file true when a text mark is made [factor] times as large. */
        internal fun resized(mark: COSDictionary, factor: Float) {
            val size = (mark.getDictionaryObject(SIZE) as? COSNumber)?.floatValue() ?: return
            mark.setFloat(SIZE, scaledSize(size, factor))
        }
    }
}
