package io.pdfoundry.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.pdfoundry.app.data.FolderExport
import io.pdfoundry.app.data.ImageFolder
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.IOException
import java.io.OutputStream

/** Export as Images › Save to Folder: a picture the folder's app refuses is reported, cleaned up and can be retried. */
@RunWith(AndroidJUnit4::class)
class FolderExportTest {
    private lateinit var root: File
    private lateinit var made: List<File>

    /** A folder backed by real files that refuses to create the names in [refuseCreate] and breaks writes of [breakWrite]. */
    private inner class Folder(var refuseCreate: Set<String> = emptySet(), var breakWrite: Set<String> = emptySet()) : ImageFolder<File> {
        val dir = File(root, "out").apply { mkdirs() }
        override fun create(name: String, mime: String): File? =
            if (name in refuseCreate) null else File(dir, name).apply { createNewFile() }
        override fun open(file: File): OutputStream? {
            val out = file.outputStream()
            if (file.name !in breakWrite) return out
            return object : OutputStream() {
                override fun write(b: Int) = throw IOException("disk full")
                override fun close() = out.close()
            }
        }
        override fun delete(file: File) {
            file.delete()
        }
    }

    @Before
    fun setUp() {
        root = File(InstrumentationRegistry.getInstrumentation().targetContext.cacheDir, "folder-export-${System.nanoTime()}")
        val pictures = File(root, "pictures").apply { mkdirs() }
        made = (1..3).map { page -> File(pictures, "Lease page $page.png").apply { writeText("picture $page") } }
    }

    @After
    fun tearDown() {
        root.deleteRecursively()
    }

    @Test
    fun aRefusedPictureIsReportedByPageAndOnlyItIsRetried() {
        val folder = Folder(refuseCreate = setOf("Lease page 2.png"))
        val first = FolderExport.write(folder, made, "image/png")
        assertEquals(2, first.saved)
        assertEquals(listOf(1), first.failed)
        assertEquals("Saved 2 of 3 pictures. Page 2 couldn't be saved.", FolderExport.summary(2, 3, listOf(2)))

        folder.refuseCreate = emptySet()
        val retry = FolderExport.write(folder, first.failed.map { made[it] }, "image/png")
        assertEquals(1, retry.saved)
        assertEquals(emptyList<Int>(), retry.failed)
        assertEquals(listOf("Lease page 1.png", "Lease page 2.png", "Lease page 3.png"), folder.dir.list()!!.sorted())
        assertEquals("picture 2", File(folder.dir, "Lease page 2.png").readText())
    }

    @Test
    fun aPictureThatBreaksWhileWritingLeavesNoPartFileBehind() {
        val folder = Folder(breakWrite = setOf("Lease page 3.png"))
        val result = FolderExport.write(folder, made, "image/png")
        assertEquals(2, result.saved)
        assertEquals(listOf(2), result.failed)
        assertFalse(File(folder.dir, "Lease page 3.png").exists())
    }

    @Test
    fun cancelStopsBetweenTwoPicturesAndKeepsTheOnesSaved() {
        val folder = Folder()
        val result = FolderExport.write(folder, made, "image/png", isCancelled = { folder.dir.list()!!.size == 2 })
        assertEquals(2, result.saved)
        assertTrue(result.stopped)
        assertEquals("the picture that was not started is no failure", emptyList<Int>(), result.failed)
        assertEquals(listOf("Lease page 1.png", "Lease page 2.png"), folder.dir.list()!!.sorted())
        assertEquals("picture 2", File(folder.dir, "Lease page 2.png").readText())
        // Pressed while the last picture was written: they are all there, nothing was stopped.
        assertFalse(FolderExport.write(Folder(), made.take(1), "image/png", isCancelled = { folder.dir.list()!!.size > 2 }).stopped)
    }

    @Test
    fun theSummaryNamesEveryPageLeft() {
        assertEquals("Saved 3 pictures.", FolderExport.summary(3, 3, emptyList()))
        assertEquals("Saved 1 picture.", FolderExport.summary(1, 1, emptyList()))
        assertEquals("Export stopped. No pictures were saved.", FolderExport.stopped(0))
        assertEquals("Export stopped. 1 picture was already saved.", FolderExport.stopped(1))
        assertEquals("Saved 1 of 4 pictures. Pages 2, 3 and 4 couldn't be saved.", FolderExport.summary(1, 4, listOf(4, 2, 3)))
    }
}
