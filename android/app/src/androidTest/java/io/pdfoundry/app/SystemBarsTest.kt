package io.pdfoundry.app

import android.app.UiAutomation
import android.content.res.Configuration
import android.graphics.PointF
import android.graphics.Rect
import android.os.Build
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission
import com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import io.pdfoundry.app.data.Appearance
import io.pdfoundry.app.data.LibrarySort
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.ui.ReaderScreen
import io.pdfoundry.app.ui.rememberWorkingSheetState
import io.pdfoundry.app.ui.workingSheetProperties
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** The app draws behind the system's bars, the camera and the keyboard: nothing to read or tap may end up under them. */
@RunWith(AndroidJUnit4::class)
class SystemBarsTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val store get() = context.app.store
    private val settings get() = context.app.settings
    private val made = mutableListOf<File>()
    private var screen: Screen? = null
    private lateinit var appearance: Appearance
    private lateinit var sort: LibrarySort

    @Before
    fun setUp() {
        PdfEngine.init(context)
        appearance = settings.appearance
        sort = settings.sort
    }

    @After
    fun tearDown() {
        settings.update(appearance)
        settings.update(sort)
        screen?.close()
        Thread.sleep(300)
        made.forEach { it.delete() }
        runBlocking { store.refresh() }
    }

    private fun document(name: String, change: (PDDocument) -> Unit = { }) = File(store.directory, "$name.pdf").also { file ->
        made += file
        PDDocument().use { document ->
            document.addPage(PDPage())
            change(document)
            document.save(file)
        }
    }

    /** Whether the icons of the status bar and the navigation bar are the dark ones, for a light app. */
    private fun Screen.darkIcons() = read { activity ->
        WindowCompat.getInsetsController(activity.window, activity.window.decorView).let { it.isAppearanceLightStatusBars to it.isAppearanceLightNavigationBars }
    }

    /** What the bars, the camera or the keyboard take at each edge, and the size of the window. */
    private fun Screen.taken(types: Int): Pair<Insets, Pair<Int, Int>> = read { activity ->
        val root = activity.window.decorView
        ViewCompat.getRootWindowInsets(root)!!.getInsets(types) to (root.width to root.height)
    }

    @Test
    fun theSystemsIconsFollowTheAppearance() {
        val dark = false to false
        val light = true to true
        settings.update(Appearance.Dark)
        val screen = Screen().also { screen = it }
        assertEquals(dark, screen.darkIcons())
        screen.rotate(UiAutomation.ROTATION_FREEZE_90)
        assertEquals("after turning the phone", dark, screen.darkIcons())

        settings.update(Appearance.Light)
        screen.settle()
        assertEquals(light, screen.darkIcons())
        try {
            // Android changes to dark by itself: only an app that follows the system does too.
            screen.shell("cmd uimode night yes")
            Thread.sleep(1000)
            assertEquals("Light on a dark phone", light, screen.darkIcons())
            settings.update(Appearance.System)
            screen.settle()
            val night = screen.read { it.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES }
            // An older Android has the command and does not obey it.
            assertTrue("the phone did not turn dark", night || Build.VERSION.SDK_INT < Build.VERSION_CODES.R)
            assertEquals(if (night) dark else light, screen.darkIcons())
        } finally {
            screen.shell("cmd uimode night no")
        }
        Thread.sleep(1000)
        assertEquals("the phone is light again", light, screen.darkIcons())
    }

    @Test
    fun theReadOnlyNoticeIsAboveTheNavigationBar() {
        val file = document("Restricted test") { it.protect(StandardProtectionPolicy("owner", "", AccessPermission().apply { setCanModify(false) })) }
        val screen = Screen { ReaderScreen(file, onBack = { }) }.also { screen = it }
        val notice = screen.bounds("Password-protected documents are read-only.")

        val (bars, window) = screen.taken(WindowInsetsCompat.Type.navigationBars())
        assertTrue("$notice lies under the bar, which takes $bars of $window", bars.bottom > 0 && notice.bottom <= window.second - bars.bottom)
    }

    @Test
    fun aPhoneHeldSidewaysHasItsButtonsBesideTheApp() {
        (1..9).forEach { document("000 Sideways $it") }
        runBlocking { store.refresh() }
        settings.update(LibrarySort.Name)
        val screen = Screen().also { screen = it }
        // Both ways round: the bar with the buttons, or the camera, is at one side and then at the other.
        for (rotation in listOf(UiAutomation.ROTATION_FREEZE_90, UiAutomation.ROTATION_FREEZE_270)) {
            screen.rotate(rotation)
            val (taken, window) = screen.taken(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            val room = taken.left..window.first - taken.right
            assertNotNull(screen.find("000 Sideways 3, "))
            val cards = (1..9).mapNotNull { screen.find("000 Sideways $it, ", wait = 0) }.map { node -> Rect().also { node.getBoundsInScreen(it) } }
            assertTrue("only $cards", cards.size > 2)
            // The cards keep their own margin of 16 dp from the edge.
            assertTrue("${cards.maxOf { it.right }} in $room", cards.maxOf { it.right } <= room.last - 8)
            screen.tap("Settings")
            assertTrue(screen.bounds("Appearance").left >= room.first + 16)
            // Settings has a row called Documents as well.
            screen.tap("Tools")
            assertTrue(screen.bounds("Create").left >= room.first + 16)
            screen.tap("Documents")
        }
    }

    @Test
    fun theLastResultCanBeScrolledAboveTheKeyboard() {
        (1..9).forEach { document("Keyboard result $it") }
        runBlocking { store.refresh() }
        settings.update(LibrarySort.Name)
        val screen = Screen().also { screen = it }
        screen.tap("Search documents")
        screen.shell("input text result")
        // An emulator has a keyboard of its own and shows only a low bar: the window is told that a high one is there.
        val keyboard = screen.read { activity ->
            val root = activity.window.decorView
            val height = root.height * 2 / 5
            val insets = WindowInsetsCompat.Builder(ViewCompat.getRootWindowInsets(root)!!)
                .setInsets(WindowInsetsCompat.Type.ime(), Insets.of(0, 0, 0, height)).setVisible(WindowInsetsCompat.Type.ime(), true).build()
            ViewCompat.dispatchApplyWindowInsets(root, insets)
            Rect(0, root.height - height, root.width, root.height)
        }
        screen.settle()
        repeat(8) { screen.drag(PointF(keyboard.exactCenterX(), keyboard.top * 0.9f), 0f, -600f) }

        val last = screen.bounds("Keyboard result 9")
        assertTrue("$last is under the keyboard at $keyboard", last.bottom <= keyboard.top)
    }

    @Test
    fun theEndOfEveryListComesClearOfTheFloatingTabs() {
        (1..9).forEach { document("Tabs $it") }
        runBlocking { store.refresh() }
        settings.update(LibrarySort.Name)
        val screen = Screen().also { screen = it }
        val (_, window) = screen.taken(WindowInsetsCompat.Type.systemBars())
        val tabs = screen.bounds("Tools").top
        fun end(last: String) {
            repeat(6) { screen.drag(PointF(window.first / 2f, window.second * 0.6f), 0f, -window.second * 0.5f) }
            val at = screen.bounds(last)
            assertTrue("“$last” at $at lies under the tabs, which start at $tabs", at.bottom <= tabs)
        }
        end("Tabs 9")
        screen.tap("Tools")
        end("Stamp text across pages.")
        // A tab is where it is drawn: over the list, a tap on it is not one on what lies below.
        screen.tap("Settings")
        screen.tap("About PDFoundry")
        end("© ")
        screen.tap("Documents", last = true)
        assertNotNull(screen.find("Sort"))
    }

    @OptIn(ExperimentalMaterial3Api::class)
    @Test
    fun aSheetStaysWhileItIsWorking() {
        var working by mutableStateOf(true)
        var closed by mutableStateOf(false)
        val screen = Screen {
            if (!closed) ModalBottomSheet(onDismissRequest = { if (!working) closed = true }, sheetState = rememberWorkingSheetState { working }, properties = workingSheetProperties(working)) {
                Column(Modifier.fillMaxWidth().height(300.dp)) {
                    Text("At work")
                    Button(onClick = { working = false }) { Text("Finish") }
                }
            }
        }.also { screen = it }
        val before = screen.bounds("At work")

        screen.tap(before.exactCenterX(), 300f)
        assertEquals("after a tap beside it", before, screen.bounds("At work"))
        screen.back()
        assertEquals("after Back", before, screen.bounds("At work"))
        screen.drag(PointF(before.exactCenterX(), before.exactCenterY()), 0f, 700f)
        assertEquals("after a swipe", before, screen.bounds("At work"))

        // Done: Back closes it.
        screen.tap("Finish")
        assertNotNull(screen.find("At work"))
        screen.back()
        assertTrue(screen.gone("At work"))
        assertTrue(closed)
    }
}
