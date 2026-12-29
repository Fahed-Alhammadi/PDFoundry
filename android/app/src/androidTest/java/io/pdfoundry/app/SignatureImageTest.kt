package io.pdfoundry.app

import android.graphics.Bitmap
import android.graphics.Color
import android.media.ExifInterface
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.pdfoundry.app.data.SignatureImage
import io.pdfoundry.app.data.SignaturePixels
import io.pdfoundry.app.data.SignatureStore
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Signature from a picture: background removal, trimming, decoding and saving (spec 2026-12-16). */
@RunWith(AndroidJUnit4::class)
class SignatureImageTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File

    @Before
    fun setUp() {
        folder = File(context.cacheDir, "signature-image-test").apply { deleteRecursively(); mkdirs() }
    }

    @After
    fun tearDown() {
        folder.deleteRecursively()
    }

    private fun argb(a: Int, r: Int, g: Int, b: Int) = (a shl 24) or (r shl 16) or (g shl 8) or b

    /** A [w]x[h] picture filled with [paper] and a filled rectangle of [ink] from (x0, y0) to (x1, y1) inclusive. */
    private fun picture(w: Int, h: Int, paper: Int, ink: Int, x0: Int, y0: Int, x1: Int, y1: Int): SignaturePixels {
        val px = IntArray(w * h) { paper }
        for (y in y0..y1) for (x in x0..x1) px[y * w + x] = ink
        return SignaturePixels(px, w, h)
    }

    private fun SignaturePixels.at(x: Int, y: Int) = argb[y * width + x]

    @Test
    fun whitePaperBlackStrokeKeepsStrokeAndClearsPaper() {
        val src = picture(100, 60, Color.WHITE, Color.BLACK, 20, 25, 79, 34)
        val out = SignatureImage.removeBackground(src.argb, src.width, src.height)
        assertEquals("paper is transparent", 0, Color.alpha(out[5 * 100 + 5]))
        val stroke = out[30 * 100 + 50]
        assertEquals("stroke is opaque", 255, Color.alpha(stroke))
        assertTrue("stroke stays dark", Color.red(stroke) < 20 && Color.green(stroke) < 20 && Color.blue(stroke) < 20)
    }

    @Test
    fun greyPaperBlueInkKeepsBlueAndClearsPaper() {
        // Luminance of (200, 200, 200) is 200: a grey photo of white paper.
        val paper = Color.rgb(200, 200, 200)
        val ink = Color.rgb(30, 50, 150)
        val src = picture(100, 60, paper, ink, 20, 25, 79, 34)
        assertEquals(200, SignatureImage.paperLevel(src.argb))
        val out = SignatureImage.removeBackground(src.argb, src.width, src.height)
        assertEquals("paper is transparent", 0, Color.alpha(out[2 * 100 + 2]))
        val kept = out[30 * 100 + 50]
        assertEquals(255, Color.alpha(kept))
        assertTrue("ink stays blue", Color.blue(kept) > Color.red(kept))
        // Un-tinted by the paper: 150 * 255 / 200 = 191.
        assertEquals(191, Color.blue(kept))
    }

    @Test
    fun softEdgeIsHalfTransparent() {
        // Darkness 39 is half way between 18 and 60.
        val edge = Color.rgb(216, 216, 216)
        val src = picture(20, 20, Color.WHITE, edge, 0, 0, 0, 0)
        val out = SignatureImage.removeBackground(src.argb, src.width, src.height)
        assertEquals(128, Color.alpha(out[0]))
    }

    @Test
    fun faintShadingBelowMinimumAlphaIsDropped() {
        // On white paper: darkness 22 gives a ramp alpha of 24 (below 32), dropped; darkness 27 gives 55, kept.
        val faint = Color.rgb(233, 233, 233)
        val light = Color.rgb(228, 228, 228)
        val src = SignaturePixels(IntArray(100) { when (it) { 0 -> faint; 1 -> light; else -> Color.WHITE } }, 10, 10)
        val out = SignatureImage.removeBackground(src.argb, src.width, src.height)
        assertEquals(0, out[0])
        assertEquals(55, Color.alpha(out[1]))
        assertTrue(Color.alpha(out[1]) >= SignatureImage.MIN_ALPHA)
    }

    @Test
    fun aFaintSeeThroughPixelCountsAsWhatItLooksLikeOnWhite() {
        // Black at alpha 24 is (231, 231, 231) on white: darkness 24, a ramp alpha of 36. At alpha 23 it is 30, below 32: dropped.
        val src = SignaturePixels(IntArray(100) { if (it == 0) argb(24, 0, 0, 0) else Color.WHITE }, 10, 10)
        assertEquals(argb(36, 231, 231, 231), SignatureImage.removeBackground(src.argb, 10, 10)[0])
        val below = SignaturePixels(IntArray(100) { if (it == 0) argb(23, 0, 0, 0) else Color.WHITE }, 10, 10)
        assertEquals(0, SignatureImage.removeBackground(below.argb, 10, 10)[0])
    }

    @Test
    fun aSeeThroughPictureIsReadAsInkOnWhitePaper() {
        val ink = Color.rgb(120, 120, 120)
        // The same strokes on white paper and on nothing, whatever colour the nothing has.
        val onPaper = picture(100, 60, Color.WHITE, ink, 20, 25, 79, 34)
        val expected = SignatureImage.process(onPaper, removeBackground = true)!!
        assertEquals("the ink is kept in full", 255, Color.alpha(expected.at(10, 10)))
        for (nothing in listOf(argb(0, 0, 0, 0), argb(0, 255, 255, 255))) {
            val clear = picture(100, 60, nothing, ink, 20, 25, 79, 34)
            assertEquals(255, SignatureImage.paperLevel(clear.argb))
            val out = SignatureImage.process(clear, removeBackground = true)!!
            assertEquals(expected.width to expected.height, out.width to out.height)
            assertArrayEquals(expected.argb, out.argb)
            // As a bitmap, which holds its colours multiplied by their alpha.
            assertEquals(255, Color.alpha(SignatureImage.process(clear.toBitmap(), removeBackground = true)!!.getPixel(10, 10)))
        }
    }

    @Test
    fun halfSeeThroughInkIsMixedWithWhite() {
        // Blue (0, 0, 200) at alpha 128 on white: 255 - 128 = 127, and 200 * 128 / 255 + 127 = 227.
        val src = picture(100, 60, argb(0, 0, 0, 0), argb(128, 0, 0, 200), 20, 25, 79, 34)
        assertEquals(argb(255, 127, 127, 227), SignatureImage.removeBackground(src.argb, 100, 60)[30 * 100 + 50])
    }

    @Test
    fun alreadyTransparentPixelsStayTransparent() {
        val src = picture(40, 40, argb(0, 255, 255, 255), Color.BLACK, 10, 10, 29, 29)
        val out = SignatureImage.removeBackground(src.argb, src.width, src.height)
        assertEquals(0, Color.alpha(out[0]))
        assertEquals(255, Color.alpha(out[20 * 40 + 20]))
    }

    @Test
    fun paperLevelIsTheNinetiethPercentileOfRoundedLuminance() {
        // 10 pixels: ceil(0.9 x 10) = 9 must be reached. 9 at 200 and 1 at 250: level 200.
        val grey = Color.rgb(200, 200, 200)
        val light = Color.rgb(250, 250, 250)
        assertEquals(200, SignatureImage.paperLevel(IntArray(10) { if (it < 9) grey else light }))
        // 8 at 150 and 2 at 250: the 9th pixel is at 250.
        assertEquals(250, SignatureImage.paperLevel(IntArray(10) { if (it < 8) Color.rgb(150, 150, 150) else light }))
        // 11 pixels: ceil(9.9) = 10. 9 at 200 and 2 at 250: 250, not 200.
        assertEquals(250, SignatureImage.paperLevel(IntArray(11) { if (it < 9) grey else light }))
        // Luminance is rounded to a whole level: (201, 200, 200) is 200.299, level 200.
        assertEquals(200, SignatureImage.paperLevel(IntArray(10) { Color.rgb(201, 200, 200) }))
    }

    @Test
    fun veryDarkPictureClampsPaperLevel() {
        val src = picture(10, 10, Color.rgb(60, 60, 60), Color.BLACK, 0, 0, 1, 1)
        assertEquals(SignatureImage.MIN_PAPER, SignatureImage.paperLevel(src.argb))
    }

    @Test
    fun transparentPngPassesThroughUnchangedWhenOff() {
        val ink = argb(200, 10, 20, 200)
        val src = picture(50, 30, argb(0, 0, 0, 0), ink, 0, 0, 49, 29)
        val out = SignatureImage.process(src, removeBackground = false)
        assertNotNull(out)
        assertEquals(50, out!!.width)
        assertEquals(30, out.height)
        assertArrayEquals(src.argb, out.argb)
    }

    @Test
    fun offTrimsOnlyFullyTransparentBorders() {
        val ink = argb(3, 10, 20, 200) // faint, but not fully transparent: kept when off
        val src = picture(50, 30, argb(0, 0, 0, 0), ink, 10, 5, 19, 14)
        val out = SignatureImage.process(src, removeBackground = false)!!
        assertEquals(10, out.width)
        assertEquals(10, out.height)
        assertEquals(ink, out.at(0, 0))
    }

    @Test
    fun opaquePhotoIsUnchangedWhenOff() {
        val src = picture(30, 20, Color.WHITE, Color.BLACK, 5, 5, 6, 6)
        val out = SignatureImage.process(src, removeBackground = false)!!
        assertArrayEquals(src.argb, out.argb)
    }

    @Test
    fun allWhitePictureGivesNothing() {
        val src = SignaturePixels(IntArray(80 * 40) { Color.WHITE }, 80, 40)
        assertNull(SignatureImage.process(src, removeBackground = true))
    }

    @Test
    fun fullyTransparentPictureGivesNothingWhenOff() {
        val src = SignaturePixels(IntArray(20 * 20), 20, 20)
        assertNull(SignatureImage.process(src, removeBackground = false))
    }

    @Test
    fun trimKeepsSixPixelMargin() {
        val src = picture(200, 100, Color.WHITE, Color.BLACK, 50, 40, 149, 59)
        val out = SignatureImage.process(src, removeBackground = true)!!
        assertEquals(100 + 2 * SignatureImage.TRIM_MARGIN, out.width)
        assertEquals(20 + 2 * SignatureImage.TRIM_MARGIN, out.height)
        assertEquals("margin is clear", 0, Color.alpha(out.at(0, 0)))
        assertEquals("ink starts after the margin", 255, Color.alpha(out.at(6, 6)))
        assertEquals(0, Color.alpha(out.at(5, 6)))
    }

    @Test
    fun trimMarginStaysInsideThePicture() {
        val src = picture(100, 50, Color.WHITE, Color.BLACK, 0, 0, 9, 4)
        val out = SignatureImage.process(src, removeBackground = true)!!
        assertEquals(10 + SignatureImage.TRIM_MARGIN, out.width)
        assertEquals(5 + SignatureImage.TRIM_MARGIN, out.height)
        assertEquals(255, Color.alpha(out.at(0, 0)))
    }

    @Test
    fun trimThresholdIgnoresFaintPixels() {
        val px = IntArray(50 * 50)
        px[0] = argb(8, 0, 0, 0) // at the threshold: not ink
        px[25 * 50 + 25] = argb(9, 0, 0, 0)
        val out = SignatureImage.trim(px, 50, 50, SignatureImage.TRIM_ALPHA, 0)!!
        assertEquals(1, out.width)
        assertEquals(1, out.height)
    }

    @Test
    fun fittedSizeNeverUpscales() {
        assertEquals(800 to 600, SignatureImage.fittedSize(800, 600))
        assertEquals(1600 to 1200, SignatureImage.fittedSize(4000, 3000))
        assertEquals(900 to 1600, SignatureImage.fittedSize(1800, 3200))
    }

    @Test
    fun decodeAppliesExifOrientationAndMaxSide() {
        // A wide 2400x1200 JPEG marked "rotate 90": shown upright it is tall, then fitted to 1600 on the long side.
        val file = File(folder, "photo.jpg")
        val bitmap = Bitmap.createBitmap(2400, 1200, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.WHITE) }
        file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 90, it) }
        ExifInterface(file.path).apply {
            setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_90.toString())
            saveAttributes()
        }
        val uri = Uri.fromFile(file)
        val results = mapOf(
            "ImageDecoder" to SignatureImage.decode(context.contentResolver, uri),
            "BitmapFactory" to SignatureImage.decodeLegacy(context.contentResolver, uri)
        )
        for ((path, decoded) in results) {
            assertNotNull(path, decoded)
            assertEquals(800, decoded!!.width)
            assertEquals(1600, decoded.height)
        }
    }

    @Test
    fun decodeRefusesSomethingThatIsNotAPicture() {
        val file = File(folder, "not-an-image.jpg").apply { writeText("hello") }
        assertNull(SignatureImage.decode(context.contentResolver, Uri.fromFile(file)))
        assertNull(SignatureImage.decode(context.contentResolver, Uri.fromFile(File(folder, "missing.png"))))
    }

    @Test
    fun processedImageIsSavedAndListedLikeADrawnOne() {
        val src = picture(300, 120, Color.rgb(230, 228, 220), Color.rgb(20, 30, 120), 40, 50, 259, 69)
        val cleaned = SignatureImage.process(src.toBitmap(), removeBackground = true)!!
        val store = SignatureStore(context, "signatures", root = folder)
        store.add(cleaned)
        assertEquals(1, store.signatures.size)
        val reloaded = SignatureStore(context, "signatures", root = folder).signatures.single().image
        assertEquals(cleaned.width, reloaded.width)
        assertEquals(cleaned.height, reloaded.height)
        assertEquals("transparent corner survives PNG", 0, Color.alpha(reloaded.getPixel(0, 0)))
        assertEquals(255, Color.alpha(reloaded.getPixel(reloaded.width / 2, reloaded.height / 2)))
    }
}
