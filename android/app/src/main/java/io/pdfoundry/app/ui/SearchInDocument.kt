package io.pdfoundry.app.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.SearchHit
import kotlinx.coroutines.delay

/** What was searched for in the document, where it was found, and which of the places is shown. */
internal data class Matches(val query: String, val hits: List<SearchHit>, val index: Int) {
    val current: SearchHit get() = hits[index]
    /** The place [step] further on; after the last comes the first. */
    fun moved(step: Int) = copy(index = (index + step).mod(hits.size))
}

/** Search in document: every place, with the words around it. [onOpen] gets the one picked, among the others. */
@Composable
internal fun SearchDialog(start: String, search: suspend (String) -> List<SearchHit>, onDismiss: () -> Unit, onOpen: (Matches) -> Unit) {
    var query by remember { mutableStateOf(start) }
    val short = query.trim().length < 2
    // Null while the search is under way.
    val hits by produceState<List<SearchHit>?>(null, query) {
        value = null
        if (short) return@produceState
        delay(350)
        value = search(query)
    }
    // The keyboard opens with the dialog: the field is the reason it was opened.
    val field = remember { FocusRequester() }
    LaunchedEffect(Unit) { field.requestFocus() }
    KeyboardSafeAlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Search in document") },
        text = {
            Column {
                OutlinedTextField(
                    value = query, onValueChange = { query = it }, singleLine = true, placeholder = { Text("Word or phrase") },
                    trailingIcon = if (query.isEmpty()) null else ({ IconButton(onClick = { query = "" }) { Icon(Icons.Filled.Close, "Clear") } }),
                    modifier = Modifier.fillMaxWidth().focusRequester(field)
                )
                Spacer(Modifier.height(8.dp))
                val results = hits
                when {
                    short -> Text("Type at least two letters.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    results == null -> CircularProgressIndicator(Modifier.padding(16.dp).align(Alignment.CenterHorizontally))
                    results.isEmpty() -> Text("No matches for “${query.trim()}”.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    // At most 320 dp, less when the keyboard or large text leaves less: Close stays on screen.
                    else -> LazyColumn(Modifier.heightIn(max = 320.dp)) {
                        items(results.size) { index ->
                            val hit = results[index]
                            Column(Modifier.fillMaxWidth().clickable { onOpen(Matches(query.trim(), results, index)) }.padding(vertical = 8.dp)) {
                                Text("Page ${hit.page + 1}", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
                                Text(hit.snippet, style = MaterialTheme.typography.bodyMedium, maxLines = 3, overflow = TextOverflow.Ellipsis)
                            }
                        }
                        if (results.size >= PdfEngine.MAX_HITS) item { Text("Only the first ${PdfEngine.MAX_HITS} matches are listed.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Close") } }
    )
}

/** Over the page while a match is shown: which one it is, and the way to the others. */
@Composable
internal fun MatchBar(matches: Matches, onStep: (Int) -> Unit, onSearch: () -> Unit, onClose: () -> Unit) {
    Box(Modifier.padding(start = 10.dp, end = 10.dp, bottom = 8.dp).glass(PanelShape)) {
        Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).clickable(onClickLabel = "Search again", onClick = onSearch).padding(vertical = 6.dp)) {
                Text("“${matches.query}”", style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(
                    "Match ${matches.index + 1} of ${matches.hits.size}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
                )
            }
            IconButton(onClick = { onStep(-1) }, enabled = matches.hits.size > 1) { Icon(Icons.Filled.KeyboardArrowUp, "Previous match") }
            IconButton(onClick = { onStep(1) }, enabled = matches.hits.size > 1) { Icon(Icons.Filled.KeyboardArrowDown, "Next match") }
            IconButton(onClick = onClose) { Icon(Icons.Filled.Close, "End the search") }
        }
    }
}

private val MatchTint = Color(0xFFFFE27A)
private val CurrentMatchTint = Color(0xFFFF9A5C)

/** The matches on page [page], tinted like a marker; the one shown now stands out. */
@Composable
internal fun MatchLayer(matches: Matches, page: Int, aspect: Float) {
    val here = remember(matches, page) { matches.hits.filter { it.page == page }.map { hit -> (hit === matches.current) to lineAreas(hit.words, aspect) } }
    if (here.isEmpty()) return
    Canvas(Modifier.fillMaxSize()) {
        for ((current, areas) in here) for (area in areas) {
            val rect = area.rect
            drawRect(if (current) CurrentMatchTint else MatchTint, Offset(rect.left * size.width, rect.top * size.height), Size(rect.width() * size.width, rect.height() * size.height), blendMode = BlendMode.Multiply)
        }
    }
}
