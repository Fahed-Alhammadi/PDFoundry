package io.pdfoundry.app

import android.accessibilityservice.AccessibilityServiceInfo
import android.app.UiAutomation
import android.graphics.Bitmap
import android.graphics.PointF
import android.graphics.Rect
import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.view.InputDevice
import android.view.MotionEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import androidx.activity.compose.setContent
import androidx.compose.runtime.Composable
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import io.pdfoundry.app.data.Appearance
import io.pdfoundry.app.ui.PDFoundryTheme
import org.junit.Assert.assertTrue
import java.io.Closeable

/** Shows a part of the app (or all of it) in its real window, touches it with real touch events and reads it as TalkBack does. */
class Screen(content: (@Composable () -> Unit)? = null) : Closeable {
    private val automation: UiAutomation = InstrumentationRegistry.getInstrumentation().uiAutomation
    private val scenario = ActivityScenario.launch(MainActivity::class.java)

    init {
        // As with a finger: after a key press, Android would give the first text field the focus.
        InstrumentationRegistry.getInstrumentation().setInTouchMode(true)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) automation.serviceInfo = automation.serviceInfo.apply { flags = flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS }
        closeEmulatorMessage()
        if (content != null) scenario.onActivity { it.setContent { PDFoundryTheme(Appearance.Light, content) } }
        settle()
    }

    fun settle() {
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
        SystemClock.sleep(400)
        // A slow emulator needs longer to draw: until nothing has changed for a moment. A turning wheel never rests.
        runCatching { automation.waitForIdle(300, 5_000) }
    }

    /** Everything on screen now. Android keeps a copy of what it read before, and on a slow emulator that copy can stay out of date. */
    private fun nodes(): List<AccessibilityNodeInfo> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) automation.clearCache()
        // Before Android 10 the active window is unknown for good once a dialog has closed: the topmost one with anything in it then.
        val root = automation.rootInActiveWindow
            ?: if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) automation.windows.filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }.maxByOrNull { it.layer }?.root else null
        return nodes(root)
    }

    private fun nodes(node: AccessibilityNodeInfo?): List<AccessibilityNodeInfo> =
        if (node == null) emptyList() else listOf(node) + (0 until node.childCount).flatMap { nodes(node.getChild(it)) }

    /** A busy emulator may say that one of its own parts hangs, over the app. Those messages are closed; one about PDFoundry stays and fails the test. */
    private fun closeEmulatorMessage() {
        repeat(5) {
            val shown = nodes()
            if (shown.none { it.text?.endsWith("isn't responding") == true && !it.text.contains("PDFoundry") }) return
            shown.firstOrNull { it.text?.toString() == "Wait" }?.performAction(AccessibilityNodeInfo.ACTION_CLICK)
            SystemClock.sleep(500)
        }
    }

    /** The first element whose text or description contains [text], once it is there; null after a while. */
    fun find(text: String, wait: Long = 5000): AccessibilityNodeInfo? {
        val deadline = SystemClock.uptimeMillis() + wait
        do {
            closeEmulatorMessage()
            val shown = nodes().filter { it.isVisibleToUser }
            fun says(it: AccessibilityNodeInfo) = it.text?.contains(text) == true || it.contentDescription?.contains(text) == true
            // Android hands out what it read before: asked again, so it is how it looks now.
            (shown.firstOrNull { it.text?.toString() == text } ?: shown.firstOrNull(::says))?.takeIf { it.refresh() && says(it) }?.let { return it }
            SystemClock.sleep(100)
        } while (SystemClock.uptimeMillis() < deadline)
        // For the log of a test that fails: what was there instead.
        if (wait >= 1000) Log.i("Screen", "no “$text”, only ${nodes().mapNotNull { it.text ?: it.contentDescription }}")
        return null
    }

    /** True once nothing on screen says [text]; false when it stays. */
    fun gone(text: String): Boolean {
        repeat(50) {
            if (find(text, wait = 0) == null) return true
            SystemClock.sleep(100)
        }
        return false
    }

    /** Where it is, once it has stopped moving (the keyboard coming up, a dialog opening). */
    fun bounds(text: String): Rect {
        var last: Rect? = null
        repeat(20) {
            val now = find(text)?.let { node -> Rect().also { node.getBoundsInScreen(it) } }
            assertTrue("“$text” is not on screen, only ${nodes().mapNotNull { it.text ?: it.contentDescription }}", now != null)
            if (now == last) return now!!
            last = now
            SystemClock.sleep(150)
        }
        return last!!
    }

    /** Taps what says [text]; with [last], the last one that says exactly that: a dialog's button, after its title. */
    fun tap(text: String, last: Boolean = false) {
        if (last) assertTrue("“$text” is not on screen", find(text) != null)
        val at = if (last) nodes().last { it.isVisibleToUser && it.text?.toString() == text }.let { node -> Rect().also { node.getBoundsInScreen(it) } } else bounds(text)
        tap(at.exactCenterX(), at.exactCenterY())
    }

    fun tap(x: Float, y: Float) {
        fingers(listOf(listOf(PointF(x, y))))
        settle()
    }

    /** Taps [times] times, faster than a slow phone draws. */
    fun quickTaps(text: String, times: Int) {
        val at = bounds(text)
        repeat(times) { fingers(listOf(listOf(PointF(at.exactCenterX(), at.exactCenterY())))) }
        settle()
    }

    fun doubleTap(x: Float, y: Float) {
        repeat(2) {
            fingers(listOf(listOf(PointF(x, y))))
            SystemClock.sleep(80)
        }
        settle()
    }

    /** One finger from [from] by ([dx], [dy]), in small steps. */
    fun drag(from: PointF, dx: Float, dy: Float) {
        fingers(listOf((0..20).map { PointF(from.x + dx * it / 20, from.y + dy * it / 20) }))
        settle()
    }

    /** One finger that is held on [from] first, and then moves by ([dx], [dy]). */
    fun hold(from: PointF, dx: Float = 0f, dy: Float = 0f) {
        fingers(listOf(List(50) { from } + (0..20).map { PointF(from.x + dx * it / 20, from.y + dy * it / 20) } + List(20) { PointF(from.x + dx, from.y + dy) }))
        settle()
    }

    fun back() = shell("input keyevent 4")

    /** Two fingers around ([x], [y]), from [near] to [far] pixels away from it on each side. */
    fun pinch(x: Float, y: Float, near: Float, far: Float) {
        fun path(side: Int) = (0..20).map { PointF(x + side * (near + (far - near) * it / 20), y) }
        fingers(listOf(path(-1), path(1)))
        settle()
    }

    fun shell(command: String) {
        automation.executeShellCommand(command).use { android.os.ParcelFileDescriptor.AutoCloseInputStream(it).readBytes() }
        settle()
    }

    fun rotate(rotation: Int) {
        automation.setRotation(rotation)
        SystemClock.sleep(1500)
        settle()
    }

    /** Something about the app's window that can't be seen as text. */
    fun <T> read(what: (MainActivity) -> T): T {
        var answer: Result<T>? = null
        scenario.onActivity { activity -> answer = runCatching { what(activity) } }
        return answer!!.getOrThrow()
    }

    fun picture(): Bitmap = automation.takeScreenshot().copy(Bitmap.Config.ARGB_8888, false)

    /** The paths of one or more fingers, which come down one after the other and move together. */
    private fun fingers(paths: List<List<PointF>>) {
        val start = SystemClock.uptimeMillis()
        fun send(action: Int, count: Int, step: Int) {
            val properties = Array(count) { i -> MotionEvent.PointerProperties().apply { id = i; toolType = MotionEvent.TOOL_TYPE_FINGER } }
            val places = Array(count) { i -> MotionEvent.PointerCoords().apply { x = paths[i][step].x; y = paths[i][step].y; pressure = 1f; size = 1f } }
            val event = MotionEvent.obtain(start, SystemClock.uptimeMillis(), action, count, properties, places, 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0)
            automation.injectInputEvent(event, true)
            event.recycle()
        }
        fun pointer(action: Int, index: Int) = action or (index shl MotionEvent.ACTION_POINTER_INDEX_SHIFT)
        send(MotionEvent.ACTION_DOWN, 1, 0)
        for (i in 1 until paths.size) send(pointer(MotionEvent.ACTION_POINTER_DOWN, i), i + 1, 0)
        for (step in 1 until paths[0].size) {
            SystemClock.sleep(16)
            send(MotionEvent.ACTION_MOVE, paths.size, step)
        }
        for (i in paths.size - 1 downTo 1) send(pointer(MotionEvent.ACTION_POINTER_UP, i), i + 1, paths[0].lastIndex)
        send(MotionEvent.ACTION_UP, 1, paths[0].lastIndex)
    }

    override fun close() {
        automation.setRotation(UiAutomation.ROTATION_UNFREEZE)
        scenario.close()
    }
}
