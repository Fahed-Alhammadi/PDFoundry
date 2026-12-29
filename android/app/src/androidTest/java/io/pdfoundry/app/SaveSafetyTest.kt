package io.pdfoundry.app

import android.graphics.Paint
import android.graphics.pdf.PdfDocument
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.pdfoundry.app.data.DocumentStore
import io.pdfoundry.app.data.Held
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.data.SaveHeldException
import io.pdfoundry.app.ui.ReaderState
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Section 1 and 2 of the save-safety spec: no save ever writes over a version made elsewhere. */
@RunWith(AndroidJUnit4::class)
class SaveSafetyTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var folder: File
    private lateinit var outsideFolder: File
    private lateinit var root: File
    private lateinit var outside: FolderFiles
    private lateinit var store: DocumentStore

    @Before
    fun setUp() {
        PdfEngine.init(context)
        folder = File(context.cacheDir, "save-safety-${System.nanoTime()}")
        outsideFolder = File(folder, "Contracts").apply { mkdirs() }
        root = File(folder, "app").apply { mkdirs() }
        outside = FolderFiles(context)
        store = DocumentStore(context, outside, root)
    }

    @After
    fun tearDown() {
        folder.deleteRecursively()
    }

    private fun pdf(label: String, pages: Int): ByteArray {
        val document = PdfDocument()
        val paint = Paint().apply { textSize = 24f }
        repeat(pages) { index ->
            val page = document.startPage(PdfDocument.PageInfo.Builder(612, 792, index + 1).create())
            page.canvas.drawText("$label page ${index + 1}", 72f, 96f, paint)
            document.finishPage(page)
        }
        val out = java.io.ByteArrayOutputStream()
        document.writeTo(out)
        document.close()
        return out.toByteArray()
    }

    private fun makePdf(name: String, pages: Int) = File(outsideFolder, "$name.pdf").apply { writeBytes(pdf(name, pages)) }

    /** Another app writes its own version of the file. */
    private fun changeElsewhere(file: File, pages: Int = 3) {
        val modified = file.lastModified()
        file.writeBytes(pdf("Elsewhere", pages))
        file.setLastModified(modified + 5_000)
    }

    private fun pageCount(file: File) = PdfSource(file).use { it.pageCount }

    private fun open(file: File) = runBlocking { store.open(listOf(Uri.fromFile(file))).single() }

    // Section 1: the check before every write ----------------------------------------------------

    @Test
    fun aFileChangedElsewhereIsNeverWrittenOver() = runBlocking {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        changeElsewhere(lease)
        val theirs = lease.readBytes()

        PdfEngine.addBlankPage(working, 0)
        val error = assertThrows(SaveHeldException::class.java) { runBlocking { store.push(working) } }

        assertEquals(Held.Changed, error.reason)
        assertArrayEquals(theirs, lease.readBytes())
        assertEquals(2, pageCount(working))
    }

    @Test
    fun aProviderWithoutDatesStillCatchesAChange() = runBlocking {
        outside.noDate = true
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        lease.writeBytes(pdf("Elsewhere", 1))

        PdfEngine.addBlankPage(working, 0)
        val error = assertThrows(SaveHeldException::class.java) { runBlocking { store.push(working) } }

        assertEquals(Held.Changed, error.reason)
        assertEquals(1, pageCount(lease))
    }

    @Test
    fun aProviderWithoutDatesSavesAnUnchangedFile() = runBlocking {
        outside.noDate = true
        val lease = makePdf("Lease", 1)
        val working = open(lease)

        PdfEngine.addBlankPage(working, 0)
        store.push(working)
        PdfEngine.addBlankPage(working, 0)
        store.push(working)

        assertEquals(3, pageCount(lease))
    }

    @Test
    fun sameContentsWithANewDateIsNotAChange() = runBlocking {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        lease.setLastModified(lease.lastModified() + 5_000)

        PdfEngine.addBlankPage(working, 0)
        store.push(working)

        assertArrayEquals(working.readBytes(), lease.readBytes())
        assertEquals(1, outside.writes)
    }

    @Test
    fun aFileThatCannotBeReachedIsNotWrittenAndTheChangeIsKept() = runBlocking {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        lease.delete()

        PdfEngine.addBlankPage(working, 0)
        val error = assertThrows(SaveHeldException::class.java) { runBlocking { store.push(working) } }

        assertEquals(Held.Unreachable, error.reason)
        assertFalse(lease.exists())
        assertEquals(2, pageCount(working))
    }

    @Test
    fun replaceWritesOverTheOtherVersionAndTakesANewBaseline() = runBlocking {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        changeElsewhere(lease)
        PdfEngine.addBlankPage(working, 0)
        assertThrows(SaveHeldException::class.java) { runBlocking { store.push(working) } }
        store.hold(working)

        store.push(working, replace = true)
        assertArrayEquals(working.readBytes(), lease.readBytes())
        assertFalse(store.isHeld(working))

        // The next ordinary save goes through: the replaced file is the new baseline.
        PdfEngine.addBlankPage(working, 0)
        store.push(working)
        assertEquals(3, pageCount(lease))
    }

    @Test
    fun reloadTakesTheChangedFileAndDropsTheEdits() = runBlocking {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        changeElsewhere(lease, pages = 4)
        PdfEngine.addBlankPage(working, 0)
        assertThrows(SaveHeldException::class.java) { runBlocking { store.push(working) } }
        store.hold(working)

        assertTrue(store.reload(working))

        assertArrayEquals(lease.readBytes(), working.readBytes())
        assertFalse(store.isHeld(working))
        PdfEngine.addBlankPage(working, 0)
        store.push(working)
        assertEquals(5, pageCount(lease))
    }

    @Test
    fun heldEditsSurviveARestartAndAreNotReplacedByTheOtherVersion() = runBlocking {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        changeElsewhere(lease)
        PdfEngine.addBlankPage(working, 0)
        assertThrows(SaveHeldException::class.java) { runBlocking { store.push(working) } }
        store.hold(working)

        val restarted = DocumentStore(context, outside, root)
        restarted.start()
        assertTrue(restarted.sync(working))

        assertEquals(2, pageCount(working))
        assertEquals(3, pageCount(lease))
        assertTrue(restarted.isHeld(working))
        assertEquals(Held.Changed, restarted.check(working))
    }

    @Test
    fun saveACopyOfHeldEditsLeavesTheOriginalAlone() = runBlocking {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        changeElsewhere(lease)
        val theirs = lease.readBytes()
        PdfEngine.addBlankPage(working, 0)
        assertThrows(SaveHeldException::class.java) { runBlocking { store.push(working) } }
        store.hold(working)

        val copy = store.saveCopy(working)
        store.letGo(working)

        assertEquals(2, pageCount(copy))
        assertArrayEquals(theirs, lease.readBytes())
        // The listed original now shows the real file again, and nothing is held.
        assertArrayEquals(theirs, working.readBytes())
        assertFalse(store.isHeld(working))
    }

    @Test
    fun linksSavedByAnOlderVersionGetABaselineFromTheWorkingCopy() = runBlocking {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        // opened.json as 1.1.2 wrote it: no hashes.
        val links = File(root, "opened.json")
        val old = org.json.JSONArray(links.readText())
        (0 until old.length()).forEach { index -> listOf("hash", "before", "after", "held", "stale").forEach { old.getJSONObject(index).remove(it) } }
        links.writeText(old.toString())

        val restarted = DocumentStore(context, outside, root)
        restarted.start()
        PdfEngine.addBlankPage(working, 0)
        restarted.push(working)
        assertEquals(2, pageCount(lease))

        changeElsewhere(lease)
        PdfEngine.addBlankPage(working, 0)
        assertThrows(SaveHeldException::class.java) { runBlocking { restarted.push(working) } }
        Unit
    }

    // Section 2: a save that was interrupted ---------------------------------------------------

    @Test
    fun anInterruptedSaveThatFinishedIsNotWrittenAgain() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            PdfEngine.addBlankPage(working, 0)
            outside.failAfterWrite = true
            assertThrows(IOException::class.java) { runBlocking { store.push(working) } }
            outside.failAfterWrite = false
            val written = outside.writes

            val restarted = DocumentStore(context, outside, root)
            restarted.start()

            assertEquals(written, outside.writes)
            assertEquals(2, pageCount(lease))
            assertArrayEquals(lease.readBytes(), working.readBytes())
            assertFalse(restarted.isHeld(working))
            // And the next save is an ordinary one.
            PdfEngine.addBlankPage(working, 0)
            restarted.push(working)
            assertEquals(3, pageCount(lease))
        }
    }

    @Test
    fun anInterruptedSaveThatNeverReachedTheFileIsTriedAgain() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            PdfEngine.addBlankPage(working, 0)
            outside.writable = false
            assertThrows(IOException::class.java) { runBlocking { store.push(working) } }
            outside.writable = true
            assertEquals(1, pageCount(lease))

            val restarted = DocumentStore(context, outside, root)
            restarted.start()

            assertEquals(2, pageCount(lease))
            assertArrayEquals(working.readBytes(), lease.readBytes())
            assertFalse(restarted.isHeld(working))
        }
    }

    @Test
    fun aHalfWrittenFileIsFinishedFromTheWorkingCopy() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            PdfEngine.addBlankPage(working, 0)
            outside.cutShort = true
            assertThrows(IOException::class.java) { runBlocking { store.push(working) } }
            outside.cutShort = false

            val restarted = DocumentStore(context, outside, root)
            restarted.start()

            assertArrayEquals(working.readBytes(), lease.readBytes())
            assertEquals(2, pageCount(lease))
        }
    }

    @Test
    fun anInterruptedSaveOverAFileChangedElsewhereIsHeldNotWritten() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            PdfEngine.addBlankPage(working, 0)
            outside.writable = false
            assertThrows(IOException::class.java) { runBlocking { store.push(working) } }
            outside.writable = true
            changeElsewhere(lease)
            val theirs = lease.readBytes()

            val restarted = DocumentStore(context, outside, root)
            restarted.start()

            assertArrayEquals(theirs, lease.readBytes())
            assertEquals(2, pageCount(working))
            assertTrue(restarted.isHeld(working))
            assertEquals(Held.Changed, restarted.check(working))
        }
    }

    /** A save that is interrupted before it touches the real file. */
    private fun interruptedPush(working: File) {
        PdfEngine.addBlankPage(working, 0)
        outside.writable = false
        assertThrows(IOException::class.java) { runBlocking { store.push(working) } }
        outside.writable = true
    }

    @Test
    fun aValidPdfFromElsewhereWithoutAnEndMarkerIsNotTakenForOurHalfWrittenFile() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            interruptedPush(working)
            // Another app's valid PDF, followed by more than a kilobyte of trailing bytes after %%EOF.
            lease.writeBytes(pdf("Elsewhere", 3) + ByteArray(4096) { ' '.code.toByte() })
            val theirs = lease.readBytes()

            val restarted = DocumentStore(context, outside, root)
            restarted.start()

            assertArrayEquals(theirs, lease.readBytes())
            assertTrue(restarted.isHeld(working))
            assertEquals(2, pageCount(working))
        }
    }

    @Test
    fun aFailedReadOfTheRealFileIsOutOfReachNotHalfWritten() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            interruptedPush(working)
            changeElsewhere(lease)
            val theirs = lease.readBytes()
            outside.failReads = true

            val restarted = DocumentStore(context, outside, root)
            restarted.start()
            assertArrayEquals(theirs, lease.readBytes())
            PdfEngine.addBlankPage(working, 0)
            val error = assertThrows(SaveHeldException::class.java) { runBlocking { restarted.push(working) } }
            assertEquals(Held.Unreachable, error.reason)
            assertArrayEquals(theirs, lease.readBytes())

            // Once it can be read, it is seen for what it is: changed elsewhere.
            outside.failReads = false
            assertEquals(Held.Changed, DocumentStore(context, outside, root).check(working))
        }
    }

    @Test
    fun anEmptiedRealFileAfterAnInterruptedSaveIsWrittenAgain() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            interruptedPush(working)
            lease.writeBytes(ByteArray(0))

            val restarted = DocumentStore(context, outside, root)
            restarted.start()

            assertArrayEquals(working.readBytes(), lease.readBytes())
            assertFalse(restarted.isHeld(working))
        }
    }

    @Test
    fun aHalfWrittenFileIsFinishedEvenAfterTheReaderWentBackToItsSnapshot() {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        reader(working) { state ->
            outside.cutShort = true
            val version = state.version
            state.edit { PdfEngine.addBlankPage(it, 0) }
            state.settled(version)
            outside.cutShort = false
            // The reader went back to the document as it was; the real file holds half of the new one.
            assertEquals(1, pageCount(working))
        }
        val restarted = DocumentStore(context, outside, root)
        runBlocking { restarted.start() }
        assertArrayEquals(working.readBytes(), lease.readBytes())
        assertFalse(runBlocking { restarted.isHeld(working) })
    }

    @Test
    fun anOldInterruptedSaveWithoutHashesDoesNotLookLikeAConflict() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            // opened.json as 1.1.2 wrote it in the middle of a save: pushing, and no hashes.
            val links = File(root, "opened.json")
            val old = org.json.JSONArray(links.readText())
            (0 until old.length()).forEach { index ->
                val entry = old.getJSONObject(index)
                listOf("hash", "before", "after", "held", "stale").forEach { entry.remove(it) }
                entry.put("pushing", true)
            }
            links.writeText(old.toString())

            val restarted = DocumentStore(context, outside, root)
            PdfEngine.addBlankPage(working, 0)
            outside.writable = false
            assertThrows(IOException::class.java) { runBlocking { restarted.push(working) } }
            outside.writable = true

            val again = DocumentStore(context, outside, root)
            again.start()
            assertFalse(again.isHeld(working))
            assertArrayEquals(working.readBytes(), lease.readBytes())
        }
    }

    // Links whose file went away -----------------------------------------------------------------

    @Test
    fun heldEditsAreKeptWhenAccessToTheFileIsTakenAway() = runBlocking {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        changeElsewhere(lease)
        PdfEngine.addBlankPage(working, 0)
        assertThrows(SaveHeldException::class.java) { runBlocking { store.push(working) } }
        store.hold(working)

        outside.kept.clear()
        store.refresh()

        val item = store.items.single()
        assertTrue(item.unsaved)
        assertTrue(working.exists())
        assertEquals(2, pageCount(working))
        assertEquals(Held.Unreachable, store.check(working))
        // Save a Copy still works.
        assertEquals(2, pageCount(store.saveCopy(working)))
    }

    @Test
    fun anUnfinishedSaveIsKeptWhenAccessToTheFileIsTakenAway() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            interruptedPush(working)

            outside.kept.clear()
            store.refresh()

            assertTrue(store.items.single().unsaved)
            assertTrue(store.isHeld(working))
            assertEquals(2, pageCount(working))
        }
    }

    @Test
    fun aSaveInterruptedInThisSessionDoesNotLookLikeAChangeElsewhere() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            PdfEngine.addBlankPage(working, 0)
            outside.cutShort = true
            assertThrows(IOException::class.java) { runBlocking { store.push(working) } }
            outside.cutShort = false

            store.push(working)

            assertArrayEquals(working.readBytes(), lease.readBytes())
        }
    }

    // The reader ---------------------------------------------------------------------------------

    private fun ReaderState.settled(after: Int) {
        val deadline = System.currentTimeMillis() + 15_000
        while ((version <= after || busy) && System.currentTimeMillis() < deadline) Thread.sleep(20)
        assertTrue("the reader did not finish", version > after && !busy)
    }

    private fun ReaderState.idle() {
        val deadline = System.currentTimeMillis() + 15_000
        Thread.sleep(50)
        while (busy && System.currentTimeMillis() < deadline) Thread.sleep(20)
    }

    private fun reader(working: File, block: (ReaderState) -> Unit) {
        val scope = CoroutineScope(Dispatchers.Default)
        val state = ReaderState(context.applicationContext, working, scope, store)
        try {
            state.open()
            state.settled(0)
            block(state)
        } finally {
            state.close()
            scope.cancel()
        }
    }

    @Test
    fun theReaderKeepsEditsAndStopsSavingWhenTheFileChangedElsewhere() {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        reader(working) { state ->
            changeElsewhere(lease)
            val theirs = lease.readBytes()
            var version = state.version
            state.edit { PdfEngine.addBlankPage(it, 0) }
            state.settled(version)

            assertEquals(Held.Changed, state.held)
            assertTrue(state.askHeld)
            assertEquals(2, pageCount(working))
            assertArrayEquals(theirs, lease.readBytes())
            assertTrue(runBlocking { store.isHeld(working) })

            // Autosave stays paused: a further edit is kept and not written.
            val writes = outside.writes
            version = state.version
            state.edit { PdfEngine.addBlankPage(it, 0) }
            state.settled(version)
            assertEquals(3, pageCount(working))
            assertEquals(writes, outside.writes)
            assertTrue(state.canUndo)
        }
    }

    @Test
    fun replaceFromTheReaderWritesAndResumesSaving() {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        reader(working) { state ->
            changeElsewhere(lease)
            val version = state.version
            state.edit { PdfEngine.addBlankPage(it, 0) }
            state.settled(version)

            state.replaceHeld()
            state.idle()

            assertNull(state.held)
            assertArrayEquals(working.readBytes(), lease.readBytes())
            val again = state.version
            state.edit { PdfEngine.addBlankPage(it, 0) }
            state.settled(again)
            assertEquals(3, pageCount(lease))
        }
    }

    @Test
    fun reloadFromTheReaderShowsTheChangedFileAndClearsUndoAndRedo() {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        reader(working) { state ->
            var version = state.version
            state.edit { PdfEngine.addBlankPage(it, 0) }
            state.settled(version)
            version = state.version
            state.undo()
            state.settled(version)
            changeElsewhere(lease, pages = 4)
            version = state.version
            state.edit { PdfEngine.addBlankPage(it, 0) }
            state.settled(version)
            assertEquals(Held.Changed, state.held)

            version = state.version
            state.reloadHeld()
            state.settled(version)

            assertNull(state.held)
            assertEquals(4, state.pageCount)
            assertArrayEquals(lease.readBytes(), working.readBytes())
            assertFalse(state.canUndo)
            assertFalse(state.canRedo)
        }
    }

    @Test
    fun openingAHeldDocumentAsksAgain() {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        changeElsewhere(lease)
        PdfEngine.addBlankPage(working, 0)
        assertThrows(SaveHeldException::class.java) { runBlocking { store.push(working) } }
        runBlocking { store.hold(working) }

        reader(working) { state ->
            assertEquals(Held.Changed, state.held)
            assertTrue(state.askHeld)
            assertEquals(2, state.pageCount)
        }
    }

    @Test
    fun aHeldDocumentWhoseFileIsBackUnchangedIsSavedWhenOpened() {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        val hidden = File(folder, "hidden.pdf")
        lease.renameTo(hidden)
        PdfEngine.addBlankPage(working, 0)
        assertThrows(SaveHeldException::class.java) { runBlocking { store.push(working) } }
        runBlocking { store.hold(working) }
        hidden.renameTo(lease)

        reader(working) { state ->
            state.idle()
            assertNull(state.held)
            assertEquals(2, pageCount(lease))
        }
    }

    @Test
    fun anEditWhoseSaveFailsAfterClosingIsKeptAndSavedNextTime() {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        outside.writable = false
        reader(working) { state -> state.edit { PdfEngine.addBlankPage(it, 0) } }

        // Closed at once, as with Back right after a change: the list says so, and the change is still there.
        val deadline = System.currentTimeMillis() + 15_000
        while (!store.items.single().unsaved && System.currentTimeMillis() < deadline) Thread.sleep(20)
        assertTrue("the list doesn't say that it is not saved", store.items.single().unsaved)
        assertEquals(2, pageCount(working))
        assertEquals(1, pageCount(lease))

        outside.writable = true
        reader(working) { state ->
            state.idle()
            assertNull(state.held)
            assertEquals(2, state.pageCount)
        }
        assertEquals(2, pageCount(lease))
    }

    // Tools that read a file opened in place ------------------------------------------------------

    @Test
    fun mergeUsesTheFilesAsTheyAreNow() = runBlocking {
        val lease = makePdf("Lease", 1)
        open(lease)
        open(makePdf("Annex", 1))
        changeElsewhere(lease, pages = 3)

        val merged = store.merge(store.items, "Both", deleteOriginals = false, unreached = store.fetch(store.items))

        assertEquals(4, pageCount(merged))
        assertNull(store.takeNotice(merged))
    }

    @Test
    fun mergeSaysWhenAFileCouldNotBeReached() = runBlocking {
        val lease = makePdf("Lease", 1)
        open(lease)
        open(makePdf("Annex", 1))
        lease.delete()

        val merged = store.merge(store.items, "Both", deleteOriginals = false, unreached = store.fetch(store.items))

        assertEquals(2, pageCount(merged))
        assertEquals("“Lease” can't be reached right now. It was used as last seen.", store.takeNotice(merged))
    }

    @Test
    fun aMergeWithoutEnoughMemoryDeletesNothing() = runBlocking {
        store.import(listOf("Lease", "Annex").map { Uri.fromFile(makePdf(it, 2)) })
        val files = store.items.map { it.file }
        val library = files.first().parentFile!!
        val before = library.list()!!.toSet()
        io.pdfoundry.app.data.noMemoryForTest = true
        try {
            var error: Throwable? = null
            try {
                store.merge(store.items, "Both", deleteOriginals = true)
            } catch (e: Throwable) {
                error = e
            }
            assertEquals("There isn't enough memory to merge these documents. Nothing was changed.", error?.message)
        } finally {
            io.pdfoundry.app.data.noMemoryForTest = false
        }
        assertEquals("both are there, and no part of a merged one", before, library.list()!!.toSet())

        val merged = store.merge(store.items, "Both", deleteOriginals = true)
        assertEquals(4, pageCount(merged))
        assertEquals("the originals go once the merged one is there", setOf(merged.name), library.list()!!.toSet())
    }

    @Test
    fun aHeldChangeWhoseSaveWasCutShortIsFinished() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            PdfEngine.addBlankPage(working, 0)
            outside.cutShort = true
            assertThrows(IOException::class.java) { runBlocking { store.push(working) } }
            store.hold(working)
            outside.cutShort = false

            val restarted = DocumentStore(context, outside, root)
            restarted.start()

            assertArrayEquals("the real file is still cut off", working.readBytes(), lease.readBytes())
            assertEquals(2, pageCount(lease))
            assertFalse(restarted.isHeld(working))
            assertFalse("the list still says that it is not saved", restarted.items.single { it.inPlace }.unsaved)
        }
    }

    @Test
    fun aSaveCutShortAgainAtTheNextStartIsStillKnownAsOurs() {
        runBlocking {
            val lease = makePdf("Lease", 1)
            val working = open(lease)
            PdfEngine.addBlankPage(working, 0)
            outside.cutShort = true
            assertThrows(IOException::class.java) { runBlocking { store.push(working) } }
            store.hold(working)
            // Edited further while it could not be saved, then the app is started again and the disk is still full.
            PdfEngine.addBlankPage(working, 0)
            val again = DocumentStore(context, outside, root)
            again.start()
            assertNull("taken for another app's version", again.check(working))

            outside.cutShort = false
            val last = DocumentStore(context, outside, root)
            last.start()
            assertArrayEquals(working.readBytes(), lease.readBytes())
            assertEquals(3, pageCount(lease))
        }
    }

    @Test
    fun runningOutOfMemoryStopsNeitherTheReaderNorTheList() {
        val lease = makePdf("Lease", 1)
        val working = open(lease)
        try {
            reader(working) { state ->
                io.pdfoundry.app.data.noMemoryForTest = true
                val version = state.version
                state.edit { PdfEngine.addBlankPage(it, 0) }
                state.settled(version)
                assertTrue(state.unreadable)
                assertEquals("There isn't enough memory to show this document.", state.message)

                runBlocking { store.refresh() }
                assertEquals("Lease", store.items.single().name)
            }
        } finally {
            io.pdfoundry.app.data.noMemoryForTest = false
        }
        // The change was saved all the same.
        assertEquals(2, pageCount(lease))
    }
}
