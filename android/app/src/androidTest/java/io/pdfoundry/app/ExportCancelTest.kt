package io.pdfoundry.app

import android.content.ContentProvider
import android.content.ContentResolver
import android.content.ContentValues
import android.content.ContextWrapper
import android.content.pm.ProviderInfo
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.ActivityResultRegistryOwner
import androidx.activity.result.contract.ActivityResultContract
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.core.app.ActivityOptionsCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.filters.SdkSuppress
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfItem
import io.pdfoundry.app.ui.ExportImagesSheet
import io.pdfoundry.app.ui.PickedDocument
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Export as Images › Save to Folder: Cancel, pressed in the real sheet while the pictures go into a slow folder. */
@RunWith(AndroidJUnit4::class)
@SdkSuppress(minSdkVersion = 29)
class ExportCancelTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    /** Another app's folder, which waits before it takes the second picture. */
    private class SlowFolder(val dir: File) : ContentProvider() {
        val second = CountDownLatch(1)
        val goOn = CountDownLatch(1)
        override fun onCreate() = true
        override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
            val name = extras!!.getString(DocumentsContract.Document.COLUMN_DISPLAY_NAME)!!
            return Bundle().apply { putParcelable("uri", DocumentsContract.buildDocumentUriUsingTree(tree, name)) }
        }
        override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
            if (dir.list()!!.size == 1) {
                second.countDown()
                goOn.await(60, TimeUnit.SECONDS)
            }
            return ParcelFileDescriptor.open(File(dir, DocumentsContract.getDocumentId(uri)), ParcelFileDescriptor.parseMode("w"))
        }
        override fun query(uri: Uri, projection: Array<String>?, selection: String?, args: Array<String>?, order: String?) = null
        override fun getType(uri: Uri) = null
        override fun insert(uri: Uri, values: ContentValues?) = null
        override fun delete(uri: Uri, selection: String?, args: Array<String>?) = 0
        override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<String>?) = 0
    }

    @Test
    fun cancelStopsWhilePicturesGoIntoTheFolder() {
        PdfEngine.init(context)
        val root = File(context.cacheDir, "export-cancel-${System.nanoTime()}")
        val folder = SlowFolder(File(root, "out").apply { mkdirs() })
        folder.attachInfo(context, ProviderInfo().apply { authority = tree.authority; exported = true })
        val resolver = ContentResolver.wrap(folder)
        val file = File(root, "Lease.pdf")
        PDDocument().use { document -> repeat(4) { document.addPage(PDPage()) }; document.save(file) }
        // The system's folder picker answers at once.
        val picker = object : ActivityResultRegistryOwner {
            override val activityResultRegistry = object : ActivityResultRegistry() {
                override fun <I, O> onLaunch(requestCode: Int, contract: ActivityResultContract<I, O>, input: I, options: ActivityOptionsCompat?) {
                    dispatchResult(requestCode, tree)
                }
            }
        }
        val messages = mutableListOf<String>()
        var shown by mutableStateOf(true)
        try {
            Screen {
                val real = LocalContext.current
                val wrapped = object : ContextWrapper(real) {
                    override fun getContentResolver(): ContentResolver = resolver
                }
                CompositionLocalProvider(LocalContext provides wrapped, LocalActivityResultRegistryOwner provides picker) {
                    if (shown) ExportImagesSheet(PickedDocument(PdfItem(file, pages = 4, size = 0, modified = 0, locked = false), temporary = false), null, onDismiss = { shown = false }, onMessage = { messages += it })
                }
            }.use { screen ->
                screen.tap("Save to Folder")
                assertTrue("the second picture is on its way", folder.second.await(60, TimeUnit.SECONDS))
                screen.tap("Cancel")
                folder.goOn.countDown()
                assertTrue("the sheet stays", screen.gone("Export as Images"))
                assertEquals(listOf("Export stopped. 2 pictures were already saved."), messages)
            }
            assertEquals(listOf("Lease page 1.png", "Lease page 2.png"), folder.dir.list()!!.sorted())
            assertEquals("the pictures made for it are gone", emptyList<String>(), File(context.cacheDir, "exports").list()!!.toList())
        } finally {
            folder.goOn.countDown()
            root.deleteRecursively()
        }
    }

    private companion object {
        val tree: Uri = DocumentsContract.buildTreeDocumentUri("io.pdfoundry.app.test.folder", "root")
    }
}
