package io.pdfoundry.app.ui

import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.foundation.layout.heightIn
import android.content.Context
import android.graphics.Bitmap
import android.graphics.RectF
import android.util.Size
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.Draw
import androidx.compose.material.icons.filled.BrandingWatermark
import androidx.compose.material.icons.filled.FormatListNumbered
import androidx.compose.material.icons.automirrored.filled.ManageSearch
import androidx.compose.material.icons.filled.FileCopy
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.LockOpen
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Print
import androidx.compose.material.icons.filled.Restore
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.TextFields
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material.icons.outlined.BorderColor
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.BottomAppBar
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.app
import io.pdfoundry.app.data.DocumentStore
import io.pdfoundry.app.data.Held
import io.pdfoundry.app.data.SaveHeldException
import io.pdfoundry.app.data.FieldKind
import io.pdfoundry.app.data.FormField
import io.pdfoundry.app.data.InkStroke
import io.pdfoundry.app.data.MarkInfo
import io.pdfoundry.app.data.MarkKind
import io.pdfoundry.app.data.PagePoint
import io.pdfoundry.app.data.Redaction
import io.pdfoundry.app.data.PageNumberStyle
import io.pdfoundry.app.data.WatermarkStyle
import io.pdfoundry.app.data.ShapeKind
import io.pdfoundry.app.data.bitmap
import io.pdfoundry.app.data.todayText
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfException
import io.pdfoundry.app.data.UnlockResult
import io.pdfoundry.app.data.PdfSource
import io.pdfoundry.app.data.SearchHit
import io.pdfoundry.app.data.sameContents
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.withContext
import java.io.File

/** What the page editor is doing. */
sealed interface EditMode {
    data class Ink(val highlighter: Boolean) : EditMode
    /**
     * An image (signature, initials, typed text, a date or a mark) being positioned before it is placed.
     * [width] is how wide it starts, as a fraction of the page.
     */
    data class Place(val image: Bitmap, val label: String, val width: Float = 0.45f) : EditMode
    /** Words are being selected for a highlight, underline or strikethrough. */
    data class TextMark(val mark: io.pdfoundry.app.data.TextMark, val argb: Int) : EditMode
    /** Shapes are dragged out one after another until Done. */
    data class Shape(val kind: ShapeKind, val argb: Int) : EditMode
    /** A tap places a comment, then its text is typed. */
    data object Comment : EditMode
    /** Boxes are marked for redaction, on any page, until they are applied or discarded. */
    data object Redact : EditMode
}

/** "No text was found on these pages." */
const val OcrNothingFound = "No text was found on these pages."

/** A tool a document is opened with from the Tools tab: its sheet (or Redact) comes up on top. */
enum class ReaderStart { None, PageNumbers, Watermark, MakeSearchable, Redact }

/** A selected mark and the page it is on. */
data class Selection(val page: Int, val mark: MarkInfo)

/** Which set of tools the reader's bottom bar shows. The reader always opens in [None], the reading bar. */
enum class ToolMode { None, Markup, FillSign }

/**
 * State and editing actions for one open document.
 *
 * A password-protected file that was unlocked with full access (see [UnlockResult.Full]) is changed
 * through an unprotected copy in the app's private cache ([unlockedCopy]); after every change the copy
 * is written back to [file] protected with the same password, so the file is never saved without it.
 * The password is held in memory only, for as long as the document is open.
 */
class ReaderState(
    private val context: Context,
    val file: File,
    private val scope: CoroutineScope,
    private val store: DocumentStore = context.app.store,
    /** Where saves run: outlives the screen, so a change asked for just before closing is still saved. */
    private val work: CoroutineScope = context.app.scope
) {
    var source by mutableStateOf<PdfSource?>(null)
        private set
    /** Bumped after every change so pages re-render. */
    var version by mutableIntStateOf(0)
        private set
    var locked by mutableStateOf(false)
        private set
    var unreadable by mutableStateOf(false)
        private set
    var busy by mutableStateOf(false)
        private set
    var canUndo by mutableStateOf(false)
        private set
    var canRedo by mutableStateOf(false)
        private set
    /**
     * Set when changes could not be written to the file opened in place (changed elsewhere, or out of
     * reach): they are kept in the working copy, autosave is paused, and the user is asked what to do.
     */
    var held by mutableStateOf<Held?>(null)
        private set
    /** True while the question about [held] changes should be on screen. */
    var askHeld by mutableStateOf(false)
    var message by mutableStateOf<String?>(null)

    /**
     * True when the document can't be changed: a password that only opens it for reading, a file with
     * restrictions set by its author, or a file that can't be reached.
     */
    var readOnly by mutableStateOf(false)
        private set
    /** Why the document is read-only, in words. */
    var notice by mutableStateOf("Password-protected documents are read-only.")
        private set
    /** True while the file differs from how it was when it was opened. */
    var canRevert by mutableStateOf(false)
        private set
    /** True while the document has a password that every save applies (it was unlocked, or protected here). */
    var hasPassword by mutableStateOf(false)
        private set
    /** The document's form fields, one per widget. Read again after every change. */
    var fields by mutableStateOf<List<FormField>>(emptyList())
        private set

    /** The document's outline (table of contents); empty when it has none. */
    var outline by mutableStateOf<List<io.pdfoundry.app.data.OutlineEntry>>(emptyList())
        private set

    /** The version [outline] was read at; -1 when it must be read when the document is next shown. */
    private var outlineVersion = -1

    private suspend fun readOutline() {
        outline = withContext(Dispatchers.IO) { runCatching { PdfEngine.outline(viewFile) }.getOrDefault(emptyList()) }
        outlineVersion = version
    }

    /** The outline with page numbers that match the document now (pages may have moved since it was read). */
    suspend fun freshOutline(): List<io.pdfoundry.app.data.OutlineEntry> {
        if (outlineVersion != version) readOutline()
        return outline
    }

    /** The marks (annotations) on each page, by page index. Read again after every change. */
    var marks by mutableStateOf<Map<Int, List<MarkInfo>>>(emptyMap())
        private set
    /** The mark the user tapped, shown with handles; null when none is. */
    var selected by mutableStateOf<Selection?>(null)
        private set

    /** The bar's mode. Using a tool and finishing or cancelling it returns to this mode, not to reading. */
    var toolMode by mutableStateOf(ToolMode.None)
    /** The tool in use on [editPage], if any. */
    var editMode by mutableStateOf<EditMode?>(null)
        private set
    var editPage by mutableIntStateOf(0)
        private set

    // In memory only: never written to disk, preferences, logs or file names.
    private var password: String? = null
        set(value) {
            field = value
            hasPassword = value != null
        }
    /** The password the file had when it was opened, for Revert to Original. */
    private var originalPassword: String? = null

    /** The unprotected copy of a protected file, in the app's private cache. Deleted when the document closes. */
    val unlockedCopy = File(DocumentStore.unlockedDirectory(context), "${java.util.UUID.randomUUID()}.pdf")
    /** True while pages are shown from [unlockedCopy]. */
    private var showsUnlocked = false
    /** The file pages are shown and read from. */
    val viewFile: File get() = if (showsUnlocked) unlockedCopy else file
    /** The file changes are made to: [file] itself, or its unlocked copy while it has a password. */
    private val content: File get() = if (password != null) unlockedCopy else file

    private val undoFolder = File(context.cacheDir, "undo/${file.path.hashCode()}").apply { deleteRecursively(); mkdirs() }
    private val undoStack = ArrayDeque<File>()
    /** Filled by Undo, emptied by any new change. */
    private val redoStack = ArrayDeque<File>()
    /** The file exactly as it was when opened, kept until it is closed, for Revert to Original. */
    private val original = File(undoFolder, "original")

    val pageCount: Int get() = source?.pageCount ?: 0
    val sizes: List<Size> get() = source?.sizes ?: emptyList()

    fun open() {
        scope.launch {
            // Changes kept in the app from an earlier time: save them now if the real file is as it was, or ask.
            if (store.isHeld(file)) {
                when (val reason = store.check(file)) {
                    null -> try {
                        store.push(file)
                    } catch (e: SaveHeldException) {
                        holdBack(e.reason)
                    } catch (e: Exception) {
                        message = e.message
                        holdBack(Held.Unreachable)
                    }
                    else -> holdBack(reason)
                }
            } else if (!store.sync(file)) {
                // A file opened where it lives may have been changed by another app: show it as it is now.
                readOnly = true
                notice = "This file can't be reached right now. It may have been moved or deleted. It is shown as last seen."
            }
            withContext(Dispatchers.IO) { runCatching { file.copyTo(original, overwrite = true) } }
            // Restrictions set by its author (it opens without a password): read-only before the pages show,
            // so the editing bar never appears for it.
            if (withContext(Dispatchers.IO) { runCatching { PdfEngine.isRestrictedOnly(file) }.getOrDefault(false) }) {
                if (!readOnly) notice = "Password-protected documents are read-only."
                readOnly = true
            }
            reopen()
            // Opens without a password but carries restrictions set by its author: changes would remove them.
            if (!locked && source != null && withContext(Dispatchers.IO) { runCatching { PdfEngine.isProtected(file) }.getOrDefault(false) }) {
                if (!readOnly) notice = "Password-protected documents are read-only."
                readOnly = true
            }
        }
    }

    /** Set by [close]: nothing is opened for display after that. */
    @Volatile private var closed = false

    private suspend fun reopen() {
        if (closed) return
        val old = source
        val opened = withContext(Dispatchers.IO) {
            try {
                PdfSource(viewFile)
            } catch (e: SecurityException) {
                locked = true
                null
            } catch (e: Exception) {
                unreadable = true
                null
            }
        }
        fields = if (opened == null) emptyList() else withContext(Dispatchers.IO) { runCatching { PdfEngine.fields(viewFile) }.getOrDefault(emptyList()) }
        marks = if (opened == null) emptyMap() else withContext(Dispatchers.IO) { runCatching { PdfEngine.allMarks(viewFile) }.getOrDefault(emptyMap()) }
        // A selected mark follows its new place (after Undo, say); one that is gone is no longer selected.
        selected = selected?.let { old -> marks[old.page]?.firstOrNull { it.id == old.mark.id }?.let { Selection(old.page, it) } }
        source = opened
        version++
        // The outline is read when the document is opened (or reloaded, or unlocked), not after every change;
        // Contents reads it again if the document changed since (see [freshOutline]).
        if (opened != null && outlineVersion < 0) readOutline()
        withContext(Dispatchers.IO) { old?.close() }
    }

    fun unlock(password: String, onWrong: () -> Unit) {
        scope.launch {
            busy = true
            val result = withContext(Dispatchers.IO) {
                unlockedCopy.parentFile?.mkdirs()
                runCatching { PdfEngine.unlock(file, password, unlockedCopy) }.getOrDefault(UnlockResult.Wrong)
            }
            busy = false
            when (result) {
                UnlockResult.Full -> {
                    this@ReaderState.password = password
                    if (originalPassword == null) originalPassword = password
                    showsUnlocked = true
                    locked = false
                    // Opened with its owner password while another one opens it: saves use the one entered.
                    if (!readOnly && !withContext(Dispatchers.IO) { PdfEngine.opensWith(file, password) }) {
                        message = "Saving will set this document's password to the one you entered."
                    }
                    reopen()
                }
                UnlockResult.Limited -> {
                    // Opens it for reading only: a separate owner password the user did not give.
                    showsUnlocked = true
                    locked = false
                    if (!readOnly) notice = "Password-protected documents are read-only."
                    readOnly = true
                    reopen()
                }
                UnlockResult.Wrong -> onWrong()
            }
        }
    }

    /**
     * Writes what the document now holds to [file], protected with its password if it has one, and back
     * to where the file lives. If any of that fails, [file] keeps the bytes it had.
     */
    private suspend fun save() {
        val password = password
        if (password == null) {
            push()
            return
        }
        val before = File(undoFolder, "before-save")
        file.copyTo(before, overwrite = true)
        try {
            PdfEngine.protect(unlockedCopy, password, file)
            push()
        } catch (e: Exception) {
            file.replaceWith(before)
            throw e
        } finally {
            before.delete()
        }
    }

    /**
     * Writes [file] back to where it lives, unless changes are being held. A real file changed elsewhere
     * (or out of reach) is not written: the change stays in [file] and the user is asked.
     */
    private suspend fun push() {
        if (held != null) return
        try {
            store.push(file)
        } catch (e: SaveHeldException) {
            holdBack(e.reason)
        }
    }

    private suspend fun holdBack(reason: Held) {
        store.hold(file)
        held = reason
        askHeld = true
    }

    /** Replace: writes the document over the version made elsewhere, and saving resumes. */
    fun replaceHeld() {
        askHeld = false
        queue {
            try {
                store.push(file, replace = true)
                held = null
            } catch (e: Exception) {
                message = e.message ?: "The change could not be saved."
            }
        }
    }

    /** Reload: drops the kept changes and shows the real file as it is now. Undo and Redo start empty. */
    fun reloadHeld() {
        askHeld = false
        forgetRedactions()
        queue {
            if (!store.reload(file)) {
                message = DocumentStore.heldMessage(file.nameWithoutExtension, Held.Unreachable)
                return@queue
            }
            held = null
            withContext(Dispatchers.IO) {
                clear(undoStack)
                clear(redoStack)
                runCatching { file.copyTo(original, overwrite = true) }
                val password = password
                if (password != null && PdfEngine.unlock(file, password, unlockedCopy) != UnlockResult.Full) {
                    // The other version has another password (or none): it is opened afresh.
                    this@ReaderState.password = null
                    showsUnlocked = false
                    unlockedCopy.delete()
                }
            }
            canUndo = false
            canRedo = false
            outlineVersion = -1
            settle()
        }
    }

    /**
     * Save a Copy: the document with its kept changes becomes a new file in the library ([onSaved] gets
     * it, to continue there); the real file is not touched, and its list entry shows it as it is again.
     */
    fun saveHeldCopy(onSaved: (File) -> Unit) {
        askHeld = false
        queue {
            try {
                val copy = store.saveCopy(file)
                store.letGo(file)
                held = null
                withContext(Dispatchers.Main) { onSaved(copy) }
            } catch (e: Exception) {
                message = "The copy could not be saved."
            }
        }
    }

    /** From the notice: saves now if the real file is back as it was, otherwise asks again. */
    fun recheckHeld() {
        val reason = held ?: return
        queue {
            when (val now = store.check(file)) {
                null -> try {
                    store.push(file)
                    held = null
                    message = "Saved."
                } catch (e: SaveHeldException) {
                    holdBack(e.reason)
                } catch (e: Exception) {
                    message = e.message ?: "The change could not be saved."
                    askHeld = true
                }
                else -> {
                    if (now != reason) held = now
                    askHeld = true
                }
            }
        }
    }

    private fun clear(stack: ArrayDeque<File>) {
        stack.forEach { it.delete() }
        stack.clear()
    }

    /**
     * Runs one change to the document and saves it at once; a file opened where it lives is written back
     * there. A copy is kept first so the change can be undone.
     */
    fun edit(onFailure: () -> Unit = {}, change: (File) -> Unit) {
        if (readOnly) return
        forgetRedactions()
        queue {
            try {
                withContext(Dispatchers.IO) {
                    val target = content
                    val snapshot = File(undoFolder, "${System.nanoTime()}.pdf")
                    target.copyTo(snapshot, overwrite = true)
                    try {
                        change(target)
                        save()
                    } catch (e: Throwable) {
                        // Nothing was saved (including running out of memory): go back to the document as it was.
                        target.replaceWith(snapshot)
                        snapshot.delete()
                        throw e
                    }
                    undoStack.addLast(snapshot)
                    while (undoStack.size > 10) undoStack.removeFirst().delete()
                    clear(redoStack)
                }
                canUndo = true
                canRedo = false
                settle()
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Throwable) {
                message = if (e is OutOfMemoryError) "There isn't enough memory for this change. Nothing was changed." else e.message ?: "The change could not be saved."
                onFailure()
                reopen()
            }
        }
    }

    // Changes are saved one after another, in the order they were asked for: one asked for while
    // another is still saving (a slow cloud file) waits its turn instead of being dropped.
    private val saving = Mutex()
    private val queued = AtomicInteger(0)

    private fun queue(job: suspend () -> Unit) {
        queued.incrementAndGet()
        busy = true
        work.launch {
            try {
                saving.withLock { job() }
            } finally {
                if (queued.decrementAndGet() == 0) busy = false
            }
        }
    }

    fun undo() {
        forgetRedactions()
        undoQueued()
    }

    private fun undoQueued() = queue { step(from = undoStack, to = redoStack) }

    /** Puts back the last change Undo took away; saved like any change. */
    fun redo() {
        forgetRedactions()
        queue { step(from = redoStack, to = undoStack) }
    }

    /**
     * One Undo or Redo: the document goes back to the newest copy in [from], and the document as it was
     * goes onto [to] (at most 10 kept), so the step can be reversed.
     */
    private suspend fun step(from: ArrayDeque<File>, to: ArrayDeque<File>) {
        val snapshot = from.removeLastOrNull() ?: return
        try {
            withContext(Dispatchers.IO) {
                val target = content
                val current = File(undoFolder, "${System.nanoTime()}.pdf")
                target.copyTo(current, overwrite = true)
                try {
                    target.replaceWith(snapshot)
                    save()
                } catch (e: Exception) {
                    // Nothing was saved: the document stays as it was, and the step can be tried again later.
                    target.replaceWith(current)
                    current.delete()
                    throw e
                }
                snapshot.delete()
                to.addLast(current)
                while (to.size > 10) to.removeFirst().delete()
            }
        } catch (e: Exception) {
            from.addLast(snapshot)
            message = e.message ?: "The change could not be saved."
        }
        canUndo = undoStack.isNotEmpty()
        canRedo = redoStack.isNotEmpty()
        settle()
    }

    // Passwords ------------------------------------------------------------------------------

    /**
     * Protects the open document with [newPassword]: the file is replaced by its protected version at
     * once, and every later change is saved with the same password.
     */
    fun protect(newPassword: String) {
        if (readOnly || password != null || newPassword.isEmpty()) return
        queue {
            try {
                withContext(Dispatchers.IO) {
                    unlockedCopy.parentFile?.mkdirs()
                    unlockedCopy.replaceWith(file)
                    val before = File(undoFolder, "before-save")
                    file.copyTo(before, overwrite = true)
                    try {
                        PdfEngine.protect(unlockedCopy, newPassword, file)
                        push()
                    } catch (e: Exception) {
                        file.replaceWith(before)
                        unlockedCopy.delete()
                        throw e
                    } finally {
                        before.delete()
                    }
                }
                password = newPassword
                showsUnlocked = true
                message = "This document is now protected with a password."
            } catch (e: Exception) {
                message = e.message ?: "The password could not be set."
            }
            settle()
        }
    }

    /** Saves the document without its password, after the user confirmed. */
    fun removePassword() {
        if (readOnly || password == null) return
        queue {
            try {
                withContext(Dispatchers.IO) {
                    val before = File(undoFolder, "before-save")
                    file.copyTo(before, overwrite = true)
                    try {
                        file.replaceWith(unlockedCopy)
                        push()
                    } catch (e: Exception) {
                        file.replaceWith(before)
                        throw e
                    } finally {
                        before.delete()
                    }
                }
                password = null
                showsUnlocked = false
                message = "The password is removed."
                settle()
                withContext(Dispatchers.IO) { unlockedCopy.delete() }
            } catch (e: Exception) {
                message = e.message ?: "The password could not be removed."
                settle()
            }
        }
    }

    // Tools ---------------------------------------------------------------------------------

    fun begin(mode: EditMode, page: Int) {
        if (readOnly) return
        if (mode != EditMode.Redact) forgetRedactions()
        selected = null
        editPage = page.coerceIn(0, (pageCount - 1).coerceAtLeast(0))
        editMode = mode
    }

    /** Leaves the tool without changing anything; the bar stays in its mode. */
    fun cancelEdit() {
        editMode = null
    }

    fun finishInk(strokes: List<InkStroke>) {
        val page = editPage
        editMode = null
        if (strokes.isNotEmpty()) edit { PdfEngine.ink(it, page, strokes) }
    }

    fun place(image: Bitmap, rect: RectF) {
        val page = editPage
        editMode = null
        edit { PdfEngine.stamp(it, page, image, rect) }
    }

    /** `lower` is, per rect, the side below its text (see [io.pdfoundry.app.data.TextWord.lower]). */
    fun markText(rects: List<RectF>, mark: io.pdfoundry.app.data.TextMark, argb: Int, lower: List<io.pdfoundry.app.data.Edge>? = null) {
        val page = editPage
        editMode = null
        if (rects.isNotEmpty()) edit { PdfEngine.markText(it, page, rects, mark, argb, lower) }
    }

    // Selecting marks --------------------------------------------------------------------------

    /** Selects the topmost mark at ([x], [y]) on [page] (page fractions). False when there is none. */
    fun select(page: Int, x: Float, y: Float): Boolean {
        val mark = PdfEngine.hit(marks[page].orEmpty(), x, y)
        selected = if (mark == null || readOnly) null else Selection(page, mark)
        return selected != null
    }

    fun select(page: Int, mark: MarkInfo) {
        if (!readOnly) selected = Selection(page, mark)
    }

    fun deselect() {
        selected = null
    }

    /** Moves or resizes the selected mark to [rect] (page fractions): one Undo step, saved at once. */
    fun moveSelected(rect: RectF) {
        val current = selected ?: return
        if (!current.mark.movable || rect == current.mark.rect) return
        selected = current.copy(mark = current.mark.copy(rect = RectF(rect)))
        edit { PdfEngine.moveMark(it, current.page, current.mark.id, rect) }
    }

    fun deleteSelected() {
        val current = selected ?: return
        selected = null
        edit { PdfEngine.deleteMark(it, current.page, current.mark.id) }
    }

    // Page tools ---------------------------------------------------------------------------------

    /** Page numbers on every page: one change, one Undo step. */
    fun addPageNumbers(style: PageNumberStyle) = edit { PdfEngine.addPageNumbers(it, style) }

    /** A watermark on every page: one change, one Undo step. */
    fun addWatermark(style: WatermarkStyle) = edit { PdfEngine.addWatermark(it, style) }

    /** Crops [pages] to [rect] (fractions of each page as shown): one change, one Undo step. */
    fun crop(pages: List<Int>, rect: RectF) = edit { PdfEngine.crop(it, pages, rect) }

    /** Puts the crop of [pages] back to the whole page: one change, one Undo step. */
    fun resetCrop(pages: List<Int>) = edit { PdfEngine.resetCrop(it, pages) }

    /** Document Info's contents, read from the document as it is now. */
    suspend fun info(): io.pdfoundry.app.data.DocumentInfo? = withContext(Dispatchers.IO) { runCatching { PdfEngine.info(viewFile) }.getOrNull() }

    /** Saves Document Info's fields: an ordinary change (saved at once, undoable). */
    fun setMetadata(edit: io.pdfoundry.app.data.MetadataEdit) = edit { PdfEngine.setMetadata(it, edit) }

    /** Make Searchable's progress: pages done and to do, while it runs. */
    var ocrProgress by mutableStateOf<Pair<Int, Int>?>(null)
        private set
    @Volatile private var ocrCancelled = false

    /** The pages without text, which Make Searchable would process. */
    suspend fun pagesNeedingText(): List<Int> = withContext(Dispatchers.IO) {
        runCatching { io.pdfoundry.app.data.Ocr.pagesNeedingText(viewFile) }.getOrDefault(emptyList())
    }

    /**
     * Recognises the text of [pages] on a copy, then applies it as one change (one Undo step). Cancel
     * ([cancelOcr]) or no text found changes nothing. [onDone] gets the number of pages that got text,
     * or null when cancelled or failed.
     */
    fun makeSearchable(pages: List<Int>, onDone: (Int?) -> Unit = {}) {
        if (readOnly || ocrProgress != null) return
        ocrCancelled = false
        ocrProgress = 0 to pages.size
        work.launch {
            val copy = File(undoFolder, "ocr-${System.nanoTime()}.pdf")
            val found = try {
                withContext(Dispatchers.IO) {
                    // Waits for changes still saving, then works on a copy of the document as it is.
                    saving.withLock { content.copyTo(copy, overwrite = true) }
                    io.pdfoundry.app.data.Ocr.run(copy, pages, null, progress = { done, total -> ocrProgress = done to total }, isCancelled = { ocrCancelled || closed })
                }
            } catch (e: java.util.concurrent.CancellationException) {
                null
            } catch (e: Exception) {
                message = e.message ?: "The text could not be recognised."
                null
            }
            ocrProgress = null
            when {
                found == null -> copy.delete()
                found == 0 -> {
                    copy.delete()
                    message = OcrNothingFound
                }
                else -> edit { target ->
                    target.replaceWith(copy)
                    copy.delete()
                }
            }
            onDone(found)
        }
    }

    fun cancelOcr() {
        ocrCancelled = true
    }

    // Redaction --------------------------------------------------------------------------------

    /**
     * Areas marked for redaction and not applied yet, by page (fractions of the displayed page). Held in
     * memory only: never written anywhere until applied.
     */
    var pending by mutableStateOf<Map<Int, List<RectF>>>(emptyMap())
        private set
    val pendingCount: Int get() = pending.values.sumOf { it.size }

    fun addRedaction(page: Int, rect: RectF) {
        val clipped = RectF(rect.left.coerceIn(0f, 1f), rect.top.coerceIn(0f, 1f), rect.right.coerceIn(0f, 1f), rect.bottom.coerceIn(0f, 1f))
        if (clipped.width() <= 0.002f || clipped.height() <= 0.002f) return
        pending = pending + (page to (pending[page].orEmpty() + clipped))
    }

    fun removeRedaction(page: Int, index: Int) {
        val boxes = pending[page].orEmpty().toMutableList()
        if (index !in boxes.indices) return
        boxes.removeAt(index)
        pending = if (boxes.isEmpty()) pending - page else pending + (page to boxes)
    }

    /** Redacts every pending box (one Undo step) and leaves Redact. */
    fun applyRedactions() {
        val boxes = pending
        val page = editPage
        pending = emptyMap()
        editMode = null
        if (boxes.isEmpty()) return
        // If it fails, nothing changed: back in Redact with the same boxes.
        edit(onFailure = {
            pending = boxes
            editPage = page.coerceIn(0, (pageCount - 1).coerceAtLeast(0))
            editMode = EditMode.Redact
        }) { Redaction.apply(it, boxes) }
    }

    /**
     * Pending boxes are page numbers and places on the page as it is now. Anything that changes the pages
     * (Undo, Revert, the page organizer, another tool) first drops them, so they can never land on other
     * content. They exist only while Redact is open, so this is a safeguard.
     */
    private fun forgetRedactions() {
        if (pending.isEmpty()) return
        pending = emptyMap()
        if (editMode == EditMode.Redact) editMode = null
    }

    /** Forgets the pending boxes and leaves Redact; nothing changes. */
    fun discardRedactions() {
        pending = emptyMap()
        editMode = null
    }

    /** Shows another page in the page editor (Redact moves between pages). */
    fun showPage(page: Int) {
        if (page in 0 until pageCount) editPage = page
    }

    /** Adds a shape on the page being edited; the shape tool stays in use (one Undo step per shape). */
    fun addShape(kind: ShapeKind, from: PagePoint, to: PagePoint, argb: Int) {
        val page = editPage
        edit { PdfEngine.shape(it, page, kind, from, to, argb) }
    }

    /** Places a comment with [text] at [at] on the page being edited; an empty comment is not created. */
    fun addComment(at: PagePoint, text: String) {
        val page = editPage
        editMode = null
        if (text.isNotBlank()) edit { PdfEngine.comment(it, page, at, text) }
    }

    /** Changes a comment's text; empty text deletes it. */
    fun updateComment(page: Int, id: String, text: String) {
        if (text.isBlank()) selected = null
        edit { PdfEngine.updateComment(it, page, id, text) }
    }

    suspend fun commentText(page: Int, id: String): String = withContext(Dispatchers.IO) {
        runCatching { PdfEngine.commentText(viewFile, page, id) }.getOrDefault("")
    }

    /**
     * Fills in a form field (one Undo step), saved as the field's value. Nothing happens when the value
     * is unchanged or the field can't be changed.
     */
    fun setField(field: FormField, value: String) {
        if (field.readOnly || field.kind == FieldKind.Signature) return
        val unchanged = if (field.kind == FieldKind.Checkbox || field.kind == FieldKind.Radio) (value.isNotEmpty() && value != "Off") == field.checked else value == field.value
        if (unchanged) return
        edit { PdfEngine.setField(it, field.name, value, field.widget) }
    }

    /** Signs a signature field: the image is stamped into the field's box, centred, keeping its shape. */
    fun signField(field: FormField, image: Bitmap) {
        val size = sizes.getOrNull(field.page) ?: return
        val rect = fitted(field.rect, image.width.toFloat() / image.height, size.width.toFloat() / size.height)
        val page = field.page
        edit { PdfEngine.stamp(it, page, image, rect) }
    }

    /**
     * Puts the document's contents back exactly as they were when it was opened. Revert restores
     * contents, not protection: a document given a password since then keeps it. With the password it
     * was opened with (or none), the file is restored byte for byte. Undo brings the changes back.
     */
    fun revertToOriginal() {
        if (readOnly) return
        forgetRedactions()
        queue {
            try {
                val opened = originalPassword
                val restored = password ?: opened
                withContext(Dispatchers.IO) {
                    val target = content
                    val snapshot = File(undoFolder, "${System.nanoTime()}.pdf")
                    target.copyTo(snapshot, overwrite = true)
                    val before = File(undoFolder, "before-save")
                    file.copyTo(before, overwrite = true)
                    try {
                        if (restored != null) {
                            unlockedCopy.parentFile?.mkdirs()
                            if (opened != null) {
                                if (PdfEngine.unlock(original, opened, unlockedCopy) != UnlockResult.Full) throw PdfException("The original could not be opened.")
                            } else {
                                unlockedCopy.replaceWith(original)
                            }
                        }
                        if (restored == opened) file.replaceWith(original) else PdfEngine.protect(unlockedCopy, restored!!, file)
                        push()
                    } catch (e: Exception) {
                        file.replaceWith(before)
                        target.replaceWith(snapshot)
                        snapshot.delete()
                        throw e
                    } finally {
                        before.delete()
                    }
                    undoStack.addLast(snapshot)
                    while (undoStack.size > 10) undoStack.removeFirst().delete()
                    clear(redoStack)
                }
                canRedo = false
                password = restored
                showsUnlocked = restored != null
                if (restored == null) withContext(Dispatchers.IO) { unlockedCopy.delete() }
                canUndo = true
            } catch (e: Exception) {
                message = e.message ?: "The change could not be saved."
            }
            settle()
        }
    }

    /** Extract from the page organizer: a protected document's pages keep its password. */
    suspend fun extract(pages: List<Int>): File {
        if (showsUnlocked && password == null) throw PdfException("Pages can't be extracted from a read-only protected document.")
        return store.extract(viewFile, pages, password)
    }

    private suspend fun settle() {
        canRevert = withContext(Dispatchers.IO) { original.exists() && !sameContents(file, original) }
        reopen()
    }

    /** The words on a page, for selecting text to mark up. Empty for a page without text (a scan). */
    suspend fun words(page: Int): List<io.pdfoundry.app.data.TextWord> = withContext(Dispatchers.IO) {
        runCatching { PdfEngine.words(viewFile, page) }.getOrDefault(emptyList())
    }

    suspend fun search(query: String): List<SearchHit> = withContext(Dispatchers.IO) {
        runCatching { PdfEngine.search(viewFile, query) }.getOrDefault(emptyList())
    }

    /**
     * Closes the document. Changes still saving or waiting to be saved finish first; then the password
     * is forgotten and the undo copies and the unlocked copy are deleted.
     */
    fun close() {
        closed = true
        // In the same scope as the saves and after them: the lock is handed out first come, first served.
        work.launch {
            saving.withLock {
                val old = source
                source = null
                password = null
                originalPassword = null
                withContext(Dispatchers.IO) {
                    old?.close()
                    undoFolder.deleteRecursively()
                    unlockedCopy.delete()
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderScreen(file: File, onBack: () -> Unit, start: ReaderStart = ReaderStart.None, onOpenFile: (File) -> Unit = {}) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val state = remember(file) { ReaderState(context.applicationContext, file, scope) }
    val snackbar = remember { SnackbarHostState() }
    val listState = rememberLazyListState()

    var showPages by remember { mutableStateOf(false) }
    var picking by remember { mutableStateOf<SignatureKind?>(null) }
    // A form field being typed into, or a signature field waiting for its signature.
    var typingField by remember { mutableStateOf<FormField?>(null) }
    var signingField by remember { mutableStateOf<FormField?>(null) }
    // The text dialog: null when closed, otherwise what it starts with ("" for Text, today's date for Date).
    var textDraft by remember { mutableStateOf<TextDraft?>(null) }
    var showSearch by remember { mutableStateOf(false) }
    var showContents by remember { mutableStateOf(false) }
    var showInfo by remember { mutableStateOf(false) }
    // The comment open for reading or editing: its page and mark.
    var openComment by remember { mutableStateOf<Pair<Int, MarkInfo>?>(null) }
    // The page tool sheet on top, if any.
    var tool by remember { mutableStateOf(ReaderStart.None) }
    // A tool asked for from the Tools tab comes up once the document is open (and unlocked).
    var started by remember { mutableStateOf(false) }
    LaunchedEffect(state.source, state.locked, state.readOnly) {
        if (started || start == ReaderStart.None || state.source == null || state.locked) return@LaunchedEffect
        started = true
        when {
            state.readOnly -> state.message = state.notice
            start == ReaderStart.Redact -> {
                state.toolMode = ToolMode.Markup
                state.begin(EditMode.Redact, 0)
            }
            else -> tool = start
        }
    }
    var menu by remember { mutableStateOf(false) }
    var confirmRevert by remember { mutableStateOf(false) }
    var askPassword by remember { mutableStateOf(false) }
    var confirmRemovePassword by remember { mutableStateOf(false) }
    // Back was pressed while changes are held: the question is asked, and a choice that settles it leaves.
    var leaving by remember { mutableStateOf(false) }
    val store = context.app.store
    val leave = {
        if (state.held != null) {
            leaving = true
            state.askHeld = true
        } else onBack()
    }
    val location = store.location(file)

    DisposableEffect(state) {
        state.open()
        onDispose { state.close() }
    }
    LaunchedEffect(state.message) {
        state.message?.let {
            snackbar.showSnackbar(it)
            state.message = null
        }
    }

    // The page most of the screen is showing: edits go to this one.
    val currentPage by remember {
        derivedStateOf {
            val info = listState.layoutInfo
            val middle = (info.viewportStartOffset + info.viewportEndOffset) / 2
            info.visibleItemsInfo.minByOrNull { kotlin.math.abs(it.offset + it.size / 2 - middle) }?.index ?: 0
        }
    }

    fun begin(newMode: EditMode) = state.begin(newMode, currentPage)

    // The question about held changes comes up over the reader, the page organizer and the page editor.
    @Composable
    fun HeldQuestion() {
        val heldReason = state.held
        if (state.askHeld && heldReason != null) {
            HeldDialog(
                name = file.nameWithoutExtension,
                reason = heldReason,
                leaving = leaving,
                onKeep = {
                    // The edits are already kept (and the question is asked again when it is opened next).
                    leaving = false
                    state.askHeld = false
                    onBack()
                },
                onSaveCopy = {
                    state.saveHeldCopy { copy -> if (leaving) onBack() else onOpenFile(copy) }
                },
                onReload = {
                    state.reloadHeld()
                    if (leaving) onBack()
                },
                onReplace = {
                    state.replaceHeld()
                    if (leaving) onBack()
                },
                onCancel = {
                    leaving = false
                    state.askHeld = false
                }
            )
        }
    }

    val editing = state.editMode
    if (editing != null && state.source != null) {
        BackHandler { state.cancelEdit() }
        PageEditor(
            state = state,
            pageIndex = state.editPage,
            mode = editing,
            onCancel = { state.cancelEdit() },
            onInk = { strokes: List<InkStroke> -> state.finishInk(strokes) },
            onPlace = { image: Bitmap, rect: RectF -> state.place(image, rect) },
            onMarkText = { areas -> if (editing is EditMode.TextMark) state.markText(areas.map { it.rect }, editing.mark, editing.argb, areas.map { it.lower }) },
            onShape = { kind, from, to, argb -> state.addShape(kind, from, to, argb) },
            onComment = { at, text -> state.addComment(at, text) }
        )
        HeldQuestion()
        return
    }
    if (showPages && state.source != null) {
        BackHandler { showPages = false }
        PagesScreen(state = state, onDone = { showPages = false })
        HeldQuestion()
        return
    }
    // Leaving with changes that are not saved to the file asks what to do with them first.
    BackHandler(enabled = state.held != null) { leave() }
    // Back closes a mode before it closes the document.
    BackHandler(enabled = state.toolMode != ToolMode.None) { state.toolMode = ToolMode.None }
    // And a selection before that.
    BackHandler(enabled = state.selected != null) { state.deselect() }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text(file.nameWithoutExtension, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (location != null) Text(location, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                },
                navigationIcon = { IconButton(onClick = leave) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },
                actions = {
                    if (state.source != null) {
                        IconButton(onClick = { showSearch = true }) { Icon(Icons.Filled.Search, "Search in document") }
                        Box {
                            IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, "More") }
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                if (state.outline.isNotEmpty()) {
                                    DropdownMenuItem(text = { Text("Contents") }, leadingIcon = { Icon(Icons.AutoMirrored.Filled.List, null) }, onClick = {
                                        menu = false
                                        // Pages may have moved since the outline was read: its page numbers are read again.
                                        scope.launch { state.freshOutline(); showContents = true }
                                    })
                                }
                                DropdownMenuItem(text = { Text("Document Info") }, leadingIcon = { Icon(Icons.Outlined.Info, null) }, onClick = { menu = false; showInfo = true })
                                DropdownMenuItem(text = { Text("Share") }, leadingIcon = { Icon(Icons.Filled.Share, null) }, onClick = { menu = false; context.sharePdfs(listOf(file)) })
                                DropdownMenuItem(text = { Text("Print") }, leadingIcon = { Icon(Icons.Filled.Print, null) }, onClick = { menu = false; context.printPdf(state.viewFile, file.name) })
                                if (location != null) {
                                    DropdownMenuItem(text = { Text("Save a copy in PDFoundry") }, leadingIcon = { Icon(Icons.Filled.FileCopy, null) }, onClick = {
                                        menu = false
                                        scope.launch {
                                            val saved = runCatching { store.saveCopy(file) }.isSuccess
                                            snackbar.showSnackbar(if (saved) "A copy is now in your documents." else "The copy could not be saved.")
                                        }
                                    })
                                }
                                if (!state.readOnly && !state.hasPassword) {
                                    DropdownMenuItem(text = { Text("Protect with Password") }, leadingIcon = { Icon(Icons.Filled.Lock, null) }, enabled = !state.busy, onClick = { menu = false; askPassword = true })
                                }
                                if (!state.readOnly && state.hasPassword) {
                                    DropdownMenuItem(text = { Text("Remove Password") }, leadingIcon = { Icon(Icons.Filled.LockOpen, null) }, enabled = !state.busy, onClick = { menu = false; confirmRemovePassword = true })
                                }
                                if (!state.readOnly) {
                                    DropdownMenuItem(text = { Text("Make Searchable") }, leadingIcon = { Icon(Icons.AutoMirrored.Filled.ManageSearch, null) }, enabled = !state.busy, onClick = { menu = false; tool = ReaderStart.MakeSearchable })
                                    DropdownMenuItem(text = { Text("Page Numbers") }, leadingIcon = { Icon(Icons.Filled.FormatListNumbered, null) }, enabled = !state.busy, onClick = { menu = false; tool = ReaderStart.PageNumbers })
                                    DropdownMenuItem(text = { Text("Watermark") }, leadingIcon = { Icon(Icons.Filled.BrandingWatermark, null) }, enabled = !state.busy, onClick = { menu = false; tool = ReaderStart.Watermark })
                                }
                                if (!state.readOnly) {
                                    DropdownMenuItem(text = { Text("Revert to original") }, leadingIcon = { Icon(Icons.Filled.Restore, null) }, enabled = state.canRevert && !state.busy, onClick = { menu = false; confirmRevert = true })
                                }
                            }
                        }
                    }
                }
            )
        },
        bottomBar = {
            if (state.source != null) {
                if (state.readOnly) {
                    Surface(tonalElevation = 3.dp) {
                        Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.Center) {
                            Icon(Icons.Filled.Lock, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                            Spacer(Modifier.width(8.dp))
                            Text(state.notice, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                } else {
                    ModeBar(
                        mode = state.toolMode,
                        canUndo = state.canUndo && !state.busy,
                        canRedo = state.canRedo && !state.busy,
                        onRedo = { state.redo() },
                        onMode = { state.toolMode = it },
                        onPages = { showPages = true },
                        onUndo = { state.undo() },
                        onTextMark = { mark, argb -> begin(EditMode.TextMark(mark, argb)) },
                        onText = { textDraft = TextDraft("Add text", "") },
                        onDraw = { begin(EditMode.Ink(highlighter = false)) },
                        onShape = { kind, argb -> begin(EditMode.Shape(kind, argb)) },
                        onComment = { begin(EditMode.Comment) },
                        onRedact = { begin(EditMode.Redact) },
                        onSignature = { picking = SignatureKind.Signature },
                        onInitials = { picking = SignatureKind.Initials },
                        onDate = { textDraft = TextDraft("Add date", todayText()) },
                        onMark = { mark -> begin(EditMode.Place(mark.bitmap(), mark.label.lowercase(), width = 0.06f)) }
                    )
                }
            }
        }
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize()) {
        state.held?.let { reason -> HeldNotice(reason, enabled = !state.busy) { state.recheckHeld() } }
        Box(Modifier.weight(1f).fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainerHigh)) {
            val source = state.source
            when {
                state.locked -> LockedView(busy = state.busy) { password, onWrong -> state.unlock(password, onWrong) }
                state.unreadable -> Column(Modifier.fillMaxSize().padding(40.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(Icons.Outlined.Description, null, Modifier.size(56.dp), tint = MaterialTheme.colorScheme.outline)
                    Spacer(Modifier.height(12.dp))
                    Text("Unable to open", style = MaterialTheme.typography.titleLarge)
                    Text("This file isn't a readable PDF.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                source == null -> CircularProgressIndicator(Modifier.align(Alignment.Center))
                else -> {
                    PageList(state, source, listState, onFieldText = { typingField = it }, onFieldSign = { signingField = it }, onOpenComment = { page, mark -> openComment = page to mark })
                    Surface(shape = RoundedCornerShape(50), tonalElevation = 6.dp, shadowElevation = 2.dp, modifier = Modifier.align(Alignment.BottomStart).padding(12.dp)) {
                        CappedTextSize { Text("${currentPage + 1} of ${state.pageCount}", style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp)) }
                    }
                    if (state.busy) CircularProgressIndicator(Modifier.align(Alignment.Center))
                }
            }
        }
        }
    }

    HeldQuestion()

    if (confirmRevert) {
        AlertDialog(
            onDismissRequest = { confirmRevert = false },
            title = { Text("Revert to original?") },
            text = { Text(if (location != null) "Every change made since you opened this document is removed, and the file in $location goes back to how it was." else "Every change made since you opened this document is removed.") },
            confirmButton = {
                TextButton(onClick = {
                    confirmRevert = false
                    state.revertToOriginal()
                }) { Text("Revert", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmRevert = false }) { Text("Cancel") } }
        )
    }

    textDraft?.let { draft ->
        var text by remember(draft) { mutableStateOf(draft.text) }
        AlertDialog(
            onDismissRequest = { textDraft = null },
            title = { Text(draft.title) },
            text = {
                Column {
                    Text(if (draft.text.isEmpty()) "Type the text, then drag it into place." else "Change the date if you need to, then drag it into place.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.height(10.dp))
                    OutlinedTextField(value = text, onValueChange = { text = it }, singleLine = true, label = { Text("Text") })
                }
            },
            confirmButton = {
                TextButton(enabled = text.isNotBlank(), onClick = {
                    textDraft = null
                    begin(EditMode.Place(PdfEngine.textBitmap(text.trim()), if (draft.text.isEmpty()) "text" else "date", width = if (draft.text.isEmpty()) 0.45f else 0.3f))
                }) { Text("Add") }
            },
            dismissButton = { TextButton(onClick = { textDraft = null }) { Text("Cancel") } }
        )
    }

    if (askPassword) {
        ProtectDialog(file.nameWithoutExtension, onDismiss = { askPassword = false }) { password ->
            askPassword = false
            state.protect(password)
        }
    }

    if (confirmRemovePassword) {
        AlertDialog(
            onDismissRequest = { confirmRemovePassword = false },
            title = { Text("Remove the password?") },
            text = { Text(if (location != null) "The file in $location is saved without a password. Anyone who has it can open it." else "The document is saved without a password. Anyone who has it can open it.") },
            confirmButton = {
                TextButton(onClick = {
                    confirmRemovePassword = false
                    state.removePassword()
                }) { Text("Remove Password", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmRemovePassword = false }) { Text("Cancel") } }
        )
    }

    typingField?.let { field ->
        FieldTextDialog(field, onDismiss = { typingField = null }) { text ->
            typingField = null
            state.setField(field, text)
        }
    }

    signingField?.let { field ->
        ModalBottomSheet(onDismissRequest = { signingField = null }) {
            SignaturePicker(SignatureKind.Signature, onPick = { image ->
                signingField = null
                state.signField(field, image)
            })
        }
    }

    picking?.let { kind ->
        ModalBottomSheet(onDismissRequest = { picking = null }) {
            SignaturePicker(kind, onPick = { image ->
                picking = null
                if (kind == SignatureKind.Initials) begin(EditMode.Place(image, "initials", width = 0.18f)) else begin(EditMode.Place(image, "signature"))
            })
        }
    }

    if (state.readOnly && tool != ReaderStart.None) tool = ReaderStart.None
    when (tool) {
        ReaderStart.PageNumbers -> PageNumbersSheet(state, onDismiss = { tool = ReaderStart.None })
        ReaderStart.Watermark -> WatermarkSheet(state, onDismiss = { tool = ReaderStart.None })
        ReaderStart.MakeSearchable -> OcrSheet(state, onDismiss = { tool = ReaderStart.None })
        else -> Unit
    }

    openComment?.let { (page, mark) ->
        var text by remember(mark.id) { mutableStateOf("") }
        LaunchedEffect(mark.id) { text = state.commentText(page, mark.id) }
        CommentDialog(
            title = "Comment",
            text = text,
            onText = { text = it },
            onDismiss = { openComment = null },
            onDone = {
                openComment = null
                state.updateComment(page, mark.id, text)
            },
            onDelete = {
                openComment = null
                state.updateComment(page, mark.id, "")
            }
        )
    }

    if (showContents) {
        ContentsSheet(state.outline, onDismiss = { showContents = false }) { page ->
            showContents = false
            scope.launch { listState.scrollToItem(page) }
        }
    }

    if (showInfo) {
        DocumentInfoDialog(state, file, location, onDismiss = { showInfo = false })
    }

    if (showSearch) {
        SearchDialog(state, onDismiss = { showSearch = false }) { page ->
            showSearch = false
            scope.launch { listState.scrollToItem(page) }
        }
    }
}

/**
 * The largest rect with [imageAspect] (width / height, in points) that fits centred in [box] (page
 * fractions) on a page with [pageAspect].
 */
fun fitted(box: RectF, imageAspect: Float, pageAspect: Float): RectF {
    // In units where the page is pageAspect wide and 1 tall.
    val boxWidth = box.width() * pageAspect
    val boxHeight = box.height()
    val width: Float
    val height: Float
    if (boxWidth / boxHeight > imageAspect) {
        height = boxHeight
        width = height * imageAspect
    } else {
        width = boxWidth
        height = width / imageAspect
    }
    val w = width / pageAspect
    return RectF(box.centerX() - w / 2, box.centerY() - height / 2, box.centerX() + w / 2, box.centerY() + height / 2)
}

/** The text dialog's title and starting text. */
private data class TextDraft(val title: String, val text: String)

/** All pages in a column. Pinch to zoom; when zoomed, the page scrolls sideways too. */
@Composable
private fun PageList(
    state: ReaderState,
    source: PdfSource,
    listState: androidx.compose.foundation.lazy.LazyListState,
    onFieldText: (FormField) -> Unit,
    onFieldSign: (FormField) -> Unit,
    onOpenComment: (Int, MarkInfo) -> Unit = { _, _ -> }
) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val baseWidthPx = constraints.maxWidth
        val baseWidth = maxWidth
        var zoom by remember { mutableFloatStateOf(1f) }
        // Pages are re-rendered at the new size a moment after the pinch settles, so text stays sharp.
        var renderZoom by remember { mutableFloatStateOf(1f) }
        LaunchedEffect(zoom) {
            delay(250)
            renderZoom = zoom
        }
        val sizes = state.sizes
        Box(
            Modifier.fillMaxSize()
                .pointerInput(Unit) {
                    awaitEachGesture {
                        awaitFirstDown(requireUnconsumed = false)
                        do {
                            val event = awaitPointerEvent(PointerEventPass.Initial)
                            if (event.changes.count { it.pressed } >= 2) {
                                val change = event.calculateZoom()
                                if (change != 1f) zoom = (zoom * change).coerceIn(1f, 4f)
                                event.changes.forEach { it.consume() }
                            }
                        } while (event.changes.any { it.pressed })
                    }
                }
                .horizontalScroll(rememberScrollState())
        ) {
            LazyColumn(
                state = listState,
                modifier = Modifier.width(baseWidth * zoom).fillMaxHeight(),
                contentPadding = PaddingValues(vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                items(source.pageCount, key = { it }) { index ->
                    val size = sizes.getOrNull(index) ?: Size(612, 792)
                    val widthPx = (baseWidthPx * renderZoom).toInt().coerceIn(1, 3000)
                    val bitmap by produceState<Bitmap?>(null, index, widthPx, state.version) { value = source.render(index, widthPx) }
                    Box(Modifier.fillMaxWidth().aspectRatio(size.width.toFloat() / size.height).background(Color.White)) {
                        bitmap?.let { Image(it.asImageBitmap(), "Page ${index + 1}", Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds) }
                        FieldLayer(
                            fields = state.fields.filter { it.page == index },
                            enabled = !state.readOnly,
                            onText = onFieldText,
                            onSet = { field, value -> state.setField(field, value) },
                            onSign = onFieldSign
                        )
                        MarkLayer(
                            marks = state.marks[index].orEmpty(),
                            selected = state.selected?.takeIf { it.page == index }?.mark,
                            enabled = !state.readOnly,
                            onSelect = { state.select(index, it) },
                            onDeselect = { state.deselect() },
                            onMove = { state.moveSelected(it) },
                            onDelete = { state.deleteSelected() },
                            onOpen = { onOpenComment(index, it) }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun LockedView(busy: Boolean, onUnlock: (String, () -> Unit) -> Unit) {
    var password by remember { mutableStateOf("") }
    var wrong by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().padding(32.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(Icons.Filled.Lock, null, Modifier.size(52.dp), tint = MaterialTheme.colorScheme.primary)
        Spacer(Modifier.height(14.dp))
        Text("This document is locked", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
        Text("Enter its password to read it.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.height(18.dp))
        OutlinedTextField(
            value = password,
            onValueChange = { password = it; wrong = false },
            label = { Text("Password") },
            singleLine = true,
            isError = wrong,
            supportingText = { if (wrong) Text("That password didn't work. Try again.") },
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(keyboardType = KeyboardType.Password)
        )
        Spacer(Modifier.height(10.dp))
        Button(enabled = password.isNotEmpty() && !busy, onClick = { onUnlock(password) { wrong = true; password = "" } }) { Text("Unlock") }
    }
}

@Composable
private fun SearchDialog(state: ReaderState, onDismiss: () -> Unit, onOpenPage: (Int) -> Unit) {
    var query by remember { mutableStateOf("") }
    var searching by remember { mutableStateOf(false) }
    val hits by produceState<List<SearchHit>?>(null, query) {
        value = null
        if (query.trim().length < 2) return@produceState
        delay(350)
        searching = true
        value = state.search(query)
        searching = false
    }
    // The keyboard opens with the dialog, as before: the field is the reason it was opened.
    val field = remember { FocusRequester() }
    LaunchedEffect(Unit) { field.requestFocus() }
    KeyboardSafeAlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Search in document") },
        text = {
            Column {
                OutlinedTextField(value = query, onValueChange = { query = it }, singleLine = true, placeholder = { Text("Word or phrase") }, modifier = Modifier.fillMaxWidth().focusRequester(field))
                Spacer(Modifier.height(8.dp))
                val results = hits
                when {
                    searching -> CircularProgressIndicator(Modifier.padding(16.dp).align(Alignment.CenterHorizontally))
                    results == null -> Text("Type at least two letters.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    results.isEmpty() -> Text("No matches for “${query.trim()}”.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    // At most 320 dp, less when the keyboard or large text leaves less: Close stays on screen.
                    else -> LazyColumn(Modifier.heightIn(max = 320.dp)) {
                        items(results.size) { index ->
                            val hit = results[index]
                            Column(Modifier.fillMaxWidth().clickable { onOpenPage(hit.page) }.padding(vertical = 8.dp)) {
                                Text("Page ${hit.page + 1}", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
                                Text(hit.snippet, style = MaterialTheme.typography.bodyMedium, maxLines = 3, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Close") } }
    )
}

/**
 * Replaces this file with a copy of [source] by renaming a full copy over it, so a reader that has the
 * file open (PdfRenderer and the mark layer) keeps the one version it opened instead of seeing it change.
 */
internal fun File.replaceWith(source: File) {
    val temp = File(parentFile, "$name.${System.nanoTime()}.swap")
    try {
        source.copyTo(temp, overwrite = true)
        if (!temp.renameTo(this)) temp.copyTo(this, overwrite = true)
    } finally {
        temp.delete()
    }
}

/** The reader's persistent note while changes are held, with a button that brings the question back. */
@Composable
private fun HeldNotice(reason: Held, enabled: Boolean, onResolve: () -> Unit) {
    Surface(color = MaterialTheme.colorScheme.errorContainer, contentColor = MaterialTheme.colorScheme.onErrorContainer) {
        Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.Warning, null, Modifier.size(20.dp))
            Spacer(Modifier.width(10.dp))
            Text(
                if (reason == Held.Changed) "Not saved: file changed elsewhere" else "Not saved: file can't be reached",
                style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.weight(1f).padding(vertical = 8.dp)
            )
            TextButton(onClick = onResolve, enabled = enabled, modifier = Modifier.heightIn(min = 48.dp)) { Text("Resolve") }
        }
    }
}

/**
 * Asked when changes could not be written to the file opened in place. Save a Copy is the safe choice and
 * comes first; Reload and Replace each ask once more, since each loses one version.
 */
@Composable
private fun HeldDialog(name: String, reason: Held, leaving: Boolean, onKeep: () -> Unit, onSaveCopy: () -> Unit, onReload: () -> Unit, onReplace: () -> Unit, onCancel: () -> Unit) {
    var confirm by remember { mutableStateOf<String?>(null) }
    when (confirm) {
        "reload" -> AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text("Discard your edits and open the changed file?") },
            confirmButton = { TextButton(onClick = { confirm = null; onReload() }) { Text("Reload", color = MaterialTheme.colorScheme.error) } },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text("Cancel") } }
        )
        "replace" -> AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text("Replace the other version with yours?") },
            text = { Text("The changes made elsewhere will be lost.") },
            confirmButton = { TextButton(onClick = { confirm = null; onReplace() }) { Text("Replace", color = MaterialTheme.colorScheme.error) } },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text("Cancel") } }
        )
        else -> AlertDialog(
            onDismissRequest = onCancel,
            title = { Text(DocumentStore.heldMessage(name, reason)) },
            text = {
                Text(
                    if (reason == Held.Changed) "Another app or device changed this file after you opened it. Your edits haven't been saved to it."
                    else "Your edits haven't been saved to it. Save a copy in PDFoundry to keep them."
                )
            },
            // Four choices don't fit in a row on a phone: one under another, the safe one first.
            confirmButton = {
                Column(horizontalAlignment = Alignment.End) {
                    TextButton(onClick = onSaveCopy, modifier = Modifier.heightIn(min = 48.dp)) { Text("Save a Copy") }
                    if (reason == Held.Changed) {
                        TextButton(onClick = { confirm = "reload" }, modifier = Modifier.heightIn(min = 48.dp)) { Text("Reload") }
                        TextButton(onClick = { confirm = "replace" }, modifier = Modifier.heightIn(min = 48.dp)) { Text("Replace", color = MaterialTheme.colorScheme.error) }
                    }
                    // Leaving: the edits stay in PDFoundry, and the question comes back when the document is opened.
                    if (leaving) TextButton(onClick = onKeep, modifier = Modifier.heightIn(min = 48.dp)) { Text("Keep for Later") }
                    TextButton(onClick = onCancel, modifier = Modifier.heightIn(min = 48.dp)) { Text("Cancel") }
                }
            }
        )
    }
}
