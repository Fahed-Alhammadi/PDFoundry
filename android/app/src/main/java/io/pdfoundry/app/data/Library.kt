package io.pdfoundry.app.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.util.LruCache
import android.util.Size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.Closeable
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * One PDF in the list. [location] is set for a file opened where it lives ("On this device › Documents"):
 * [file] is then the app's working copy of it, and every change is written back to the real file.
 */
data class PdfItem(val file: File, val pages: Int, val size: Long, val modified: Long, val locked: Boolean, val location: String? = null, val unsaved: Boolean = false) {
    val name: String get() = file.nameWithoutExtension
    val inPlace: Boolean get() = location != null
    val detail: String
        get() {
            val count = if (locked) "Locked" else if (pages == 1) "1 page" else "$pages pages"
            return "$count · ${formatSize(size)}"
        }
}

/** Why a picked file was not opened. */
enum class Skipped { NotPdf, Unreadable }

enum class LibrarySort(val title: String) { Recent("Date modified"), Name("Name"), Size("Size") }

fun formatSize(bytes: Long): String = when {
    bytes >= 1_000_000 -> String.format("%.1f MB", bytes / 1_000_000.0)
    bytes >= 1_000 -> "${bytes / 1_000} KB"
    else -> "$bytes bytes"
}

/** True when two files hold exactly the same bytes. */
fun sameContents(a: File, b: File): Boolean {
    if (a.length() != b.length()) return false
    // Fills the buffer unless the file ends first (a plain read may return less than asked for).
    fun fill(stream: java.io.InputStream, buffer: ByteArray): Int {
        var total = 0
        while (total < buffer.size) {
            val read = stream.read(buffer, total, buffer.size - total)
            if (read < 0) break
            total += read
        }
        return total
    }
    a.inputStream().use { first ->
        b.inputStream().use { second ->
            val x = ByteArray(64 * 1024)
            val y = ByteArray(64 * 1024)
            while (true) {
                val read = fill(first, x)
                if (read != fill(second, y)) return false
                if (read == 0) return true
                for (index in 0 until read) if (x[index] != y[index]) return false
            }
        }
    }
}

/** How a save that did not finish ended, judged from the real file. */
private enum class Interrupted { Finished, NeverStarted, HalfWritten, Changed, Unreachable }

/** Why changes were kept in the app instead of being written to a file opened where it lives. */
enum class Held { Changed, Unreachable }

/** What Create from Photos made: the document (null when no photo could be read), and how many of the [count] photos are not in it. */
data class PhotosResult(val file: File?, val missing: Int, val count: Int) {
    /** What to tell the user about photos left out, or null. */
    val problem: String?
        get() = when {
            missing == 0 -> null
            count == 1 -> "That photo couldn't be read."
            file == null -> "None of the photos could be read."
            else -> "$missing of $count photos couldn't be read and ${if (missing == 1) "was" else "were"} left out."
        }
}

class SaveHeldException(val reason: Held, message: String) : java.io.IOException(message)

/** SHA-256 of a stream's bytes, in hex. */
fun sha256(stream: java.io.InputStream): String {
    val digest = java.security.MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(64 * 1024)
    while (true) {
        val read = stream.read(buffer)
        if (read < 0) break
        digest.update(buffer, 0, read)
    }
    return digest.digest().joinToString("") { "%02x".format(it) }
}

fun sha256(file: File): String = file.inputStream().use { sha256(it) }

/**
 * A file opened where it lives: the link to it, and what it looked like when it was last read or
 * written (its [stamp] and [hash]: the baseline a save compares the real file with first).
 */
private class Link(val id: String, val uri: Uri, val name: String, val location: String, var stamp: Stamp) {
    /** A save to the real file was started and has not been seen to finish: the real file may be incomplete. */
    var pushing = false
    /** SHA-256 of the real file as last read or written. */
    var hash: String? = null
    /** While [pushing]: the baseline when the save started, and the hash of the working copy being written. */
    var before: String? = null
    var after: String? = null
    /** The working copy holds changes that were not written, because the real file was changed elsewhere or out of reach. */
    var held = false
    /** The working copy is not the real file's contents (its changes were saved as a copy instead): read it again. */
    var stale = false
}

/**
 * The document list: every PDF in the app's private `documents` folder, plus the files opened
 * where they live (see [open]).
 */
class DocumentStore(private val context: Context, private val outside: OutsideFiles = OutsideFiles(context), root: File = context.filesDir) {
    val directory = File(root, "documents").apply { mkdirs() }

    // Files opened in place. Each has a working copy at opened/<id>/<name>.pdf: the PDF code needs a
    // real file, and the copy keeps the list working when the file's own app is slow or offline.
    private val openedDirectory = File(root, "opened").apply { mkdirs() }
    private val linksFile = File(root, "opened.json")
    private val gate = Mutex()
    private val listing = Mutex()
    private var links = listOf<Link>()
    private var linksLoaded = false

    var items by mutableStateOf<List<PdfItem>>(emptyList())
        private set

    // Pinned documents, by identity ("doc:<file name>" in the library, "link:<id>" for a file opened in
    // place), in the order they were pinned. Pinning never copies or moves a file.
    private val pinsFile = File(root, "pins.json")
    var pins by mutableStateOf(loadPins())
        private set
    var loaded by mutableStateOf(false)
        private set

    // The page each document was last read at, by the same identity; none for page 1.
    private val pagesFile = File(root, "pages.json")
    private val lastPages: java.util.concurrent.ConcurrentHashMap<String, Int> = java.util.concurrent.ConcurrentHashMap<String, Int>().apply {
        runCatching { JSONObject(pagesFile.readText()).let { saved -> saved.keys().forEach { put(it, saved.getInt(it)) } } }
    }

    private var started = false

    // One save at a time for each file, whoever asks: a document opened again while its last change is still
    // being saved waits for that save, and never writes at the same moment.
    private val saveLocks = java.util.concurrent.ConcurrentHashMap<String, Mutex>()
    fun saveLock(file: File): Mutex = saveLocks.getOrPut(file.path) { Mutex() }

    /** Waits until the changes made to [file] so far are saved. */
    suspend fun saved(file: File) = saveLock(file).withLock { }

    // Files the app could only copy, and what to say when one is opened: edits don't reach the file the user picked.
    private val copyNotices = java.util.concurrent.ConcurrentHashMap<String, String>()

    /** What to tell the user on opening [file], once: that it is a copy of the file they picked, or was merged from files as last seen. */
    fun takeNotice(file: File): String? = copyNotices.remove(file.path)

    /** Once per run of the app: the clean-up must not touch what another screen is using. */
    suspend fun start() {
        if (started) return refresh()
        started = true
        withContext(Dispatchers.IO) {
            clearLeftovers()
            val preferences = context.getSharedPreferences("library", Context.MODE_PRIVATE)
            if (!preferences.getBoolean("seeded", false)) {
                preferences.edit().putBoolean("seeded", true).apply()
                runCatching { PdfEngine.writeWelcomeGuide(uniqueFile("Welcome to PDFoundry")) }
            }
        }
        refresh()
        // Files opened in place may have been changed by another app since the last run.
        val changed = withContext(Dispatchers.IO) {
            gate.withLock {
                links.map { link ->
                    val before = workingFile(link).lastModified() to link.held
                    update(link)
                    workingFile(link).lastModified() to link.held != before
                }
            }
        }
        if (changed.any { it }) refresh()
    }

    suspend fun refresh() = listing.withLock {
        val scanned = withContext(Dispatchers.IO) {
            val opened = gate.withLock {
                loadLinks()
                // Only links that are certainly dead are removed (the file was deleted, or access was
                // taken away), one by one, so a file being opened at this moment is never lost.
                // Changes not written to the real file (held, or a save that did not finish) are never
                // deleted this way: the link stays, shown as not saved, and its file reads as out of reach,
                // so the reader offers Save a Copy.
                val kept = outside.kept()
                links.filter { !workingFile(it).exists() || (it.uri !in kept && !it.held && !it.pushing) }.forEach { drop(it) }
                val orphaned = links.filter { it.uri !in kept && it.pushing && !it.held }
                if (orphaned.isNotEmpty()) {
                    orphaned.forEach { it.held = true }
                    saveLinks()
                }
                links.toList()
            }
            val library = directory.listFiles { file -> file.extension.equals("pdf", ignoreCase = true) }
            Listing(library?.map { describe(it, null) }, opened.map { describe(workingFile(it), it.location, it.held) })
        }
        items = scanned.library.orEmpty() + scanned.opened
        loaded = true
        // A pin goes with its file: removed from the list, deleted, or its link dropped. Not when the library
        // folder could not be read this time: that would unpin every library document.
        if (scanned.library != null) {
            val present = items.mapNotNull { key(it.file) }.toSet()
            val kept = pins.filter { it in present }
            if (kept != pins) {
                pins = kept
                withContext(Dispatchers.IO) { savePins() }
            }
            if (lastPages.keys.retainAll(present)) withContext(Dispatchers.IO) { savePages() }
        }
    }

    private class Listing(val library: List<PdfItem>?, val opened: List<PdfItem>)

    // Pins -------------------------------------------------------------------------------------

    private fun key(file: File): String? = when {
        file.parentFile == directory -> "doc:${file.name}"
        file.parentFile?.parentFile == openedDirectory -> "link:${file.parentFile!!.name}"
        else -> null
    }

    suspend fun pin(item: PdfItem) {
        val key = key(item.file) ?: return
        pins = pins - key + key
        withContext(Dispatchers.IO) { savePins() }
    }

    suspend fun unpin(item: PdfItem) {
        val key = key(item.file) ?: return
        pins = pins - key
        withContext(Dispatchers.IO) { savePins() }
    }

    /** The pinned documents in the list, in the order they were pinned. */
    fun pinned(from: List<PdfItem> = items): List<PdfItem> = pins.mapNotNull { key -> from.firstOrNull { key(it.file) == key } }

    private fun loadPins(): List<String> = runCatching {
        val saved = JSONArray(pinsFile.readText())
        (0 until saved.length()).map { saved.getString(it) }
    }.getOrDefault(emptyList())

    private fun savePins() {
        val draft = File(pinsFile.parentFile, pinsFile.name + ".new")
        draft.writeText(JSONArray(pins).toString())
        draft.renameTo(pinsFile)
    }

    // The page last read ------------------------------------------------------------------------

    /** The page (from 0) [file] was last read at. */
    fun lastPage(file: File): Int = key(file)?.let { lastPages[it] } ?: 0

    suspend fun rememberPage(file: File, page: Int) {
        val key = key(file) ?: return
        if (lastPage(file) == page) return
        if (page > 0) lastPages[key] = page else lastPages.remove(key)
        withContext(Dispatchers.IO) { savePages() }
    }

    @Synchronized
    private fun savePages() {
        val draft = File(pagesFile.parentFile, pagesFile.name + ".new")
        draft.writeText(JSONObject(lastPages.toMap()).toString())
        draft.renameTo(pagesFile)
    }

    private class Described(val modified: Long, val size: Long, val pages: Int, val locked: Boolean)

    // The list is read again after every change; only files that changed are opened for it.
    private val described = java.util.concurrent.ConcurrentHashMap<String, Described>()

    private fun describe(file: File, location: String?, unsaved: Boolean = false): PdfItem {
        val modified = file.lastModified()
        val size = file.length()
        described[file.path]?.takeIf { it.modified == modified && it.size == size && (it.pages > 0 || it.locked) }?.let { return PdfItem(file, it.pages, size, modified, it.locked, location, unsaved) }
        var pages = 0
        var locked = false
        try {
            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
                pdfRenderer(file, descriptor).use { pages = it.pageCount }
            }
        } catch (e: SecurityException) {
            locked = true
        } catch (e: Exception) {
            pages = 0
        } catch (e: OutOfMemoryError) {
            pages = 0 // one file must not keep the list from showing the others
        }
        described[file.path] = Described(modified, size, pages, locked)
        return PdfItem(file, pages, size, modified, locked, location, unsaved)
    }

    // Files opened in place ------------------------------------------------------------------

    /**
     * Opens PDFs where they live, without copying them into the library: each is listed with its
     * location and every change is written back to it. A file that can't be kept that way (a
     * one-time hand-over, or one its app doesn't let others change) is copied into the library
     * instead, as [import] does. Returns where each one can be read.
     */
    suspend fun open(uris: List<Uri>, skipped: MutableList<Skipped>? = null): List<File> = open(uris, skipped, copyHandovers = true)

    /**
     * Opens one PDF where it lives for a tool that changes the real file (Password-protect). A file that
     * can't be kept and written where it is (a one-time hand-over, or one its app doesn't let others
     * change) is refused rather than copied: changing a copy would leave the real file as it was.
     */
    suspend fun openForChange(uri: Uri): File {
        val skipped = mutableListOf<Skipped>()
        return open(listOf(uri), skipped, copyHandovers = false).firstOrNull()
            ?: throw PdfException(if (skipped.isEmpty()) "PDFoundry can't change this file where it is." else if (skipped.first() == Skipped.NotPdf) "That file isn't a PDF." else "That file couldn't be read.")
    }

    private suspend fun open(uris: List<Uri>, skipped: MutableList<Skipped>?, copyHandovers: Boolean): List<File> {
        val handovers = mutableListOf<Uri>()
        val opened = withContext(Dispatchers.IO) {
            gate.withLock {
                loadLinks()
                uris.mapNotNull { uri ->
                    links.firstOrNull { it.uri == uri }?.let { known ->
                        update(known)
                        return@mapNotNull workingFile(known)
                    }
                    if (!outside.keep(uri)) {
                        handovers += uri
                        return@mapNotNull null
                    }
                    val name = sanitized(outside.name(uri) ?: "").ifEmpty { "Untitled" }
                    val link = Link(java.util.UUID.randomUUID().toString(), uri, name, outside.location(uri), outside.stamp(uri) ?: Stamp(0, -1))
                    val file = workingFile(link)
                    file.parentFile?.mkdirs()
                    val arrived = outside.read(uri, file)
                    if (arrived && isPdf(file)) {
                        link.hash = sha256(file)
                        links = links + link
                        saveLinks()
                        file
                    } else {
                        skipped?.add(if (arrived) Skipped.NotPdf else Skipped.Unreadable)
                        file.parentFile?.deleteRecursively()
                        outside.release(uri)
                        null
                    }
                }
            }
        }
        val copied = if (handovers.isEmpty() || !copyHandovers) emptyList() else receive(handovers, skipped)
        refresh()
        return (opened + copied).distinct()
    }

    /**
     * Makes the working copy of a file opened in place match the real file again. False when the
     * real file can't be reached right now; the copy then shows it as last seen.
     */
    suspend fun sync(file: File): Boolean = withContext(Dispatchers.IO) {
        gate.withLock { link(file)?.let { update(it) } ?: true }
    }

    /**
     * Writes a changed working copy back to the real file. Library documents need nothing (they are in
     * the app's private storage, where no other app can change them).
     *
     * Before writing, the real file is compared with how it was when last read or written: if another
     * app or device changed it (or it can't be reached), nothing is written and [SaveHeldException] says
     * why; the working copy keeps the changes. [replace] writes anyway (the user chose to replace the
     * other version).
     */
    suspend fun push(file: File, replace: Boolean = false) = withContext(Dispatchers.IO) {
        gate.withLock {
            val link = link(file) ?: return@withLock
            if (!replace) {
                val reason = check(link)
                saveLinks()
                if (reason != null) throw SaveHeldException(reason, heldMessage(link.name, reason))
            }
            val after = sha256(file)
            // Noted first, so a save that is cut short (the app is closed, storage runs out) can be told
            // apart later: finished (the file is [after]), never started ([before]), half-written (empty, or
            // the start of the bytes being written, kept beside the working copy until the outcome is known:
            // the reader may put the working copy back), or overtaken by another app (anything else).
            file.copyTo(pushingCopy(link), overwrite = true)
            link.before = link.hash ?: outside.hash(link.uri)
            link.after = after
            link.pushing = true
            saveLinks()
            outside.write(file, link.uri)
            written(link, after)
        }
    }

    private fun written(link: Link, hash: String) {
        pushingCopy(link).delete()
        link.pushing = false
        link.before = null
        link.after = null
        link.hash = hash
        link.held = false
        link.stale = false
        outside.stamp(link.uri)?.let { link.stamp = it }
        saveLinks()
    }

    /**
     * Compares the real file with the baseline, right before a write. Null when it is unchanged (a
     * matching date and size, or the same contents); a provider that reports no date is always read.
     */
    private fun check(link: Link): Held? {
        // Access taken away (the file was deleted, or its app removed): the edits can only be saved as a copy.
        if (link.uri !in outside.kept()) return Held.Unreachable
        val stamp = outside.stamp(link.uri) ?: return Held.Unreachable
        if (link.stale) return Held.Changed
        if (link.pushing) {
            // Left by an older version, which kept no hashes: its rule was to write the working copy again.
            if (link.after == null) return null
            return when (interrupted(link)) {
                Interrupted.Finished -> {
                    finished(link, stamp)
                    null
                }
                Interrupted.NeverStarted -> {
                    link.pushing = false
                    link.before = null
                    link.after = null
                    link.stamp = stamp
                    pushingCopy(link).delete()
                    null
                }
                // Our own half-written file: written over now.
                Interrupted.HalfWritten -> null
                Interrupted.Changed -> Held.Changed
                Interrupted.Unreachable -> Held.Unreachable
            }
        }
        val baseline = link.hash ?: return Held.Changed
        if (stamp == link.stamp && stamp.modified != 0L) return null
        val now = outside.hash(link.uri) ?: return Held.Unreachable
        if (now != baseline) return Held.Changed
        link.stamp = stamp
        return null
    }

    /** Where the bytes of a save in progress are kept, beside the working copy (no document name starts with a dot). */
    private fun pushingCopy(link: Link) = File(openedDirectory, "${link.id}/.pushing.pdf")

    /**
     * After a save that was started and not seen to finish: what the real file says happened. Half-written
     * means empty, or a strict start of the bytes that were being written; anything else that is neither
     * version is another app's. A file that can't be read is out of reach, never taken for half-written.
     */
    private fun interrupted(link: Link): Interrupted {
        val now = outside.hash(link.uri) ?: return Interrupted.Unreachable
        if (now == link.after) return Interrupted.Finished
        if (now == link.before) return Interrupted.NeverStarted
        val probe = workingFile(link).temporary()
        return try {
            if (!outside.read(link.uri, probe)) Interrupted.Unreachable
            else if (probe.length() == 0L || isStrictPrefix(probe, pushingCopy(link))) Interrupted.HalfWritten
            else Interrupted.Changed
        } catch (e: Exception) {
            Interrupted.Unreachable
        } finally {
            probe.delete()
        }
    }

    /** The save finished; only the note that it did was lost. */
    private fun finished(link: Link, stamp: Stamp) {
        link.pushing = false
        link.hash = link.after
        link.before = null
        link.after = null
        link.stamp = stamp
        pushingCopy(link).delete()
    }

    /** Remembers that the working copy holds changes the real file doesn't have, until they are written, reloaded or saved as a copy. */
    suspend fun hold(file: File) = withContext(Dispatchers.IO) {
        gate.withLock {
            val link = link(file) ?: return@withLock
            link.held = true
            saveLinks()
        }
    }

    suspend fun isHeld(file: File): Boolean = withContext(Dispatchers.IO) { gate.withLock { link(file)?.held ?: false } }

    /** Whether a save to the real file would go through now: null when it would, else why not. */
    suspend fun check(file: File): Held? = withContext(Dispatchers.IO) {
        gate.withLock {
            val link = link(file) ?: return@withLock null
            check(link).also { saveLinks() }
        }
    }

    /**
     * Replaces the working copy with the real file as it is now (the user chose to discard the changes
     * kept in the app). False when the real file can't be reached or isn't a whole PDF.
     */
    suspend fun reload(file: File): Boolean = withContext(Dispatchers.IO) {
        gate.withLock {
            val link = link(file) ?: return@withLock true
            val stamp = outside.stamp(link.uri) ?: return@withLock false
            val incoming = file.temporary()
            try {
                if (!outside.read(link.uri, incoming) || !isPdf(incoming)) return@withLock false
                val hash = sha256(incoming)
                if (!incoming.renameTo(file)) return@withLock false
                link.hash = hash
            } finally {
                incoming.delete()
            }
            link.stamp = stamp
            link.pushing = false
            link.before = null
            link.after = null
            link.held = false
            link.stale = false
            pushingCopy(link).delete()
            saveLinks()
            true
        }
    }

    /**
     * After the changes kept for [file] were saved as a copy: the listed file goes back to the real
     * file's contents, now or (when it can't be reached) the next time it is read.
     */
    suspend fun letGo(file: File) {
        if (reload(file)) return
        withContext(Dispatchers.IO) {
            gate.withLock {
                val link = link(file) ?: return@withLock
                link.held = false
                link.stale = true
                link.stamp = Stamp(0, -1)
                saveLinks()
            }
        }
    }

    /** Copies a file opened in place into the library, where it can be renamed and edited freely. */
    suspend fun saveCopy(file: File): File {
        val copy = withContext(Dispatchers.IO) { file.copyTo(uniqueFile(file.nameWithoutExtension)) }
        refresh()
        return copy
    }

    fun location(file: File): String? = items.firstOrNull { it.file == file }?.location

    private fun update(link: Link): Boolean {
        val stamp = outside.stamp(link.uri) ?: return false
        val file = workingFile(link)
        // Changes not yet written are never replaced from here: the reader asks the user what to do.
        // Only a file that our own save left cut off is finished, or it would stay unreadable until then.
        if (link.held && file.exists()) {
            if (!link.pushing || link.after == null || interrupted(link) != Interrupted.HalfWritten) return true
            return finishSave(link, file)
        }
        if (link.pushing && file.exists()) {
            if (link.after == null) {
                // Left by an older version, which kept no hashes: finish the save from the working copy.
                return finishSave(link, file)
            }
            when (interrupted(link)) {
                Interrupted.Finished -> {
                    val hash = link.after
                    finished(link, stamp)
                    saveLinks()
                    // The reader may have gone back to the version before it (it was told the save failed).
                    if (!file.exists() || sha256(file) != hash) replaceWorkingCopy(link, stamp)
                    return true
                }
                // The write never reached the file, or left it half-written: write the working copy.
                Interrupted.NeverStarted, Interrupted.HalfWritten -> return finishSave(link, file)
                // Another app wrote its own version meanwhile: keep the working copy, write nothing.
                Interrupted.Changed -> {
                    link.pushing = false
                    link.before = null
                    link.after = null
                    link.held = true
                    pushingCopy(link).delete()
                    saveLinks()
                    return true
                }
                Interrupted.Unreachable -> return false
            }
        }
        if (!link.stale && stamp == link.stamp && stamp.modified != 0L && file.exists()) {
            if (link.hash == null) {
                link.hash = sha256(file)
                saveLinks()
            }
            return true
        }
        // A file whose app reports no date is copied again every time, to be safe.
        return replaceWorkingCopy(link, stamp)
    }

    /**
     * Writes the working copy over a file that our own save did not finish. Noted step by step, as [push] does: when
     * this write is cut short too, what is there is still known as ours, never taken for another app's version.
     */
    private fun finishSave(link: Link, file: File): Boolean {
        val draft = file.temporary()
        return try {
            link.before = outside.hash(link.uri) ?: return false
            saveLinks()
            val after = sha256(file)
            file.copyTo(draft, overwrite = true)
            if (!draft.renameTo(pushingCopy(link))) return false
            link.after = after
            link.pushing = true
            saveLinks()
            outside.write(file, link.uri)
            written(link, after)
            true
        } catch (e: Exception) {
            false
        } finally {
            draft.delete()
        }
    }

    /** The working copy is replaced only by a whole PDF. */
    private fun replaceWorkingCopy(link: Link, stamp: Stamp): Boolean {
        val file = workingFile(link)
        val incoming = file.temporary()
        try {
            if (!outside.read(link.uri, incoming) || !isPdf(incoming)) return false
            val hash = sha256(incoming)
            if (!incoming.renameTo(file)) return false
            link.hash = hash
        } finally {
            incoming.delete()
        }
        link.stamp = stamp
        link.stale = false
        saveLinks()
        return true
    }

    private fun workingFile(link: Link) = File(openedDirectory, "${link.id}/${link.name}.pdf")

    private fun link(file: File): Link? {
        loadLinks()
        return links.firstOrNull { workingFile(it) == file }
    }

    /** Forgets a file opened in place. The real file is not touched. */
    private fun drop(link: Link) {
        outside.release(link.uri)
        File(openedDirectory, link.id).deleteRecursively()
        links = links - link
        saveLinks()
    }

    private fun loadLinks() {
        if (linksLoaded) return
        linksLoaded = true
        var upgraded = false
        links = runCatching {
            val saved = JSONArray(linksFile.readText())
            (0 until saved.length()).map { index ->
                val entry = saved.getJSONObject(index)
                Link(entry.getString("id"), Uri.parse(entry.getString("uri")), entry.getString("name"), entry.getString("location"), Stamp(entry.getLong("modified"), entry.getLong("size"))).apply {
                    pushing = entry.optBoolean("pushing", false)
                    hash = entry.optString("hash", "").ifEmpty { null }
                    before = entry.optString("before", "").ifEmpty { null }
                    after = entry.optString("after", "").ifEmpty { null }
                    held = entry.optBoolean("held", false)
                    stale = entry.optBoolean("stale", false)
                    // Saved by an older version, which kept no hashes: the working copy matched the real
                    // file when it was last saved, so it is the baseline.
                    if (hash == null && !pushing && !held && !stale) {
                        hash = runCatching { sha256(workingFile(this)) }.getOrNull()
                        upgraded = upgraded || hash != null
                    }
                }
            }
        }.getOrDefault(emptyList())
        if (upgraded) runCatching { saveLinks() }
    }

    private fun saveLinks() {
        val saved = JSONArray()
        links.forEach { link ->
            saved.put(JSONObject().put("id", link.id).put("uri", link.uri.toString()).put("name", link.name).put("location", link.location).put("modified", link.stamp.modified).put("size", link.stamp.size).put("pushing", link.pushing)
                .put("hash", link.hash).put("before", link.before).put("after", link.after).put("held", link.held).put("stale", link.stale))
        }
        val draft = File(linksFile.parentFile, linksFile.name + ".new")
        draft.writeText(saved.toString())
        draft.renameTo(linksFile)
    }

    /** True when [part] is shorter than [whole] and holds exactly its first bytes. */
    private fun isStrictPrefix(part: File, whole: File): Boolean {
        if (!whole.exists() || part.length() >= whole.length()) return false
        part.inputStream().use { a ->
            whole.inputStream().use { b ->
                val x = ByteArray(64 * 1024)
                val y = ByteArray(64 * 1024)
                while (true) {
                    val read = a.read(x)
                    if (read < 0) return true
                    var filled = 0
                    while (filled < read) {
                        val more = b.read(y, filled, read - filled)
                        if (more < 0) return false
                        filled += more
                    }
                    for (index in 0 until read) if (x[index] != y[index]) return false
                }
            }
        }
    }

    /** "%PDF-" may come anywhere in the first 1024 bytes, as on the desktop: some programs write something before it. */
    private fun isPdf(file: File): Boolean {
        val head = ByteArray(1024)
        var filled = 0
        file.inputStream().use { stream ->
            while (filled < head.size) {
                val more = stream.read(head, filled, head.size - filled)
                if (more < 0) break
                filled += more
            }
        }
        return String(head, 0, filled, Charsets.ISO_8859_1).contains("%PDF-")
    }

    // ----------------------------------------------------------------------------------------

    fun sorted(sort: LibrarySort, query: String): List<PdfItem> {
        val filtered = if (query.isBlank()) items else items.filter { it.name.contains(query.trim(), ignoreCase = true) }
        return when (sort) {
            LibrarySort.Recent -> filtered.sortedByDescending { it.modified }
            LibrarySort.Name -> filtered.sortedBy { it.name.lowercase() }
            LibrarySort.Size -> filtered.sortedByDescending { it.size }
        }
    }

    fun file(name: String) = File(directory, "$name.pdf")

    /** A name not taken yet in the library: [rawName], shortened if it must be, then [suffix] (" (pages)", say). */
    fun uniqueFile(rawName: String, suffix: String = ""): File {
        val base = shortened(sanitized(rawName).ifEmpty { "Untitled" }, MAX_NAME_BYTES - suffix.length) + suffix
        var candidate = File(directory, "$base.pdf")
        var counter = 2
        while (candidate.exists()) {
            candidate = File(directory, "$base $counter.pdf")
            counter++
        }
        return candidate
    }

    /**
     * Brings PDFs picked or received from other apps into the library and returns where each one is.
     * A PDF that is already in the library with the same name and contents is not added again: its existing
     * document is returned. One with the same contents under another name is a document of its own, since
     * every change is saved at once and would otherwise land in the other one.
     */
    suspend fun import(uris: List<Uri>, nameOverride: String? = null, skipped: MutableList<Skipped>? = null): List<File> {
        val imported = withContext(Dispatchers.IO) {
            uris.mapNotNull { uri ->
                val name = nameOverride ?: outside.name(uri) ?: "Imported"
                val destination = uniqueFile(name)
                // Also "Report 2": the name it got when another "Report" was there first.
                val sameName = Regex(Regex.escape(sanitized(name).ifEmpty { "Untitled" }) + "( \\d+)?")
                try {
                    context.contentResolver.openInputStream(uri)?.use { input ->
                        destination.outputStream().use { input.copyTo(it) }
                    } ?: run {
                        skipped?.add(Skipped.Unreadable)
                        return@mapNotNull null
                    }
                    // Keep only real PDFs: the header must be present.
                    if (!isPdf(destination)) {
                        destination.delete()
                        skipped?.add(Skipped.NotPdf)
                        null
                    } else {
                        val twin = directory.listFiles()?.firstOrNull { it != destination && it.extension.equals("pdf", ignoreCase = true) && sameName.matches(it.nameWithoutExtension) && sameContents(it, destination) }
                        if (twin != null) {
                            destination.delete()
                            twin
                        } else {
                            destination
                        }
                    }
                } catch (e: Exception) {
                    destination.delete()
                    skipped?.add(Skipped.Unreadable)
                    null
                }
            }
        }
        refresh()
        return imported.distinct()
    }

    /** [import] for files another app handed over: each will say, when it is opened, that it is a copy. */
    suspend fun receive(uris: List<Uri>, skipped: MutableList<Skipped>? = null): List<File> =
        import(uris, skipped = skipped).onEach { copyNotices[it.path] = "“${it.nameWithoutExtension}” can't be changed where it is, so PDFoundry works on a copy in Documents." }

    /** One page per photo, read one at a time. [progress] gets the number of photos done, on a background thread. */
    suspend fun createFromImages(uris: List<Uri>, name: String, progress: (Int) -> Unit = {}): PhotosResult {
        val result = withContext(Dispatchers.IO) {
            val file = uniqueFile(name)
            try {
                val missing = PdfEngine.imagesToPdf(uris.size, file) { index ->
                    progress(index)
                    // Photos are far larger than a page needs; 2400 px on the long side prints cleanly.
                    SignatureImage.decode(context.contentResolver, uris[index], maxSide = 2400)
                }
                PhotosResult(file.takeIf { missing < uris.size }, missing, uris.size)
            } catch (e: Throwable) {
                file.delete()
                throw if (e is OutOfMemoryError) PdfException("There isn't enough memory for these photos. Try fewer at a time.") else e
            }
        }
        refresh()
        return result
    }

    /** Brings [items] up to date with [syncForReading], which may take long; returns those that could not be reached. */
    suspend fun fetch(items: List<PdfItem>): List<PdfItem> = items.filterNot { item ->
        try {
            syncForReading(item.file)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            false
        }
    }

    /**
     * Merges [sources] as [fetch] left them: the merged document says, once, which of them were [unreached]. The
     * originals go only once the merged document is there with every page; when it fails, nothing is deleted.
     */
    suspend fun merge(sources: List<PdfItem>, name: String, deleteOriginals: Boolean, unreached: List<PdfItem> = emptyList()): File {
        sources.forEach { saved(it.file) }
        val destination = withContext(Dispatchers.IO) {
            uniqueFile(name).also { target ->
                PdfEngine.merge(sources.map { it.file }, target)
                // Files opened in place belong to another location: they are never deleted from here.
                if (deleteOriginals) sources.filter { !it.inPlace }.forEach { it.file.delete() }
            }
        }
        if (unreached.isNotEmpty()) copyNotices[destination.path] = lastSeenMessage(unreached.map { it.name })
        refresh()
        return destination
    }

    /**
     * From the reader's page organizer. With [password] (a protected document), the new file keeps it. The
     * unlocked copy such a document is read from has no name of its own: [baseName] is the document's.
     */
    suspend fun extract(source: File, pages: List<Int>, password: String? = null, baseName: String = source.nameWithoutExtension): File {
        val destination = withContext(Dispatchers.IO) {
            uniqueFile(baseName, " extract").also { PdfEngine.extract(source, pages, it, password) }
        }
        refresh()
        return destination
    }

    /**
     * Before a tool reads a file opened in place: brings its working copy up to date with the real file
     * if another app changed it, so the pages shown are the pages used. Only ever reads the real file,
     * and never while a save to it is unfinished (the real file may be half-written: the working copy
     * is the truth then, and finishing the save is left to the reader). The download happens without
     * holding the store's lock. False when the real file can't be reached; the working copy is then
     * used as last seen. Library documents and temporary copies need nothing.
     */
    suspend fun syncForReading(file: File): Boolean {
        saved(file)
        return bringUpToDate(file)
    }

    private suspend fun bringUpToDate(file: File): Boolean = withContext(Dispatchers.IO) {
        val (link, seen) = gate.withLock { link(file)?.let { it to it.stamp } } ?: return@withContext true
        if (link.pushing || link.held) return@withContext true
        val now = outside.stamp(link.uri) ?: return@withContext false
        if (!link.stale && now == seen && now.modified != 0L && file.exists()) return@withContext true
        val incoming = file.temporary()
        try {
            if (!outside.read(link.uri, incoming) || !isPdf(incoming)) return@withContext false
            val hash = sha256(incoming)
            gate.withLock {
                // Replaced only if nothing happened meanwhile (a save started, or the link was dropped).
                if (link.pushing || link.held || link !in links || link.stamp != seen) return@withLock true
                if (!incoming.renameTo(file)) return@withLock false
                link.hash = hash
                link.stale = false
                link.stamp = now
                saveLinks()
                true
            }
        } finally {
            incoming.delete()
        }
    }

    /**
     * Extract Pages from the Tools tab: copies the chosen pages of [source] into a new library document,
     * "<name> (pages)". [source] is the file shown in the page picker: a library document, the working
     * copy of a file opened in place (brought up to date by [syncForReading] first), or a temporary copy.
     * It is only read. A protected source is opened with [password] and the new document keeps it.
     */
    suspend fun extractPages(source: File, pages: List<Int>, password: String? = null): File {
        val destination = withContext(Dispatchers.IO) {
            uniqueFile(source.nameWithoutExtension, " (pages)").also { PdfEngine.extract(source, pages, it, password) }
        }
        refresh()
        return destination
    }

    /**
     * Split PDF from the Tools tab: each of [parts] (0-based pages) becomes a new library document,
     * "<name> (part 1)", "(part 2)"… [source] is read the same way as for [extractPages] and never
     * written. A protected source is opened with [password] and every part keeps it.
     */
    suspend fun split(source: File, parts: List<List<Int>>, password: String?): List<File> {
        if (parts.isEmpty()) throw PdfException("There are no pages to save.")
        val made = withContext(Dispatchers.IO) {
            val destinations = mutableListOf<File>()
            try {
                parts.indices.forEach { index ->
                    // Reserved one by one, so two parts never get the same name.
                    destinations += uniqueFile(source.nameWithoutExtension, " (part ${index + 1})").also { it.createNewFile() }
                }
                PdfEngine.split(source, parts, destinations, password)
            } catch (e: Exception) {
                destinations.forEach { it.delete() }
                throw e
            }
            destinations.toList()
        }
        refresh()
        return made
    }

    /**
     * Compress from the Tools tab: a smaller copy of [source], "<name> (compressed)", in the library.
     * Null when it would not be at least 5% smaller (nothing is kept then). [source] is only read; a
     * protected one is opened with [password] and the copy keeps it. Throws InterruptedException, and keeps
     * nothing, once [isCancelled].
     */
    suspend fun compress(source: File, level: CompressLevel, password: String?, baseName: String = source.nameWithoutExtension, isCancelled: () -> Boolean = { false }): File? {
        syncForReading(source)
        val made = withContext(Dispatchers.IO) {
            val destination = uniqueFile(baseName, " (compressed)")
            if (Compress.run(source, level, password, destination, isCancelled)) destination else null
        }
        if (made != null) refresh()
        return made
    }

    /**
     * Password-protect from the Tools tab: replaces [file] (a library document, or the working copy of a
     * file opened in place, whose real file is then written too) with its protected version. If saving
     * fails, the file keeps what it had. Refuses a file that is already protected.
     */
    suspend fun protect(file: File, password: String) {
        saveLock(file).withLock { withContext(Dispatchers.IO) {
            // A working copy that can't be brought up to date must not be written over newer content.
            if (!bringUpToDate(file)) throw PdfException("This file can't be reached right now, so it can't be protected. Try again when it can be opened.")
            if (PdfEngine.isProtected(file)) throw PdfException("This document is already protected with a password.")
            val before = File(context.cacheDir, "protect-${System.nanoTime()}.pdf")
            file.copyTo(before, overwrite = true)
            try {
                PdfEngine.protect(file, password, file)
                push(file)
            } catch (e: Exception) {
                before.copyTo(file, overwrite = true)
                throw e
            } finally {
                before.delete()
            }
        } }
        refresh()
    }

    /**
     * A private, temporary copy of a picked file, for a tool that uses it for one job only (Extract
     * Pages, Merge PDFs): the file is neither opened in place nor added to the library. Null when it
     * isn't a readable PDF. Remove it with [discardTemporary]; it is also removed if the caller is
     * cancelled while it is being copied, and any left over are cleared at [start].
     */
    suspend fun temporaryCopy(uri: Uri): File? {
        val name = sanitized(outside.name(uri) ?: "").ifEmpty { "Untitled" }
        val file = File(pickedDirectory, "${java.util.UUID.randomUUID()}/$name.pdf")
        try {
            val ok = withContext(Dispatchers.IO) {
                file.parentFile?.mkdirs()
                runCatching { outside.read(uri, file) && isPdf(file) }.getOrDefault(false)
            }
            if (ok) return file
            discardTemporary(file)
            return null
        } catch (e: kotlinx.coroutines.CancellationException) {
            discardTemporary(file)
            throw e
        }
    }

    fun discardTemporary(file: File) {
        val folder = file.parentFile ?: return
        if (folder.parentFile == pickedDirectory) folder.deleteRecursively()
    }

    /** A list entry for a file that is not in the list (a temporary copy), for the merge sheet. */
    suspend fun itemFor(file: File): PdfItem = withContext(Dispatchers.IO) { describe(file, null) }

    private val pickedDirectory get() = File(context.cacheDir, "picked")

    /** Temporary files a tool was using when the app was closed. */
    internal fun clearLeftovers() {
        pickedDirectory.deleteRecursively()
        // Unlocked copies of protected files, and the reader's undo copies (plain for a protected
        // document), left by an earlier run that ended without closing them. Anything made since this
        // process started belongs to a document open now and is kept.
        val started = System.currentTimeMillis() - (android.os.SystemClock.elapsedRealtime() - android.os.Process.getStartElapsedRealtime())
        listOf(unlockedDirectory(context), File(context.cacheDir, "undo")).forEach { folder ->
            folder.listFiles()?.filter { it.lastModified() < started }?.forEach { it.deleteRecursively() }
        }
        // What PdfBox was working with, and new versions of files not put in place, when the app was closed.
        // Either can hold a protected document's contents.
        val besideFiles = listOf(directory) + openedDirectory.listFiles().orEmpty()
        (context.cacheDir.listFiles { file -> file.name.startsWith("PDFBox") && file.extension == "tmp" }.orEmpty().toList() +
            besideFiles.flatMap { folder -> folder.listFiles { file -> file.extension in leftoverExtensions || file.name.startsWith(".probe-") }.orEmpty().toList() })
            .filter { it.lastModified() < started }.forEach { it.delete() }
        // Pictures made by Export as Images for sharing, and sheet previews, from an earlier run.
        listOf(File(context.cacheDir, "exports"), File(context.cacheDir, "preview")).forEach { it.deleteRecursively() }
        // Downloads made by an earlier version's Extract Pages.
        context.cacheDir.listFiles { file -> file.name.startsWith("extract-") && file.name.endsWith(".pdf") }?.forEach { it.delete() }
    }

    suspend fun rename(item: PdfItem, newName: String) {
        val clean = sanitized(newName)
        if (clean.isEmpty() || clean == item.name || item.inPlace) return
        saveLock(item.file).withLock { withContext(Dispatchers.IO) {
            val target = uniqueFile(clean)
            if (item.file.renameTo(target)) {
                // A pinned document stays pinned under its new name.
                val old = key(item.file)
                val new = key(target)
                if (old != null && new != null) lastPages.remove(old)?.let {
                    lastPages[new] = it
                    savePages()
                }
                if (old != null && new != null && old in pins) {
                    pins = pins.map { if (it == old) new else it }
                    savePins()
                }
            }
        } }
        refresh()
    }

    suspend fun duplicate(item: PdfItem) {
        saved(item.file)
        withContext(Dispatchers.IO) { item.file.copyTo(uniqueFile(item.name, " copy")) }
        refresh()
    }

    /** Deletes library documents. A file opened in place is only removed from the list: the real file stays. */
    suspend fun delete(targets: List<PdfItem>) {
        withContext(Dispatchers.IO) {
            targets.forEach { target ->
                // After a change still being saved, which would otherwise bring the file back.
                saveLock(target.file).withLock { gate.withLock { link(target.file)?.let { drop(it) } ?: target.file.delete() } }
            }
        }
        refresh()
    }

    companion object {
        /** After [syncForReading] could not reach the files called [names]: what was used instead. */
        fun lastSeenMessage(names: List<String>): String =
            if (names.size == 1) "“${names.first()}” can't be reached right now. It was used as last seen." else "${names.size} files can't be reached right now. They were used as last seen."

        /** The words for a save that was held, also used as the conflict dialog's title. */
        fun heldMessage(name: String, reason: Held): String = when (reason) {
            Held.Changed -> "“$name” was changed outside PDFoundry"
            Held.Unreachable -> "“$name” can't be reached right now."
        }

        /**
         * Where unprotected working copies of password-protected files live while they are open: the
         * app's private cache, never the library or the real file's location. Each is deleted on close.
         */
        fun unlockedDirectory(context: Context) = File(context.cacheDir, "unlocked")

        /** Names may be 255 bytes long; this leaves room for ".pdf" and what is added to tell files apart. */
        const val MAX_NAME_BYTES = 180

        /** Files next to a document while a new version of it is written, by this version and earlier ones. */
        private val leftoverExtensions = setOf("tmp", "swap", "part", "incoming", "unlocked", "plain")

        /** The start of [name] that fits in [bytes] bytes (UTF-8), cut between letters. */
        fun shortened(name: String, bytes: Int): String {
            var end = 0
            var size = 0
            while (end < name.length) {
                val next = name.offsetByCodePoints(end, 1)
                size += name.substring(end, next).toByteArray().size
                if (size > bytes) break
                end = next
            }
            return name.substring(0, end).trim()
        }

        /** A safe file name: no path separators, no leading dots, no ".pdf" suffix, not too long. */
        fun sanitized(name: String): String {
            var clean = name.replace('/', '-').replace('\\', '-').replace(':', '-').trim()
            if (clean.endsWith(".pdf", ignoreCase = true)) clean = clean.dropLast(4)
            return shortened(clean.trimStart('.').trim(), MAX_NAME_BYTES)
        }
    }
}

/**
 * An open PDF for display. PdfRenderer allows one page open at a time, so rendering is serialised. [known]
 * are the page sizes when the caller has them already (a change that left the pages alone); an empty list
 * leaves them out.
 */
class PdfSource(file: File, known: List<Size>? = null) : Closeable {
    private val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    // A file that can't be opened (password-protected, damaged) must not leave its descriptor open.
    private val renderer = try {
        pdfRenderer(file, descriptor)
    } catch (e: Throwable) {
        descriptor.close()
        throw e
    }
    private val mutex = Mutex()
    private var closed = false
    /** PdfRenderer draws no annotations: marks are drawn on top from their appearance streams. */
    private val marks = AnnotationLayer(file)

    val pageCount: Int = renderer.pageCount

    /** Page sizes in points, as displayed (rotation applied). */
    val sizes: List<Size> = known?.takeIf { it.isEmpty() || it.size == pageCount } ?: try {
        (0 until pageCount).map { index -> renderer.openPage(index).use { Size(it.width, it.height) } }
    } catch (e: Throwable) {
        marks.close()
        renderer.close()
        descriptor.close()
        throw e
    }

    /** True when the file is encrypted although it opened without a password: restrictions set by its author. */
    val restricted: Boolean = marks.encrypted

    /** False when the document's author does not let others copy its text. */
    val copyable: Boolean = marks.read { it.currentAccessPermission.canExtractContent() } ?: true

    /** The form fields, links and marks of the document, read from the one already loaded. */
    suspend fun fields(): List<FormField> = reading { PdfEngine.fields(it) }.orEmpty()
    suspend fun links(): Map<Int, List<PageLink>> = reading { Links.read(it) }.orEmpty()
    suspend fun marks(): Map<Int, List<MarkInfo>> = reading { PdfEngine.allMarks(it) }.orEmpty()

    private suspend fun <T> reading(block: (com.tom_roush.pdfbox.pdmodel.PDDocument) -> T): T? = withContext(Dispatchers.IO) {
        mutex.withLock { if (closed) null else runCatching { marks.read(block) }.getOrNull() }
    }

    /**
     * Page [index] as a picture [widthPx] wide; smaller when that would be more than [MAX_PIXELS] (a very
     * long page: Android refuses to draw pictures over 100 MB) or more than there is memory for.
     */
    suspend fun render(index: Int, widthPx: Int): Bitmap? = withContext(Dispatchers.Default) {
        mutex.withLock {
            if (closed || index !in 0 until pageCount || widthPx <= 0) return@withLock null
            renderer.openPage(index).use { page ->
                val aspect = page.height.toDouble() / page.width.coerceAtLeast(1)
                var width = minOf(widthPx.toDouble(), kotlin.math.sqrt(MAX_PIXELS / aspect.coerceAtLeast(1e-6)))
                var picture: Bitmap? = null
                while (picture == null && width >= 1) {
                    val bitmap = try {
                        Bitmap.createBitmap(width.toInt(), (width.toInt() * aspect).toInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888)
                    } catch (e: OutOfMemoryError) {
                        null
                    }
                    try {
                        if (bitmap != null) {
                            bitmap.eraseColor(Color.WHITE)
                            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                            marks.draw(index, bitmap)
                        }
                        picture = bitmap
                    } catch (e: OutOfMemoryError) {
                        bitmap?.recycle()
                    }
                    width /= 2
                }
                picture
            }
        }
    }

    override fun close() {
        // Waits for a render in progress, then releases the file.
        kotlinx.coroutines.runBlocking {
            mutex.withLock {
                if (!closed) {
                    closed = true
                    marks.close()
                    renderer.close()
                    descriptor.close()
                }
            }
        }
    }
}

/** The most pixels one page is drawn with: 48 MB in memory. */
private const val MAX_PIXELS = 12_000_000.0

/** First-page thumbnails for the library grid, cached by file and modification time. */
object Thumbnails {
    private val cache = object : LruCache<String, Bitmap>(24 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }

    suspend fun load(item: PdfItem, widthPx: Int): Bitmap? {
        val key = "${item.file.path}|${item.modified}|$widthPx"
        cache.get(key)?.let { return it }
        if (item.locked) return null
        return withContext(Dispatchers.IO) {
            runCatching { PdfSource(item.file, known = emptyList()).use { it.render(0, widthPx) } }.getOrNull()
        }?.also { cache.put(key, it) }
    }
}
