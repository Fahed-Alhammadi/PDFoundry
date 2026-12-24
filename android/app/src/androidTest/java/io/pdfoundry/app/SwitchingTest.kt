package io.pdfoundry.app

import android.app.Activity
import android.app.ActivityManager
import android.app.Instrumentation
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.PointF
import android.graphics.Rect
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import io.pdfoundry.app.data.PdfEngine
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.withLock
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Going from PDFoundry to other apps and back, with the whole app on screen. */
@RunWith(AndroidJUnit4::class)
class SwitchingTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val store get() = context.app.store
    private val made = mutableListOf<File>()
    private val arrivals = File(context.cacheDir, "switching-test-${System.nanoTime()}")
    private var screen: Screen? = null

    @Before
    fun setUp() {
        PdfEngine.init(context)
        arrivals.mkdirs()
    }

    @After
    fun tearDown() {
        screen?.close()
        Thread.sleep(300)
        made.forEach { it.delete() }
        arrivals.deleteRecursively()
        runBlocking { store.refresh() }
    }

    private fun write(file: File) = file.also {
        made += it
        PDDocument().use { document ->
            document.addPage(PDPage(PDRectangle.LETTER))
            document.save(it)
        }
    }

    private fun document(name: String) = write(File(store.directory, "$name.pdf"))

    private fun app() = Screen().also {
        screen = it
        runBlocking { store.refresh() }
        it.settle()
    }

    /** A PDF opened from another app, which goes into Documents under the same name. */
    private fun Screen.open(name: String) {
        val file = write(File(arrivals, "$name.pdf"))
        made += File(store.directory, "$name.pdf")
        shell("am start -a android.intent.action.VIEW -t application/pdf -d ${Uri.fromFile(file)} -p ${context.packageName}")
    }

    /** What the home screen does when the app's icon is tapped. */
    private fun Screen.icon() = shell("am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -f 0x10200000 -n ${context.packageName}/io.pdfoundry.app.MainActivity")

    private val tasks get() = (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).appTasks

    /** The screens of the app that are there, in front or behind. */
    private fun screens(): Int = tasks.sumOf { it.taskInfo!!.numActivities }

    private fun front(): String? = instrumentation.uiAutomation.rootInActiveWindow?.packageName?.toString()

    private fun shares(action: (count: () -> Int) -> Unit) {
        val chooser = instrumentation.addMonitor(IntentFilter(Intent.ACTION_CHOOSER), Instrumentation.ActivityResult(Activity.RESULT_OK, null), true)
        try {
            action { chooser.hits }
        } finally {
            instrumentation.removeMonitor(chooser)
        }
    }

    @Test
    fun shareFromTheListWaitsForTheLastChange() {
        val file = document("Lease contract")
        val screen = app()
        shares { count ->
            runBlocking {
                store.saveLock(file).withLock {
                    screen.tap("More actions for Lease contract")
                    screen.tap("Share")
                    assertNotNull(screen.find("Saving your last change"))
                    assertEquals(0, count())
                }
            }
            assertTrue(screen.gone("Saving your last change"))
            assertEquals(1, count())

            // The bar for several documents, and changing one's mind.
            val card = Rect().also { screen.find("Lease contract, ")!!.getBoundsInScreen(it) }
            screen.hold(PointF(card.exactCenterX(), card.top + 60f))
            assertNotNull(screen.find("1 selected"))
            runBlocking {
                store.saveLock(file).withLock {
                    screen.tap("Share")
                    screen.tap("Cancel")
                }
            }
            screen.settle()
            assertEquals(1, count())
            screen.tap("Share")
            assertEquals(2, count())
        }
    }

    @Test
    fun theAppIconKeepsWhatIsOnTopOfTheApp() {
        document("Icon test")
        val screen = app()
        // Another app's screen in this app's task, as the document scanner is.
        screen.tap("Add a document")
        screen.tap("Open PDF")
        // On a busy computer the picker takes longer than a moment.
        val picker = (1..40).firstNotNullOfOrNull { Thread.sleep(250); front()?.takeIf { it != context.packageName } }
        assertTrue("$picker", picker != null && picker != context.packageName)

        screen.shell("input keyevent 3")
        Thread.sleep(1000)
        screen.icon()
        Thread.sleep(1500)

        assertEquals(picker, front())
        screen.back()
        assertNotNull(screen.find("Icon test"))
        assertEquals(1, screens())
    }

    @Test
    fun aFileFromAnotherAppOpensInTheScreenThatIsThere() {
        val screen = app()
        screen.open("First arrival")
        assertNotNull(screen.find("1 of 1"))
        assertNotNull(screen.find("First arrival"))
        screen.shell("input keyevent 3")
        Thread.sleep(1000)
        screen.open("Second arrival")
        assertNotNull(screen.find("Second arrival"))
        assertEquals(1, screens())
        screen.icon()
        assertNotNull(screen.find("Second arrival"))
        assertEquals(1, screens())
    }

    @Test
    fun anAppStartedByAFileHasOneScreenToo() {
        val screen = app()
        tasks.forEach { it.finishAndRemoveTask() }
        Thread.sleep(1000)
        assertEquals(0, screens())
        screen.open("Started by")
        assertNotNull(screen.find("Started by"))
        screen.shell("input keyevent 3")
        Thread.sleep(1000)
        screen.icon()
        assertNotNull(screen.find("Started by"))
        assertEquals(1, screens())
    }

    @Test
    fun comingBackFromRecentAppsDoesNotOpenTheFileAgain() {
        val screen = app()
        tasks.forEach { it.finishAndRemoveTask() }
        Thread.sleep(1000)
        screen.open("Opened once")
        assertNotNull(screen.find("Opened once"))
        // The other app takes it back, and the user leaves with Back.
        File(arrivals, "Opened once.pdf").delete()
        screen.back()
        screen.back()
        Thread.sleep(1500)
        assertTrue("still in front", front() != context.packageName)

        instrumentation.uiAutomation.adoptShellPermissionIdentity()
        try {
            tasks.first().moveToFront()
        } finally {
            instrumentation.uiAutomation.dropShellPermissionIdentity()
        }

        assertNotNull(screen.find("Opened once, "))
        assertNull(screen.find("That file couldn't be read.", wait = 1500))
    }

    @Test
    fun aFileFromAnotherAppAsksBeforeADrawingIsLost() {
        val file = document("Sketch")
        val screen = app()
        screen.tap("Sketch")
        screen.tap("Markup")
        screen.tap("Draw")
        screen.drag(PointF(400f, 1000f), 200f, 150f)

        screen.open("Arrives later")
        assertNotNull(screen.find("Leave this document?"))
        screen.tap("Stay")
        assertNull(screen.find("Arrives later", wait = 500))
        screen.tap("Done")
        assertTrue(screen.find("1 of 1") != null)
        assertEquals(1, runBlocking { store.saved(file); PdfEngine.allMarks(file) }.values.sumOf { it.size })
        assertTrue(File(store.directory, "Arrives later.pdf").exists())

        // Nothing to lose any more: it opens at once.
        screen.open("Arrives last")
        assertNotNull(screen.find("Arrives last"))
        assertNull(screen.find("Leave this document?", wait = 500))
    }

    @Test
    fun aFileFromAnotherAppAsksBeforeRedactionBoxesAreLost() {
        document("Boxes test")
        val screen = app()
        screen.tap("Boxes test")
        screen.tap("Markup")
        screen.tap("Redact")
        screen.drag(PointF(400f, 1000f), 200f, 150f)
        assertNotNull(screen.find("Apply (1)"))

        screen.open("Arrives now")
        screen.tap("Leave")
        assertNotNull(screen.find("Arrives now"))
        assertTrue(screen.gone("Apply (1)"))
    }
}
