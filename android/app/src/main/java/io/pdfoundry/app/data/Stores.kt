package io.pdfoundry.app.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File

class SavedSignature(val file: File, val image: Bitmap)

/**
 * Signatures the user has drawn, kept as transparent PNGs in the app's private storage. Initials are a
 * second store of the same kind in their own folder ("initials"), so the two lists never mix.
 * [add], [delete] and [load] read and write files: call them off the main thread.
 */
class SignatureStore(context: Context, folder: String = "signatures", root: File = context.filesDir, loadNow: Boolean = true) {
    private val directory = File(root, folder).apply { mkdirs() }

    var signatures by mutableStateOf<List<SavedSignature>>(emptyList())
        private set

    /** The one deleted last, until [forgetDeleted]: [undoDelete] brings it back. */
    var deleted by mutableStateOf<SavedSignature?>(null)
        private set

    init {
        if (loadNow) load()
    }

    @Synchronized
    fun add(image: Bitmap) {
        val file = File(directory, "${System.currentTimeMillis()}.png")
        runCatching { file.outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) } }
        load()
    }

    @Synchronized
    fun delete(signature: SavedSignature) {
        forgetDeleted()
        // Set aside, not listed any more, for Undo.
        if (signature.file.renameTo(aside(signature))) deleted = signature else signature.file.delete()
        load()
    }

    @Synchronized
    fun undoDelete() {
        val signature = deleted ?: return
        aside(signature).renameTo(signature.file)
        deleted = null
        load()
    }

    /** Deletes the signature set aside for Undo for good, and any the app left behind when it was closed. */
    @Synchronized
    fun forgetDeleted() {
        directory.listFiles { file -> file.extension == "deleted" }?.forEach { it.delete() }
        deleted = null
    }

    private fun aside(signature: SavedSignature) = File(directory, "${signature.file.name}.deleted")

    @Synchronized
    fun load() {
        signatures = directory.listFiles { file -> file.extension == "png" }.orEmpty()
            .sortedByDescending { it.name }
            .mapNotNull { file -> BitmapFactory.decodeFile(file.path)?.let { SavedSignature(file, it) } }
    }
}

enum class Appearance(val title: String) { System("System"), Light("Light"), Dark("Dark") }

/** The few preferences the app has. Changes apply immediately. */
class Settings(context: Context) {
    private val preferences = context.getSharedPreferences("settings", Context.MODE_PRIVATE)

    var appearance by mutableStateOf(Appearance.entries.getOrElse(preferences.getInt("appearance", 0)) { Appearance.System })
        private set
    /** The highlight colour used last, by its place among the colours. */
    var highlight by mutableStateOf(preferences.getInt("highlight", 0))
        private set
    /** The colour shapes were drawn in last, by its place among the colours. */
    var shapeColor by mutableStateOf(preferences.getInt("shapeColor", 0))
        private set
    var sort by mutableStateOf(LibrarySort.entries.getOrElse(preferences.getInt("sort", 0)) { LibrarySort.Recent })
        private set

    fun update(value: Appearance) {
        appearance = value
        preferences.edit().putInt("appearance", value.ordinal).apply()
    }

    fun updateHighlight(value: Int) {
        highlight = value
        preferences.edit().putInt("highlight", value).apply()
    }

    fun updateShapeColor(value: Int) {
        shapeColor = value
        preferences.edit().putInt("shapeColor", value).apply()
    }

    fun update(value: LibrarySort) {
        sort = value
        preferences.edit().putInt("sort", value.ordinal).apply()
    }
}

object AppInfo {
    const val NAME = "PDFoundry"
    const val HELP = "https://github.com/Fahed-Alhammadi/PDFoundry#readme"
    const val FEEDBACK = "https://github.com/Fahed-Alhammadi/PDFoundry/issues"
    const val WEBSITE = "https://fahed-alhammadi.github.io/PDFoundry/"
    const val PRIVACY = "https://fahed-alhammadi.github.io/PDFoundry/privacy.html"
    const val PLAY_LISTING = "https://play.google.com/store/apps/details?id=io.pdfoundry.app"
    const val SOURCE = "https://github.com/Fahed-Alhammadi/PDFoundry"
}
