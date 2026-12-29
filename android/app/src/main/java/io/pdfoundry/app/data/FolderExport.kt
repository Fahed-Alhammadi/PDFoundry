package io.pdfoundry.app.data

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import java.io.File
import java.io.OutputStream

/** A folder the user picked, as Export as Images writes into it. [H] is how one new file in it is named. */
interface ImageFolder<H> {
    /** Creates a new, empty file, or null when the folder's app refuses. */
    fun create(name: String, mime: String): H?
    /** Opens [file] for writing, or null when it can't be. */
    fun open(file: H): OutputStream?
    /** Removes a file that could not be written completely. Failing to remove it is not an error. */
    fun delete(file: H)
}

/** What became of each picture: [failed] holds the positions (in the list given) of the ones not saved. [stopped]: cancelled before the last one. */
data class FolderExportResult(val saved: Int, val failed: List<Int>, val stopped: Boolean = false)

object FolderExport {
    /**
     * Writes [files] into [folder], one at a time, and reports which ones failed instead of skipping them silently.
     * A file that was created but could not be written completely is removed again, so the folder never keeps an
     * empty or half-written picture. [isCancelled] stops between two pictures; the ones saved so far stay.
     */
    fun <H> write(folder: ImageFolder<H>, files: List<File>, mime: String, isCancelled: () -> Boolean = { false }): FolderExportResult {
        var saved = 0
        val failed = mutableListOf<Int>()
        files.forEachIndexed { position, file ->
            if (isCancelled()) return FolderExportResult(saved, failed, stopped = true)
            val target = runCatching { folder.create(file.name, mime) }.getOrNull()
            if (target == null) {
                failed += position
                return@forEachIndexed
            }
            val written = runCatching {
                val out = folder.open(target) ?: return@runCatching false
                out.use { stream -> file.inputStream().use { it.copyTo(stream) } }
                true
            }.getOrDefault(false)
            if (written) saved++ else {
                runCatching { folder.delete(target) }
                failed += position
            }
        }
        return FolderExportResult(saved, failed)
    }

    /** What Cancel left in the folder: [saved] pictures. */
    fun stopped(saved: Int): String = "Export stopped. " + when (saved) {
        0 -> "No pictures were saved."
        1 -> "1 picture was already saved."
        else -> "$saved pictures were already saved."
    }

    /** "Saved 2 of 3 pictures. Page 2 couldn't be saved." [failedPages] are page numbers counted from 1. */
    fun summary(saved: Int, total: Int, failedPages: List<Int>): String {
        val done = if (total == 1) "Saved $saved of 1 picture." else "Saved $saved of $total pictures."
        val pages = failedPages.sorted()
        val which = when (pages.size) {
            0 -> return if (saved == 1) "Saved 1 picture." else "Saved $saved pictures."
            1 -> "Page ${pages[0]} couldn't be saved."
            else -> "Pages ${pages.dropLast(1).joinToString(", ")} and ${pages.last()} couldn't be saved."
        }
        return "$done $which"
    }
}

/** A folder picked in the system's folder picker (Storage Access Framework). */
class TreeImageFolder(private val resolver: ContentResolver, tree: Uri) : ImageFolder<Uri> {
    private val parent = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))

    // The provider adds " (1)" itself when the name is taken.
    override fun create(name: String, mime: String): Uri? = DocumentsContract.createDocument(resolver, parent, mime, name)
    override fun open(file: Uri): OutputStream? = resolver.openOutputStream(file)
    override fun delete(file: Uri) {
        DocumentsContract.deleteDocument(resolver, file)
    }
}
