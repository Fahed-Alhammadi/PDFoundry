package io.pdfoundry.app.ui

import kotlinx.coroutines.withTimeoutOrNull
import android.app.Activity
import android.graphics.Bitmap
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.selection.toggleable
import androidx.compose.ui.semantics.Role
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.ui.semantics.heading
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.MergeType
import androidx.compose.material.icons.automirrored.filled.Sort
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.DocumentScanner
import androidx.compose.material.icons.filled.FolderOpen
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.google.mlkit.vision.documentscanner.GmsDocumentScannerOptions
import com.google.mlkit.vision.documentscanner.GmsDocumentScanning
import com.google.mlkit.vision.documentscanner.GmsDocumentScanningResult
import io.pdfoundry.app.app
import io.pdfoundry.app.data.DocumentStore
import io.pdfoundry.app.data.LibrarySort
import io.pdfoundry.app.data.PdfItem
import io.pdfoundry.app.data.Skipped
import io.pdfoundry.app.data.Thumbnails
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import java.io.File
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import java.text.DateFormat
import java.util.Date

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun LibraryScreen(onOpen: (PdfItem) -> Unit) {
    val context = LocalContext.current
    val store = context.app.store
    val settings = context.app.settings
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }

    // Still there after a document was open, or another tab.
    var query by rememberSaveable { mutableStateOf("") }
    var searching by rememberSaveable { mutableStateOf(false) }
    val searchField = remember { FocusRequester() }
    /** The search was just opened: the keyboard comes up, which it should not on coming back to it. */
    var typing by remember { mutableStateOf(false) }
    var selection by remember { mutableStateOf(setOf<String>()) }
    var selecting by remember { mutableStateOf(false) }
    var addMenu by remember { mutableStateOf(false) }
    var sortMenu by remember { mutableStateOf(false) }
    var renameTarget by remember { mutableStateOf<PdfItem?>(null) }
    var deleteTargets by remember { mutableStateOf<List<PdfItem>>(emptyList()) }
    var mergeTargets by remember { mutableStateOf<List<PdfItem>?>(null) }
    /** How many documents are being merged right now; 0 for none. */
    var merging by remember { mutableIntStateOf(0) }

    val sorted = store.sorted(settings.sort, query)
    // Pinned documents first, in the order they were pinned; the rest keep the chosen sort.
    val pinnedItems = store.pinned(sorted)
    val others = sorted.filterNot { it in pinnedItems }
    val visible = pinnedItems + others
    /** Where a document of [visible] sits in the grid, after the headings shown above it. */
    fun gridIndex(index: Int) = if (pinnedItems.isEmpty()) index else if (index < pinnedItems.size) index + 1 else index + 2
    val selected = visible.filter { it.file.path in selection }

    fun endSelection() {
        selecting = false
        selection = emptySet()
    }

    fun endSearch() {
        searching = false
        query = ""
    }

    /** Runs a library action and reports a failure in plain words. */
    fun perform(work: suspend () -> Unit) {
        scope.launch {
            try {
                work()
            } catch (e: Exception) {
                snackbar.showSnackbar(e.message ?: "Something went wrong.")
            }
        }
    }

    val latest = rememberLatest(store)

    /** Shares [items] once their last changes are saved, and as they are now if another app changed them. */
    fun share(items: List<PdfItem>) = latest.fetch(items) { unreached ->
        // A file that is gone would leave the list, and its last copy with it, before it is shared.
        if (unreached.isEmpty() && items.any { it.inPlace }) store.refresh()
        // Long: the share sheet lies over it at first.
        if (unreached.isNotEmpty()) scope.launch { snackbar.showSnackbar(DocumentStore.lastSeenMessage(unreached.map { it.name }), withDismissAction = true, duration = SnackbarDuration.Long) }
        context.sharePdfs(items.map { it.file })
    }

    fun saveCopy(item: PdfItem) = latest.fetch(listOf(item)) { unreached ->
        // In the app's scope: the copy is made even if this screen goes.
        context.app.scope.launch {
            val saved = runCatching { store.saveCopy(item.file) }
            perform {
                saved.getOrThrow()
                if (unreached.isNotEmpty()) snackbar.showSnackbar(DocumentStore.lastSeenMessage(listOf(item.name)))
            }
        }
    }

    // After files are added, the list scrolls to the first of them, wherever the sort puts it.
    val grid = rememberLazyGridState()
    var added by remember { mutableStateOf<List<File>>(emptyList()) }
    // One PDF picked with "Open PDF" opens straight away: landing back on the list looked as if nothing
    // had happened. Several picked files are only listed (and scrolled to).
    val actions = rememberDocumentActions(snackbar, onAdded = { added = it }, onPickedOne = { file ->
        withTimeoutOrNull(3000) { androidx.compose.runtime.snapshotFlow { store.items.firstOrNull { it.file == file } }.filterNotNull().first() }?.let(onOpen)
    })
    val currentVisible by androidx.compose.runtime.rememberUpdatedState(visible)
    LaunchedEffect(added) {
        if (added.isEmpty()) return@LaunchedEffect
        // Waits for the new cards to be in the list (it refreshes on its own), then scrolls once.
        val index = androidx.compose.runtime.snapshotFlow { scrollTarget(currentVisible, added) }.filterNotNull().first()
        grid.animateScrollToItem(gridIndex(index))
    }

    // After a pin, the list goes to the top, where the pin is: it would otherwise keep its place by the card
    // that was on top, leaving the new pin out of sight.
    var pinsAdded by remember { androidx.compose.runtime.mutableIntStateOf(0) }
    LaunchedEffect(pinsAdded) { if (pinsAdded > 0) grid.scrollToItem(0) }

    BackHandler(enabled = searching) { endSearch() }
    BackHandler(enabled = selecting) { endSelection() }

    AppScaffold(
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            if (selecting) {
                AppBar(
                    title = { Text(if (selection.isEmpty()) "Select documents" else "${selection.size} selected") },
                    navigationIcon = { IconButton(onClick = { endSelection() }) { Icon(Icons.Filled.Close, "Cancel selection") } },
                    actions = {
                        IconButton(onClick = { mergeTargets = selected }, enabled = selected.size >= 2) { Icon(Icons.AutoMirrored.Filled.MergeType, "Merge") }
                        IconButton(onClick = { share(selected) }, enabled = selected.isNotEmpty()) { Icon(Icons.Filled.Share, "Share") }
                        IconButton(onClick = { deleteTargets = selected }, enabled = selected.isNotEmpty()) { Icon(Icons.Filled.Delete, "Delete") }
                    }
                )
            } else {
                AppBar(
                    title = { Text("Documents", fontWeight = FontWeight.Bold) },
                    floating = false,
                    actions = {
                        IconButton(onClick = {
                            if (searching) endSearch() else {
                                searching = true
                                typing = true
                            }
                        }) { Icon(if (searching) Icons.Filled.Close else Icons.Filled.Search, if (searching) "Close search" else "Search documents") }
                        Box {
                            IconButton(onClick = { sortMenu = true }) { Icon(Icons.AutoMirrored.Filled.Sort, "Sort") }
                            DropdownMenu(expanded = sortMenu, onDismissRequest = { sortMenu = false }) {
                                LibrarySort.entries.forEach { option ->
                                    DropdownMenuItem(
                                        text = { Text(option.title) },
                                        onClick = { settings.update(option); sortMenu = false },
                                        trailingIcon = { if (settings.sort == option) Icon(Icons.Filled.CheckCircle, null, tint = MaterialTheme.colorScheme.primary) }
                                    )
                                }
                            }
                        }
                    }
                )
            }
        },
        floatingActionButton = {
            if (!selecting) Box {
                FloatingActionButton(onClick = { addMenu = true }, shape = RoundedCornerShape(20.dp), containerColor = Brand.EmberDeep, contentColor = Color.White) { Icon(Icons.Filled.Add, "Add a document") }
                DropdownMenu(expanded = addMenu, onDismissRequest = { addMenu = false }) {
                    DropdownMenuItem(text = { Text("Open PDF") }, leadingIcon = { Icon(Icons.Filled.FolderOpen, null) }, onClick = { addMenu = false; actions.openPdf() })
                    DropdownMenuItem(text = { Text("Scan document") }, leadingIcon = { Icon(Icons.Filled.DocumentScanner, null) }, onClick = { addMenu = false; actions.scan() })
                    DropdownMenuItem(text = { Text("Create from photos") }, leadingIcon = { Icon(Icons.Filled.PhotoLibrary, null) }, onClick = {
                        addMenu = false
                        actions.createFromPhotos()
                    })
                }
            }
        }
    ) { padding ->
        // The keyboard doesn't make the window smaller: without its padding the last results can't be scrolled above it.
        Column(Modifier.padding(top = padding.calculateTopPadding()).imePadding().fillMaxSize()) {
            if (searching && !selecting) {
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it },
                    placeholder = { Text("Search documents") },
                    singleLine = true,
                    shape = RoundedCornerShape(28.dp),
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp).focusRequester(searchField)
                )
                LaunchedEffect(Unit) {
                    if (typing) searchField.requestFocus()
                    typing = false
                }
            }
            when {
                !store.loaded -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                store.items.isEmpty() -> EmptyState(
                    title = "No documents",
                    body = "Open a PDF, scan paper with the camera, or build one from your photos.",
                    action = "Open PDF"
                ) { actions.openPdf() }
                visible.isEmpty() -> EmptyState("No results", "No document name contains “$query”.")
                else -> LazyVerticalGrid(
                    state = grid,
                    columns = GridCells.Adaptive(150.dp),
                    contentPadding = PaddingValues(start = 14.dp, end = 14.dp, top = 4.dp, bottom = padding.calculateBottomPadding() + 88.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    @Composable
                    fun card(item: PdfItem) {
                        val isSelected = item.file.path in selection
                        DocumentCard(
                            item = item,
                            selecting = selecting,
                            selected = isSelected,
                            modifier = Modifier.combinedClickable(
                                onClick = {
                                    if (selecting) selection = if (isSelected) selection - item.file.path else selection + item.file.path
                                    else onOpen(item)
                                },
                                onLongClickLabel = "Select",
                                onLongClick = {
                                    selecting = true
                                    selection = selection + item.file.path
                                }
                            ),
                            onRename = { renameTarget = item },
                            onDuplicate = { perform { store.duplicate(item) } },
                            onSaveCopy = { saveCopy(item) },
                            onShare = { share(listOf(item)) },
                            onDelete = { deleteTargets = listOf(item) },
                            pinned = item in pinnedItems,
                            onPin = {
                                scope.launch {
                                    if (item in pinnedItems) store.unpin(item) else {
                                        store.pin(item)
                                        pinsAdded++
                                    }
                                }
                            }
                        )
                    }
                    if (pinnedItems.isNotEmpty()) {
                        item(key = "heading-pinned", span = { GridItemSpan(maxLineSpan) }) { SectionHeading("Pinned") }
                        items(pinnedItems, key = { it.file.path }) { card(it) }
                        if (others.isNotEmpty()) item(key = "heading-others", span = { GridItemSpan(maxLineSpan) }) { SectionHeading("Other documents") }
                    }
                    items(others, key = { it.file.path }) { card(it) }
                }
            }
        }
    }

    renameTarget?.let { target ->
        var name by remember(target) { mutableStateOf(target.name) }
        KeyboardSafeAlertDialog(
            onDismissRequest = { renameTarget = null },
            title = { Text("Rename document") },
            text = { OutlinedTextField(value = name, onValueChange = { name = it }, singleLine = true, label = { Text("Name") }) },
            confirmButton = {
                TextButton(enabled = DocumentStore.sanitized(name).isNotEmpty(), onClick = {
                    renameTarget = null
                    perform { store.rename(target, name) }
                }) { Text("Rename") }
            },
            dismissButton = { TextButton(onClick = { renameTarget = null }) { Text("Cancel") } }
        )
    }

    if (deleteTargets.isNotEmpty()) {
        val targets = deleteTargets
        AlertDialog(
            onDismissRequest = { deleteTargets = emptyList() },
            title = {
                Text(
                    when {
                        targets.all { it.inPlace } -> if (targets.size == 1) "Remove “${targets[0].name}” from PDFoundry?" else "Remove ${targets.size} documents from PDFoundry?"
                        targets.size == 1 -> "Delete “${targets[0].name}”?"
                        else -> "Delete ${targets.size} documents?"
                    }
                )
            },
            text = {
                Text(
                    when {
                        targets.any { it.unsaved } -> "Edits that were not saved to ${if (targets.size == 1) "the file" else "these files"} will be lost. Open it and choose Save a Copy to keep them."
                        targets.all { it.inPlace } -> if (targets.size == 1) "The file stays where it is: ${targets[0].location}." else "The files stay where they are."
                        targets.any { it.inPlace } -> "Files opened from other places stay where they are. The others are deleted, which can't be undone."
                        else -> "This can't be undone."
                    }
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    deleteTargets = emptyList()
                    perform { store.delete(targets) }
                    endSelection()
                }) { Text(if (targets.all { it.inPlace }) "Remove" else "Delete", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { deleteTargets = emptyList() }) { Text("Cancel") } }
        )
    }

    mergeTargets?.let { targets ->
        MergeDialog(targets, onDismiss = { mergeTargets = null }) { ordered, name, deleteOriginals ->
            mergeTargets = null
            latest.fetch(ordered) { unreached ->
                merging = ordered.size
                // In the app's scope: the merge finishes even if this screen goes.
                context.app.scope.launch {
                    val merged = runCatching { store.merge(ordered, name, deleteOriginals, unreached) }
                    perform {
                        merging = 0
                        val file = merged.getOrThrow()
                        endSelection()
                        store.items.firstOrNull { it.file == file }?.let(onOpen)
                    }
                }
            }
        }
    }
    if (merging > 0) MergeProgress(merging)
}

@Composable
private fun SectionHeading(title: String) {
    Text(
        title,
        style = MaterialTheme.typography.titleSmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(top = 4.dp).semantics { heading() }
    )
}

/** Where the library scrolls after [added] files came in: the first of them in the list, or null. */
fun scrollTarget(visible: List<PdfItem>, added: List<File>): Int? {
    val paths = added.map { it.path }.toSet()
    return visible.indexOfFirst { it.file.path in paths }.takeIf { it >= 0 }
}

/** Open PDF, Scan document and Create from photos: used by the + menu and by the Tools tab. */
class DocumentActions(val openPdf: () -> Unit, val scan: () -> Unit, val createFromPhotos: () -> Unit)

/**
 * The launchers behind [DocumentActions]. Failures are reported on [snackbar]; [onCreated] hears about
 * a document made by Scan or Create from photos (the Tools tab offers to open it).
 */
@Composable
fun rememberDocumentActions(snackbar: SnackbarHostState, onCreated: suspend (File) -> Unit = {}, onAdded: (List<File>) -> Unit = {}, onPickedOne: suspend (File) -> Unit = {}): DocumentActions {
    val context = LocalContext.current
    val store = context.app.store
    val scope = rememberCoroutineScope()
    val stamp = { DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date()) }

    /** Runs an action and reports a failure in plain words. */
    fun perform(work: suspend () -> Unit) {
        scope.launch {
            try {
                work()
            } catch (e: Exception) {
                snackbar.showSnackbar(e.message ?: "Something went wrong.")
            }
        }
    }

    // Create from photos while it runs: photos done, and how many there are.
    var photosDone by remember { mutableStateOf<Pair<Int, Int>?>(null) }

    // Picked files are opened where they live: nothing is copied, and changes go to the same file.
    val importer = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) perform {
            // A file already in the list, or picked twice, is not a skipped file: only real failures are reported.
            val skipped = mutableListOf<Skipped>()
            val opened = store.open(uris, skipped)
            onAdded(opened)
            val one = uris.size == 1
            if (one && opened.size == 1) onPickedOne(opened.first())
            when {
                skipped.isEmpty() -> Unit
                skipped.all { it == Skipped.NotPdf } -> snackbar.showSnackbar(if (one) "That file isn't a PDF." else "Some files weren't PDFs and were skipped.")
                skipped.all { it == Skipped.Unreadable } -> snackbar.showSnackbar(if (one) "That file couldn't be read right now." else "Some files couldn't be read right now and were skipped.")
                else -> snackbar.showSnackbar("Some files couldn't be opened and were skipped.")
            }
        }
    }
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(30)) { uris ->
        if (uris.isNotEmpty()) perform {
            val made = try {
                store.createFromImages(uris, "Photos ${stamp()}") { photosDone = it to uris.size }
            } finally {
                photosDone = null
            }
            made.file?.let { onAdded(listOf(it)) }
            made.problem?.let { snackbar.showSnackbar(it) }
            made.file?.let { onCreated(it) }
        }
    }
    photosDone?.let { (done, count) -> PhotosProgress(done, count) }
    val scanner = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        val pdf: Uri? = GmsDocumentScanningResult.fromActivityResultIntent(result.data)?.pdf?.uri
        if (result.resultCode == Activity.RESULT_OK && pdf != null) perform { store.import(listOf(pdf), "Scan ${stamp()}").firstOrNull()?.let { onAdded(listOf(it)); onCreated(it) } }
    }

    fun scan() {
        val activity = context as? Activity ?: return
        val options = GmsDocumentScannerOptions.Builder()
            .setScannerMode(GmsDocumentScannerOptions.SCANNER_MODE_FULL)
            .setResultFormats(GmsDocumentScannerOptions.RESULT_FORMAT_PDF)
            .setGalleryImportAllowed(true)
            .build()
        GmsDocumentScanning.getClient(options).getStartScanIntent(activity)
            .addOnSuccessListener { scanner.launch(IntentSenderRequest.Builder(it).build()) }
            .addOnFailureListener { perform { snackbar.showSnackbar("The scanner isn't available on this device. It needs Google Play services.") } }
    }

    return DocumentActions(
        openPdf = { importer.launch(arrayOf("application/pdf")) },
        scan = ::scan,
        createFromPhotos = { photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
    )
}

/** Shown while photos are turned into a PDF, which takes a while for many of them. */
@Composable
internal fun PhotosProgress(done: Int, count: Int) {
    AlertDialog(
        onDismissRequest = { },
        title = { Text("Creating the PDF") },
        text = {
            Column {
                Text(if (count == 1) "Reading the photo" else "Photo ${done + 1} of $count")
                Spacer(Modifier.height(12.dp))
                LinearProgressIndicator(progress = { (done + 1f) / (count + 1) }, modifier = Modifier.fillMaxWidth())
            }
        },
        confirmButton = { }
    )
}

/**
 * Brings documents up to date before they are shared, copied or merged: waits for their last changes to be saved, and reads
 * files opened in place again. That can take long, or for ever, so it shows a dialog that can be cancelled.
 */
internal class Latest(private val store: DocumentStore, private val scope: CoroutineScope) {
    var waiting by mutableStateOf<Job?>(null)
        private set
    /** Past the changes still being saved. */
    var reading by mutableStateOf(false)
        private set
    private var given: () -> Unit = { }

    /** [then] gets the documents that could not be reached; [onCancel] is called instead when the user cancels or leaves. */
    fun fetch(items: List<PdfItem>, onCancel: () -> Unit = { }, then: suspend (unreached: List<PdfItem>) -> Unit) {
        cancel()
        reading = false
        given = onCancel
        val job = scope.launch(start = CoroutineStart.LAZY) {
            items.forEach { store.saved(it.file) }
            reading = true
            val unreached = store.fetch(items)
            ensureActive()
            given = { }
            try {
                then(unreached)
            } finally {
                if (waiting === coroutineContext[Job]) waiting = null
            }
        }
        waiting = job
        job.start()
    }

    /** At once: a read that hangs is left behind, and nothing comes of it. */
    fun cancel() {
        waiting?.cancel()
        waiting = null
        given()
        given = { }
    }
}

/** A [Latest] for this screen, with its dialog. */
@Composable
internal fun rememberLatest(store: DocumentStore): Latest {
    val scope = rememberCoroutineScope()
    val latest = remember(store) { Latest(store, scope) }
    DisposableEffect(latest) { onDispose { latest.cancel() } }
    if (latest.waiting != null) AlertDialog(
        onDismissRequest = { latest.cancel() },
        title = { Text(if (latest.reading) "Getting the latest version" else "Saving your last change") },
        text = { LinearProgressIndicator(Modifier.fillMaxWidth()) },
        confirmButton = { TextButton(onClick = { latest.cancel() }) { Text("Cancel") } }
    )
    return latest
}

/** Shown while documents are merged. */
@Composable
internal fun MergeProgress(count: Int) {
    AlertDialog(
        onDismissRequest = { },
        title = { Text("Merging $count documents") },
        text = { LinearProgressIndicator(Modifier.fillMaxWidth()) },
        confirmButton = { }
    )
}

@Composable
private fun EmptyState(title: String, body: String, action: String? = null, onAction: () -> Unit = {}) {
    Column(Modifier.fillMaxSize().padding(40.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(Icons.Outlined.Description, null, Modifier.size(56.dp), tint = MaterialTheme.colorScheme.outline)
        Spacer(Modifier.height(16.dp))
        Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(6.dp))
        Text(body, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (action != null) {
            Spacer(Modifier.height(20.dp))
            Button(onClick = onAction) { Text(action) }
        }
    }
}

@Composable
private fun DocumentCard(
    item: PdfItem,
    selecting: Boolean,
    selected: Boolean,
    modifier: Modifier,
    onRename: () -> Unit,
    onDuplicate: () -> Unit,
    onSaveCopy: () -> Unit,
    onShare: () -> Unit,
    onDelete: () -> Unit,
    pinned: Boolean = false,
    onPin: () -> Unit = {}
) {
    var menu by remember { mutableStateOf(false) }
    val edge = if (selected) Modifier.border(3.dp, MaterialTheme.colorScheme.primary, PanelShape) else Modifier
    Column(Modifier.glass(PanelShape).then(edge).then(modifier).semantics { if (selecting) this.selected = selected; contentDescription = listOfNotNull(item.name, item.detail, item.location, if (item.unsaved) "Not saved" else null).joinToString(", ") }.padding(9.dp)) {
        Box(
            Modifier.fillMaxWidth().aspectRatio(0.76f).clip(RoundedCornerShape(14.dp)).background(Color.White)
                .border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(14.dp))
        ) {
            DocumentThumbnail(item, Modifier.fillMaxSize())
            if (selecting) {
                Icon(
                    Icons.Filled.CheckCircle, null,
                    tint = if (selected) MaterialTheme.colorScheme.primary else Color.Black.copy(alpha = 0.2f),
                    modifier = Modifier.align(Alignment.BottomEnd).padding(8.dp).size(26.dp).background(Color.White, CircleShape)
                )
            }
        }
        Row(Modifier.padding(top = 8.dp), verticalAlignment = Alignment.Top) {
            Column(Modifier.weight(1f).padding(start = 4.dp, bottom = 2.dp)) {
                Text(item.name, style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(item.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                item.location?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                // Edits that could not be written to the real file: open it to save them as a copy.
                if (item.unsaved) Text("Not saved", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
            }
            if (!selecting) Box {
                IconButton(onClick = { menu = true }, modifier = Modifier.size(36.dp)) { Icon(Icons.Filled.MoreVert, "More actions for ${item.name}") }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(text = { Text(if (pinned) "Unpin" else "Pin") }, leadingIcon = { Icon(if (pinned) Icons.Outlined.PushPin else Icons.Filled.PushPin, null) }, onClick = { menu = false; onPin() })
                    if (item.inPlace) {
                        // The file belongs to another location: it is renamed and deleted there, not here.
                        DropdownMenuItem(text = { Text("Save a copy in PDFoundry") }, onClick = { menu = false; onSaveCopy() })
                        DropdownMenuItem(text = { Text("Share") }, onClick = { menu = false; onShare() })
                        DropdownMenuItem(text = { Text("Remove from PDFoundry") }, onClick = { menu = false; onDelete() })
                    } else {
                        DropdownMenuItem(text = { Text("Rename") }, onClick = { menu = false; onRename() })
                        DropdownMenuItem(text = { Text("Duplicate") }, onClick = { menu = false; onDuplicate() })
                        DropdownMenuItem(text = { Text("Share") }, onClick = { menu = false; onShare() })
                        DropdownMenuItem(text = { Text("Delete", color = MaterialTheme.colorScheme.error) }, onClick = { menu = false; onDelete() })
                    }
                }
            }
        }
    }
}

@Composable
fun DocumentThumbnail(item: PdfItem, modifier: Modifier = Modifier) {
    val bitmap by produceState<Bitmap?>(null, item.file.path, item.modified) { value = Thumbnails.load(item, 360) }
    Box(modifier.background(Color.White), contentAlignment = Alignment.Center) {
        val image = bitmap
        if (image != null) {
            Image(image.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop, alignment = Alignment.TopCenter)
        } else {
            Icon(if (item.locked) Icons.Filled.Lock else Icons.Outlined.Description, null, tint = Color.Gray.copy(alpha = 0.5f), modifier = Modifier.size(40.dp))
        }
    }
}

@Composable
internal fun MergeDialog(items: List<PdfItem>, onDismiss: () -> Unit, canDeleteOriginals: Boolean = true, onMerge: (List<PdfItem>, String, Boolean) -> Unit) {
    val order = remember { mutableStateListOf<PdfItem>().apply { addAll(items) } }
    var name by remember { mutableStateOf("Merged Document") }
    var deleteOriginals by remember { mutableStateOf(false) }
    val totalPages = order.sumOf { it.pages }

    KeyboardSafeAlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Merge ${order.size} documents") },
        text = {
            // The whole row is the switch, so it is never there without its words.
            val deleteRow: @Composable () -> Unit = {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(value = deleteOriginals, role = Role.Switch, onValueChange = { deleteOriginals = it })
                ) {
                    Text("Delete originals after merging", Modifier.weight(1f).padding(end = 12.dp))
                    Switch(checked = deleteOriginals, onCheckedChange = null)
                }
            }
            BoxWithConstraints {
                // Below the list, always in sight; with next to no room (the keyboard on a phone held sideways), at the list's end.
                val pinned = canDeleteOriginals && maxHeight >= 120.dp
                Column {
                    LazyColumn(Modifier.weight(1f, fill = false)) {
                        item { OutlinedTextField(value = name, onValueChange = { name = it }, singleLine = true, label = { Text("Name") }, modifier = Modifier.fillMaxWidth()) }
                        item { Text("Order", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 12.dp)) }
                        itemsIndexed(order, key = { _, item -> item.file.path }) { index, item ->
                            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 2.dp)) {
                                DocumentThumbnail(item, Modifier.width(30.dp).height(40.dp).clip(RoundedCornerShape(3.dp)).border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(3.dp)))
                                Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
                                    Text(item.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    Text(item.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                IconButton(onClick = { order.add(index - 1, order.removeAt(index)) }, enabled = index > 0) { Icon(Icons.Filled.ArrowUpward, "Move ${item.name} earlier") }
                                IconButton(onClick = { order.add(index + 1, order.removeAt(index)) }, enabled = index < order.lastIndex) { Icon(Icons.Filled.ArrowDownward, "Move ${item.name} later") }
                            }
                        }
                        item { Text("The merged document will have $totalPages pages.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 6.dp)) }
                        // Files picked from Files for this merge only have no originals here to delete.
                        if (canDeleteOriginals && !pinned) item { deleteRow() }
                    }
                    if (pinned) deleteRow()
                }
            }
        },
        confirmButton = { TextButton(enabled = DocumentStore.sanitized(name).isNotEmpty(), onClick = { onMerge(order.toList(), name, deleteOriginals) }) { Text("Merge") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } }
    )
}
