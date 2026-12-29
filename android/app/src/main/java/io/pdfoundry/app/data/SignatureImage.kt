package io.pdfoundry.app.data

import android.annotation.SuppressLint
import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import androidx.annotation.RequiresApi
import kotlin.math.max
import kotlin.math.roundToInt

/** Pixels as ARGB ints (the `Bitmap.getPixels` layout), row by row. */
class SignaturePixels(val argb: IntArray, val width: Int, val height: Int) {
    init {
        require(argb.size == width * height) { "${argb.size} pixels for $width x $height" }
    }

    fun toBitmap(): Bitmap = Bitmap.createBitmap(argb, width, height, Bitmap.Config.ARGB_8888)

    companion object {
        fun of(bitmap: Bitmap): SignaturePixels {
            val source = if (bitmap.config == Bitmap.Config.ARGB_8888) bitmap else bitmap.copy(Bitmap.Config.ARGB_8888, false)
            val pixels = IntArray(source.width * source.height)
            source.getPixels(pixels, 0, source.width, 0, 0, source.width, source.height)
            return SignaturePixels(pixels, source.width, source.height)
        }
    }
}

/**
 * A signature from a picture: the background (paper) removed and the result trimmed to the ink. The same steps run
 * on iOS and desktop (docs/superpowers/specs/2026-12-16-signature-from-image-design.md), so a photo gives the same
 * result everywhere. The pixel functions are pure, so they are tested without any UI.
 */
object SignatureImage {
    /** The longer side of a decoded picture, at most. Never upscaled. */
    const val MAX_SIDE = 1600
    /** Paper level never goes below this: a very dark picture is treated as already clean. */
    const val MIN_PAPER = 140
    /** Darker than the paper by this much or less: fully transparent. */
    const val CLEAR_BELOW = 18
    /** Darker than the paper by this much or more: fully opaque. In between, a linear ramp (soft edges). */
    const val SOLID_ABOVE = 60
    /** After the ramp, an alpha below this becomes 0: faint shading of the paper is dropped (same as iOS). */
    const val MIN_ALPHA = 32
    /** With background removal, pixels above this alpha count as ink when trimming. */
    const val TRIM_ALPHA = 8
    /** Space kept around the ink after trimming. */
    const val TRIM_MARGIN = 6

    private fun alpha(c: Int) = c ushr 24
    private fun red(c: Int) = (c shr 16) and 0xFF
    private fun green(c: Int) = (c shr 8) and 0xFF
    private fun blue(c: Int) = c and 0xFF

    /**
     * The pixel as it looks on white paper, opaque: each channel is channel x alpha + 255 x (1 - alpha), rounded. So a
     * see-through background counts as white paper. The colours of `Bitmap.getPixels` are not multiplied by their alpha.
     */
    private fun onWhite(c: Int): Int {
        val a = alpha(c)
        if (a == 255) return c
        fun mix(channel: Int) = (channel * a + 255 * (255 - a) + 127) / 255
        return (0xFF shl 24) or (mix(red(c)) shl 16) or (mix(green(c)) shl 8) or mix(blue(c))
    }

    /** Luminance 0..255 of an opaque pixel. */
    private fun luminance(c: Int): Float = 0.299f * red(c) + 0.587f * green(c) + 0.114f * blue(c)

    /**
     * The paper's brightness: from a 256-level histogram of luminance rounded to whole levels, the smallest level
     * whose running count reaches ceil(0.9 x pixels), at least [MIN_PAPER]. Same steps as iOS and desktop.
     */
    fun paperLevel(argb: IntArray): Int {
        if (argb.isEmpty()) return 255
        val histogram = IntArray(256)
        for (c in argb) histogram[luminance(onWhite(c)).roundToInt().coerceIn(0, 255)]++
        // ceil(0.9 * count) in whole numbers, so floating point never moves the level.
        val target = ((argb.size.toLong() * 9 + 9) / 10).coerceAtLeast(1)
        var seen = 0L
        var level = 255
        for (v in 0..255) {
            seen += histogram[v]
            if (seen >= target) { level = v; break }
        }
        return max(level, MIN_PAPER)
    }

    /**
     * Makes the paper transparent and keeps the ink: alpha follows how much darker than the paper a pixel is, and
     * the colour is divided by the paper's tint so blue ink stays blue on grey paper. A final alpha below
     * [MIN_ALPHA] becomes 0 (faint shading). See-through pixels are laid on white first. Returns a new array of the same size.
     */
    fun removeBackground(argb: IntArray, width: Int, height: Int): IntArray {
        require(argb.size == width * height)
        val paper = paperLevel(argb).toFloat()
        val out = IntArray(argb.size)
        val ramp = (SOLID_ABOVE - CLEAR_BELOW).toFloat()
        for (i in argb.indices) {
            val c = onWhite(argb[i])
            val darkness = paper - luminance(c)
            val coverage = ((darkness - CLEAR_BELOW) / ramp).coerceIn(0f, 1f)
            val a = (coverage * 255).roundToInt()
            if (a < MIN_ALPHA) continue
            val r = (red(c) * 255f / paper).roundToInt().coerceIn(0, 255)
            val g = (green(c) * 255f / paper).roundToInt().coerceIn(0, 255)
            val b = (blue(c) * 255f / paper).roundToInt().coerceIn(0, 255)
            out[i] = (a shl 24) or (r shl 16) or (g shl 8) or b
        }
        return out
    }

    /**
     * Crops to the pixels whose alpha is above [threshold], plus [margin] pixels on each side (kept inside the
     * picture). Null when no pixel is above the threshold.
     */
    fun trim(argb: IntArray, width: Int, height: Int, threshold: Int, margin: Int): SignaturePixels? {
        require(argb.size == width * height)
        var left = width
        var top = height
        var right = -1
        var bottom = -1
        for (y in 0 until height) {
            val row = y * width
            for (x in 0 until width) {
                if (alpha(argb[row + x]) > threshold) {
                    if (x < left) left = x
                    if (x > right) right = x
                    if (y < top) top = y
                    if (y > bottom) bottom = y
                }
            }
        }
        if (right < 0) return null
        left = (left - margin).coerceAtLeast(0)
        top = (top - margin).coerceAtLeast(0)
        right = (right + margin).coerceAtMost(width - 1)
        bottom = (bottom + margin).coerceAtMost(height - 1)
        val w = right - left + 1
        val h = bottom - top + 1
        if (w == width && h == height) return SignaturePixels(argb.copyOf(), width, height)
        val out = IntArray(w * h)
        for (y in 0 until h) System.arraycopy(argb, (top + y) * width + left, out, y * w, w)
        return SignaturePixels(out, w, h)
    }

    /**
     * The whole cleanup. With [removeBackground]: remove the paper, then trim to alpha > 8 plus a 6 px margin.
     * Without: only fully transparent borders are trimmed and the rest is kept as is. Null when nothing is left.
     */
    fun process(source: SignaturePixels, removeBackground: Boolean): SignaturePixels? =
        if (removeBackground) {
            trim(removeBackground(source.argb, source.width, source.height), source.width, source.height, TRIM_ALPHA, TRIM_MARGIN)
        } else {
            trim(source.argb, source.width, source.height, threshold = 0, margin = 0)
        }

    /** [process] for a bitmap, returning a bitmap. */
    fun process(source: Bitmap, removeBackground: Boolean): Bitmap? = process(SignaturePixels.of(source), removeBackground)?.toBitmap()

    /** The size that fits [maxSide] on the longer side, keeping the shape. Never larger than the original. */
    fun fittedSize(width: Int, height: Int, maxSide: Int = MAX_SIDE): Pair<Int, Int> {
        val longer = max(width, height)
        if (longer <= maxSide) return width to height
        val scale = maxSide.toFloat() / longer
        return (width * scale).roundToInt().coerceAtLeast(1) to (height * scale).roundToInt().coerceAtLeast(1)
    }

    /**
     * Decodes a picture the user chose: EXIF orientation applied, the longer side at most [maxSide], as a software
     * ARGB_8888 bitmap. Null when it cannot be read. Call it off the main thread.
     */
    fun decode(resolver: ContentResolver, uri: Uri, maxSide: Int = MAX_SIDE): Bitmap? = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) decodeModern(resolver, uri, maxSide) else decodeLegacy(resolver, uri, maxSide)
    }.getOrNull()?.let(::asArgb)

    /** Android 9 and later: ImageDecoder applies EXIF orientation itself and scales while decoding. */
    @RequiresApi(Build.VERSION_CODES.P)
    private fun decodeModern(resolver: ContentResolver, uri: Uri, maxSide: Int): Bitmap =
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(resolver, uri)) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val (w, h) = fittedSize(info.size.width, info.size.height, maxSide)
            if (w != info.size.width || h != info.size.height) decoder.setTargetSize(w, h)
        }

    /**
     * Android 8: BitmapFactory (sampled down first to save memory), then EXIF orientation and the exact size. The
     * platform ExifInterface reads the orientation tag reliably from a stream since API 24, so no AndroidX library.
     */
    @SuppressLint("ExifInterface")
    internal fun decodeLegacy(resolver: ContentResolver, uri: Uri, maxSide: Int = MAX_SIDE): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        // Only the size is read here; decodeStream itself returns null in this mode.
        (resolver.openInputStream(uri) ?: return null).use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
        val options = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) } ?: return null
        val orientation = runCatching {
            resolver.openInputStream(uri)?.use { ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL) }
        }.getOrNull() ?: ExifInterface.ORIENTATION_NORMAL

        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.setScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.setRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.setScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> { matrix.setRotate(90f); matrix.postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.setRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> { matrix.setRotate(-90f); matrix.postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.setRotate(-90f)
        }
        val rotated = if (matrix.isIdentity) decoded else Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
        val (w, h) = fittedSize(rotated.width, rotated.height, maxSide)
        return if (w == rotated.width && h == rotated.height) rotated else Bitmap.createScaledBitmap(rotated, w, h, true)
    }

    /** Wide-gamut or 16-bit pictures decode to other configs; the processing reads ARGB_8888. */
    private fun asArgb(bitmap: Bitmap): Bitmap =
        if (bitmap.config == Bitmap.Config.ARGB_8888) bitmap else bitmap.copy(Bitmap.Config.ARGB_8888, false)
}
