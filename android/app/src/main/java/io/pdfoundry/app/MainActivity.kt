package io.pdfoundry.app

import io.pdfoundry.app.ui.CappedTextSize
import android.app.Activity
import android.app.Application
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.Process
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.window.Dialog
import androidx.core.content.IntentCompat
import androidx.core.view.WindowCompat
import io.pdfoundry.app.data.DocumentStore
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.PdfItem
import io.pdfoundry.app.data.Settings
import io.pdfoundry.app.data.SignatureStore
import io.pdfoundry.app.data.Skipped
import io.pdfoundry.app.ui.LibraryScreen
import io.pdfoundry.app.ui.MergeDialog
import io.pdfoundry.app.ui.MergeProgress
import io.pdfoundry.app.ui.PDFoundryTheme
import io.pdfoundry.app.ui.PhotosProgress
import io.pdfoundry.app.ui.ReaderScreen
import io.pdfoundry.app.ui.SettingsScreen
import io.pdfoundry.app.ui.ToolsScreen
import io.pdfoundry.app.ui.rememberLatest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File
import java.text.DateFormat
import java.util.Date

class PdfApp : Application() {
    lateinit var store: DocumentStore
        private set
    lateinit var signatures: SignatureStore
        private set
    lateinit var initials: SignatureStore
        private set
    lateinit var settings: Settings
        private set
    /** For work that must finish even if the screen that started it goes away (a merge or an extraction). */
    val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Main.immediate)

    override fun onCreate() {
        super.onCreate()
        PdfEngine.init(this)
        store = DocumentStore(this)
        // Their pictures are read in the background: many of them would hold up the start.
        signatures = SignatureStore(this, loadNow = false)
        initials = SignatureStore(this, "initials", loadNow = false)
        scope.launch(Dispatchers.IO) {
            for (saved in listOf(signatures, initials)) {
                saved.forgetDeleted()
                saved.load()
            }
        }
        settings = Settings(this)
    }
}

val Context.app: PdfApp get() = applicationContext as PdfApp

class MainActivity : ComponentActivity() {
    /** What another app handed over, waiting to be opened. */
    private var incoming by mutableStateOf<Incoming?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        // Behind the system bars, with the bars' colours in the theme: enableEdgeToEdge() sets them with calls that Android 15 deprecated.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) incoming = Incoming.passedOn(intent)
        setContent {
            PDFoundryTheme(app.settings.appearance) {
                AppRoot(incoming) { incoming = null }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        Incoming.passedOn(intent)?.let { incoming = it }
    }
}

/** Where other apps open and share files to: brings up the app's one screen with them, and shows nothing itself. */
class HandoverActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Incoming.from(intent)?.let { startActivity(it.passOn(this)) }
        finish()
    }
}

/** PDFs or photos from another app: opened with PDFoundry, or shared to it. */
internal data class Incoming(val uris: List<Uri>, val photos: Boolean) {
    /**
     * Brings the app's screen to the front, or starts it, with these files. Apart from them it is the intent of
     * the app icon: Android would otherwise open a second screen when the icon is tapped later.
     */
    fun passOn(context: Context): Intent {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER).setClass(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris)).putExtra(PHOTOS, photos)
        // Passing on access the app was not given is an error; such a file is reported when it can't be read.
        val readable = uris.filter { context.checkUriPermission(it, Process.myPid(), Process.myUid(), Intent.FLAG_GRANT_READ_URI_PERMISSION) == PackageManager.PERMISSION_GRANTED }
        if (readable.isNotEmpty()) {
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            intent.clipData = ClipData.newRawUri(null, readable.first()).apply { readable.drop(1).forEach { addItem(ClipData.Item(it)) } }
        }
        return intent
    }

    companion object {
        private const val PHOTOS = "io.pdfoundry.app.PHOTOS"

        /** What [passOn] put in [intent]; null when the app was only started, or came back from the list of recent apps with an old one. */
        fun passedOn(intent: Intent): Incoming? {
            if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return null
            val uris = IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java) ?: return null
            return Incoming(uris.toList(), photos = intent.getBooleanExtra(PHOTOS, false))
        }

        /** Null when [intent] is not about files (the app was only started). */
        fun from(intent: Intent?): Incoming? {
            val uris = when (intent?.action) {
                Intent.ACTION_VIEW -> listOfNotNull(intent.data)
                Intent.ACTION_SEND -> listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
                Intent.ACTION_SEND_MULTIPLE -> IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty().filterNotNull()
                else -> return null
            }
            return Incoming(uris.distinct(), photos = intent.type?.startsWith("image/") == true)
        }
    }
}

/** Why files handed over by another app were not opened, in words; null when all of them were. */
internal fun handoverProblem(skipped: List<Skipped>, count: Int): String? = when {
    count == 0 -> "The other app didn't hand over a file."
    skipped.isEmpty() -> null
    count == 1 -> if (skipped.first() == Skipped.NotPdf) "That file isn't a PDF." else "That file couldn't be read."
    skipped.size == count -> if (skipped.all { it == Skipped.NotPdf }) "Those files aren't PDFs." else "Those files couldn't be read."
    else -> "${skipped.size} of $count files couldn't be opened and ${if (skipped.size == 1) "was" else "were"} skipped."
}

@Composable
private fun AppRoot(incoming: Incoming?, onIncomingHandled: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val store = context.app.store
    val scope = rememberCoroutineScope()
    var tab by rememberSaveable { mutableIntStateOf(0) }
    /** The path of the document being read, if any. */
    var openDocument by rememberSaveable { mutableStateOf<String?>(null) }
    /** A tool to bring up on top of it (a Tools tile that works in the reader). */
    var openWith by rememberSaveable { mutableStateOf(io.pdfoundry.app.ui.ReaderStart.None) }

    /** Where each tab was left: its search, its place in the list. */
    val tabs = rememberSaveableStateHolder()

    LaunchedEffect(Unit) { store.start() }
    /** What went wrong with files from another app, shown over whatever is on screen. */
    var problem by remember { mutableStateOf<String?>(null) }
    var receiving by remember { mutableStateOf(false) }
    /** Photos done and to do, while shared photos become a PDF. */
    var photosDone by remember { mutableStateOf<Pair<Int, Int>?>(null) }
    /** Several PDFs that were shared together: they are in the list now, and can be merged. */
    var mergeOffer by remember { mutableStateOf<List<PdfItem>>(emptyList()) }
    /** How many documents are being merged right now; 0 for none. */
    var merging by remember { mutableIntStateOf(0) }
    val latest = rememberLatest(store)

    /** The open document has a drawing or redaction boxes that are not on the page yet. */
    var unfinished by remember { mutableStateOf(false) }
    /** What to go on with once the user agrees to lose them. */
    var leaving by remember { mutableStateOf<(() -> Unit)?>(null) }

    fun leaveReader(goOn: () -> Unit) {
        if (unfinished) leaving = goOn else goOn()
    }

    fun show(file: File) = leaveReader {
        tab = 0
        openWith = io.pdfoundry.app.ui.ReaderStart.None
        openDocument = file.path
    }

    LaunchedEffect(incoming) {
        if (incoming == null) return@LaunchedEffect
        // Only when it takes a moment.
        val wait = launch {
            delay(400)
            receiving = true
        }
        try {
            if (incoming.photos && incoming.uris.isNotEmpty()) {
                val made = store.createFromImages(incoming.uris, "Photos ${DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date())}") { photosDone = it to incoming.uris.size }
                made.file?.let { show(it) }
                problem = made.problem
            } else {
                val skipped = mutableListOf<Skipped>()
                val received = store.receive(incoming.uris, skipped)
                problem = handoverProblem(skipped, incoming.uris.size)
                if (received.size == 1) show(received.first()) else if (received.isNotEmpty()) leaveReader {
                    tab = 0
                    openDocument = null
                    mergeOffer = received.mapNotNull { file -> store.items.firstOrNull { it.file == file && !it.locked } }.takeIf { it.size > 1 }.orEmpty()
                }
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            problem = e.message ?: "Something went wrong."
        } finally {
            wait.cancel()
            photosDone = null
            receiving = false
        }
        onIncomingHandled()
    }

    val photos = photosDone
    if (photos != null) PhotosProgress(photos.first, photos.second) else if (receiving) Dialog(onDismissRequest = { }) { CircularProgressIndicator() }
    problem?.let {
        AlertDialog(
            onDismissRequest = { problem = null },
            text = { Text(it) },
            confirmButton = { TextButton(onClick = { problem = null }) { Text("OK") } }
        )
    }
    val goOn = leaving
    if (goOn != null && problem == null) {
        AlertDialog(
            onDismissRequest = { leaving = null },
            title = { Text("Leave this document?") },
            text = { Text("What you drew or marked is not on the page yet and will be lost. What you just opened is in Documents either way.") },
            confirmButton = { TextButton(onClick = { leaving = null; goOn() }) { Text("Leave", color = MaterialTheme.colorScheme.error) } },
            dismissButton = { TextButton(onClick = { leaving = null }) { Text("Stay") } }
        )
    }
    if (mergeOffer.isNotEmpty() && problem == null) {
        MergeDialog(mergeOffer, onDismiss = { mergeOffer = emptyList() }) { ordered, name, deleteOriginals ->
            mergeOffer = emptyList()
            latest.fetch(ordered) { unreached ->
                merging = ordered.size
                context.app.scope.launch {
                    try {
                        show(store.merge(ordered, name, deleteOriginals, unreached))
                    } catch (e: Exception) {
                        problem = e.message ?: "Something went wrong."
                    } finally {
                        merging = 0
                    }
                }
            }
        }
    }
    if (merging > 0) MergeProgress(merging)

    val open = openDocument
    if (open != null) {
        val close = {
            openDocument = null
            openWith = io.pdfoundry.app.ui.ReaderStart.None
            scope.launch { store.refresh() }
            Unit
        }
        BackHandler(onBack = close)
        // Everything on the reader's screen belongs to one document.
        key(open) {
            ReaderScreen(file = File(open), onBack = close, start = openWith, onOpenFile = {
                openWith = io.pdfoundry.app.ui.ReaderStart.None
                openDocument = it.path
            }, onUnfinished = { unfinished = it })
        }
        return
    }

    // Back goes to Documents first; what a tab has open itself goes before that.
    BackHandler(enabled = tab != 0) { tab = 0 }

    Scaffold(
        bottomBar = {
            NavigationBar {
                NavigationBarItem(selected = tab == 0, onClick = { tab = 0 }, icon = { Icon(Icons.Filled.Description, null) }, label = { CappedTextSize { Text("Documents") } })
                NavigationBarItem(selected = tab == 1, onClick = { tab = 1 }, icon = { Icon(Icons.Filled.GridView, null) }, label = { CappedTextSize { Text("Tools") } })
                NavigationBarItem(selected = tab == 2, onClick = { tab = 2 }, icon = { Icon(Icons.Filled.Settings, null) }, label = { CappedTextSize { Text("Settings") } })
            }
        }
    ) { padding ->
        val direction = LocalLayoutDirection.current
        // Not the top: each tab has its own bar there. On a phone held sideways the navigation buttons and the camera are at the sides.
        val room = PaddingValues(start = padding.calculateStartPadding(direction), end = padding.calculateEndPadding(direction), bottom = padding.calculateBottomPadding())
        Box(Modifier.padding(room).consumeWindowInsets(room)) {
            tabs.SaveableStateProvider(tab) {
                when (tab) {
                    0 -> LibraryScreen(onOpen = { openDocument = it.file.path })
                    1 -> ToolsScreen(onOpen = { openDocument = it.file.path }, onOpenWith = { item, start ->
                        openWith = start
                        openDocument = item.file.path
                    })
                    else -> SettingsScreen()
                }
            }
        }
    }
}
