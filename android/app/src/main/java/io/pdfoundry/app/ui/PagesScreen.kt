package io.pdfoundry.app.ui

import android.graphics.Bitmap
import android.util.Size
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.NoteAdd
import androidx.compose.material.icons.automirrored.filled.RotateLeft
import androidx.compose.material.icons.automirrored.filled.RotateRight
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Crop
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.FileUpload
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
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
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.data.PdfEngine
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.material.icons.automirrored.filled.Redo
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.SwapVert
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.toOffset
import androidx.compose.ui.unit.toSize
import androidx.compose.ui.zIndex
import java.io.File
import kotlinx.coroutines.launch

private val GridPadding = 16.dp

/**
 * Pages being dragged to another place: [order] is how the pages (numbered as they are in the document) would lie
 * if the finger lifted now, with [moved] together at the place it is over.
 */
internal data class PageDrag(val order: List<Int>, val moved: Set<Int>) {
    /** Where the first of the moved pages would be. */
    val place: Int get() = order.indexOfFirst { it in moved }

    /** The finger is over page [target]: the moved pages take its place. */
    fun over(target: Int): PageDrag {
        if (target in moved) return this
        val rest = order.filter { it !in moved }
        val at = rest.indexOf(target) + if (order.indexOf(target) > place) 1 else 0
        return copy(order = rest.take(at) + order.filter { it in moved } + rest.drop(at))
    }
}

/**
 * Reorder, rotate, crop, duplicate, extract, add and delete pages. Starts at [page], the one being read; messages
 * go to [snackbar]. A page is opened in the reader ([onOpenPage]) with a double tap.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun PagesScreen(state: ReaderState, page: Int, snackbar: SnackbarHostState, onDone: () -> Unit, onOpenPage: (Int) -> Unit) {
    val scope = rememberCoroutineScope()
    val source = state.source ?: return
    var selection by remember { mutableStateOf(setOf<Int>()) }
    var confirmDelete by remember { mutableStateOf(false) }
    var askPlace by remember { mutableStateOf(false) }
    var notice by remember { mutableStateOf<String?>(null) }
    // The page being cropped, while Crop is open.
    var cropping by remember { mutableStateOf<Int?>(null) }
    val grid = rememberLazyGridState(page)

    val count = state.pageCount
    val chosen = selection.filter { it < count }.sorted()
    val single = chosen.singleOrNull()

    cropping?.let { cropped ->
        if (cropped < count) {
            CropScreen(state, cropped, onDone = { cropping = null })
            return
        }
        cropping = null
    }

    // A change under way gives pages other numbers: what is selected is the same pages after it.
    var renumbered by remember { mutableStateOf<Set<Int>?>(null) }
    LaunchedEffect(state.version) {
        renumbered?.let { selection = it }
        renumbered = null
    }

    /** Changes the pages; [selected] are the selected ones as they are numbered afterwards. */
    fun change(selected: Set<Int>, work: (File) -> Unit) {
        notice = null
        renumbered = selected
        state.edit(onFailure = { renumbered = null }, change = work)
    }

    fun move(pages: List<Int>, to: Int) {
        if (pages != (to until to + pages.size).toList()) change((to until to + pages.size).toSet()) { PdfEngine.move(it, pages, to) }
    }

    /** Page actions need a selection; say so instead of doing nothing. */
    fun withSelection(action: () -> Unit) {
        if (chosen.isEmpty()) notice = "Select one or more pages first." else {
            notice = null
            action()
        }
    }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            TopAppBar(
                title = { Text(if (chosen.isEmpty()) "Pages" else "${chosen.size} selected", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = { IconButton(onClick = onDone) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Done") } },
                actions = {
                    IconButton(enabled = !state.busy, onClick = {
                        // Behind the selected pages, which keep their numbers.
                        val after = chosen.lastOrNull() ?: (count - 1)
                        change(selection) { PdfEngine.addBlankPage(it, after) }
                    }) { Icon(Icons.AutoMirrored.Filled.NoteAdd, "Add blank page") }
                    // These may bring back or take away pages: the selection would point at others.
                    IconButton(enabled = state.canUndo && !state.busy, onClick = { renumbered = emptySet(); state.undo() }) { Icon(Icons.AutoMirrored.Filled.Undo, "Undo") }
                    IconButton(enabled = state.canRedo && !state.busy, onClick = { renumbered = emptySet(); state.redo() }) { Icon(Icons.AutoMirrored.Filled.Redo, "Redo") }
                }
            )
        },
        bottomBar = {
            Surface(tonalElevation = 3.dp) {
                BoxWithConstraints {
                    // Two rows on a phone, so every tool has its name.
                    ToolRows(listOf<@Composable RowScope.() -> Unit>(
                        { ToolButton(Icons.AutoMirrored.Filled.RotateLeft, "Rotate Left", enabled = !state.busy) { withSelection { change(selection) { PdfEngine.rotate(it, chosen, -90) } } } },
                        { ToolButton(Icons.AutoMirrored.Filled.RotateRight, "Rotate Right", enabled = !state.busy) { withSelection { change(selection) { PdfEngine.rotate(it, chosen, 90) } } } },
                        { ToolButton(Icons.Filled.SwapVert, "Move to…", enabled = !state.busy && chosen.size < count) { withSelection { askPlace = true } } },
                        { ToolButton(Icons.Filled.Crop, "Crop", enabled = !state.busy) { withSelection { if (single == null) notice = "Select one page to crop." else cropping = single } } },
                        {
                            ToolButton(Icons.Filled.ContentCopy, "Duplicate", enabled = !state.busy) {
                                // Each copy comes right after its page, so every page moves on by the copies before it.
                                withSelection { change(chosen.mapIndexed { copies, index -> index + copies }.toSet()) { PdfEngine.duplicate(it, chosen) } }
                            }
                        },
                        {
                            ToolButton(Icons.Filled.FileUpload, "Extract", enabled = !state.busy) {
                                withSelection {
                                    scope.launch {
                                        notice = try {
                                            val file = state.extract(chosen.toList())
                                            "Saved ${if (chosen.size == 1) "1 page" else "${chosen.size} pages"} as “${file.nameWithoutExtension}”."
                                        } catch (e: Exception) {
                                            e.message
                                        }
                                    }
                                }
                            }
                        },
                        { ToolButton(Icons.Filled.Delete, "Delete", enabled = !state.busy && chosen.isNotEmpty() && chosen.size < count) { confirmDelete = true } }
                    ), two = maxWidth < 600.dp)
                }
            }
        }
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    notice ?: "Tap to select, double-tap to open. Hold a page and drag it to move it.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f).padding(vertical = 6.dp).semantics { liveRegion = LiveRegionMode.Polite }
                )
                TextButton(onClick = { selection = if (chosen.size == count) emptySet() else (0 until count).toSet() }) {
                    Text(if (chosen.size == count) "None" else "All")
                }
            }
            BoxWithConstraints(Modifier.fillMaxSize()) {
                // Held sideways the screen is low: the pages are smaller there, so a whole row fits with its numbers.
                val number = with(LocalDensity.current) { MaterialTheme.typography.labelMedium.lineHeight.toDp() } + 4.dp
                val pageHeight = (maxHeight - GridPadding * 2 - number).coerceIn(80.dp, 150.dp)
                var drag by remember { mutableStateOf<PageDrag?>(null) }
                // The version of the document [drag] is about: once the pages are saved, they lie that way themselves.
                var dragged by remember { mutableIntStateOf(-1) }
                var held by remember { mutableStateOf<Int?>(null) }
                var finger by remember { mutableStateOf(Offset.Zero) }
                var lastTap by remember { mutableStateOf(-1 to 0L) }
                val now by rememberUpdatedState(Triple(count, chosen, !state.busy && count > 1))
                val version by rememberUpdatedState(state.version)
                val drop by rememberUpdatedState { done: PageDrag -> move(done.moved.sorted(), done.place) }
                val haptics = LocalHapticFeedback.current
                val density = LocalDensity.current
                val quick = LocalViewConfiguration.current.doubleTapTimeoutMillis

                fun follow() {
                    val under = grid.layoutInfo.visibleItemsInfo.firstOrNull { Rect(it.offset.toOffset(), it.size.toSize()).contains(finger) } ?: return
                    drag?.let { drag = it.over(it.order[under.index]) }
                }
                // Held near the top or the bottom, the pages scroll along under the finger.
                LaunchedEffect(held) {
                    while (held != null) {
                        withFrameNanos { }
                        val edge = with(density) { 72.dp.toPx() }
                        val low = grid.layoutInfo.viewportSize.height - edge
                        val by = if (finger.y < edge) (finger.y - edge) / 6 else if (finger.y > low) (finger.y - low) / 6 else 0f
                        if (by != 0f && grid.scrollBy(by) != 0f) follow()
                    }
                }
                LazyVerticalGrid(
                    state = grid,
                    columns = GridCells.Adaptive(110.dp),
                    contentPadding = PaddingValues(GridPadding),
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                    modifier = Modifier.pointerInput(grid) {
                        // The places of its pages are counted from inside its padding.
                        fun place(point: Offset) = point - Offset(GridPadding.toPx(), GridPadding.toPx())
                        detectHold(
                            onHold = { point ->
                                val (pages, picked, ready) = now
                                finger = place(point)
                                val under = grid.layoutInfo.visibleItemsInfo.firstOrNull { Rect(it.offset.toOffset(), it.size.toSize()).contains(finger) }?.index
                                if (ready && under != null) {
                                    // A selected page takes the other selected ones along.
                                    drag = PageDrag((0 until pages).toList(), if (under in picked && picked.size < pages) picked.toSet() else setOf(under))
                                    dragged = version
                                    held = under
                                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                }
                                held != null
                            },
                            onDrag = { point ->
                                finger = place(point)
                                follow()
                            },
                            onEnd = { lifted ->
                                val page = held
                                val done = drag
                                held = null
                                if (!lifted || done == null || done.order == done.order.sorted()) drag = null else drop(done)
                                // Held and let go where it was: it is selected, as in the library.
                                if (lifted && page != null && drag == null) selection = selection + page
                            }
                        )
                    }
                ) {
                    val order = drag?.order?.takeIf { dragged == state.version }
                    items(count, key = { "${order?.get(it) ?: it}-${state.version}" }) { position ->
                        val index = order?.get(position) ?: position
                        val selected = index in selection
                        val lifted = held == index
                        val size = state.sizes.getOrNull(index) ?: Size(612, 792)
                        val bitmap by produceState<Bitmap?>(null, index, state.version) { value = source.render(index, 300) }
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            modifier = (if (lifted) Modifier.zIndex(1f).graphicsLayer {
                                grid.layoutInfo.visibleItemsInfo.firstOrNull { it.index == position }?.let {
                                    translationX = finger.x - it.offset.x - it.size.width / 2f
                                    translationY = finger.y - it.offset.y - it.size.height / 2f
                                }
                                alpha = 0.9f
                            } else Modifier.animateItem())
                                .clickable {
                                    selection = if (selected) selection - index else selection + index
                                    // Two quick taps leave the selection as it was and open the page.
                                    val time = android.os.SystemClock.uptimeMillis()
                                    if (lastTap.first == index && time - lastTap.second <= quick) onOpenPage(index)
                                    lastTap = index to time
                                }
                                .semantics {
                                    contentDescription = "Page ${index + 1}${if (selected) ", selected" else ""}"
                                    customActions = listOfNotNull(
                                        CustomAccessibilityAction("Open page") { onOpenPage(index); true },
                                        CustomAccessibilityAction("Move earlier") { move(listOf(index), index - 1); true }.takeIf { index > 0 && !state.busy },
                                        CustomAccessibilityAction("Move later") { move(listOf(index), index + 1); true }.takeIf { index < count - 1 && !state.busy }
                                    )
                                }
                        ) {
                            Box(Modifier.height(pageHeight), contentAlignment = Alignment.Center) {
                                Box(
                                    Modifier.aspectRatio(size.width.toFloat() / size.height).background(Color.White)
                                        .border(if (selected || lifted) 3.dp else 1.dp, if (selected || lifted) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outlineVariant)
                                ) {
                                    bitmap?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds) }
                                    if (selected) {
                                        Icon(Icons.Filled.CheckCircle, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.align(Alignment.TopEnd).padding(4.dp).size(22.dp).clip(CircleShape).background(Color.White))
                                    }
                                }
                            }
                            Text("${position + 1}", style = MaterialTheme.typography.labelMedium, color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 4.dp))
                        }
                    }
                }
                if (state.busy) CircularProgressIndicator(Modifier.align(Alignment.Center))
            }
        }
    }

    if (askPlace) {
        val pages = chosen
        PageNumberDialog(
            title = if (pages.size == 1) "Move page ${pages[0] + 1}" else "Move ${pages.size} pages",
            last = count - pages.size + 1, action = "Move",
            hint = if (pages.size == 1) "It becomes the page with this number." else "The first of them becomes the page with this number. The others follow it.",
            onDismiss = { askPlace = false }
        ) { to ->
            askPlace = false
            move(pages, to)
        }
    }

    if (confirmDelete) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text(if (chosen.size == 1) "Delete this page?" else "Delete ${chosen.size} pages?") },
            text = { Text("You can bring it back with Undo while this document stays open.") },
            confirmButton = {
                TextButton(onClick = {
                    confirmDelete = false
                    val targets = chosen
                    change(emptySet()) { PdfEngine.delete(it, targets) }
                }) { Text("Delete", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("Cancel") } }
        )
    }
}
