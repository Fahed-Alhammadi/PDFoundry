package io.pdfoundry.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.data.DocumentInfo
import io.pdfoundry.app.data.MetadataEdit
import io.pdfoundry.app.data.OutlineEntry
import io.pdfoundry.app.data.formatSize
import java.io.File
import java.text.DateFormat
import java.util.Date
import java.util.Locale

/** More › Contents: the document's outline. Choosing an entry goes to its page. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ContentsSheet(outline: List<OutlineEntry>, onDismiss: () -> Unit, onPick: (Int) -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Text("Contents", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp))
        LazyColumn(Modifier.fillMaxWidth().navigationBarsPadding()) {
            itemsIndexed(outline) { _, entry ->
                val page = entry.page
                val color = if (page != null) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 48.dp)
                        .then(if (page != null) Modifier.clickable { onPick(page) } else Modifier)
                        .semantics(mergeDescendants = true) { contentDescription = if (page != null) "${entry.title}, page ${page + 1}" else entry.title }
                        .padding(start = (24 + 20 * entry.depth.coerceAtMost(6)).dp, end = 24.dp, top = 10.dp, bottom = 10.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        entry.title,
                        style = if (entry.depth == 0) MaterialTheme.typography.bodyLarge else MaterialTheme.typography.bodyMedium,
                        color = color,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    if (page != null) Text("${page + 1}", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 12.dp))
                }
            }
        }
        Spacer(Modifier.height(16.dp))
    }
}

/**
 * More › Document Info: what the file is, and its title, author, subject and keywords, which can be
 * changed unless the document is read-only. Saving is an ordinary change (saved at once, undoable).
 */
@Composable
fun DocumentInfoDialog(state: ReaderState, file: File, location: String?, onDismiss: () -> Unit) {
    val info by produceState<DocumentInfo?>(null, state.version) { value = state.info() }
    val loaded = info
    var title by remember(loaded) { mutableStateOf(loaded?.title.orEmpty()) }
    var author by remember(loaded) { mutableStateOf(loaded?.author.orEmpty()) }
    var subject by remember(loaded) { mutableStateOf(loaded?.subject.orEmpty()) }
    var keywords by remember(loaded) { mutableStateOf(loaded?.keywords.orEmpty()) }
    val editable = !state.readOnly && loaded != null
    val changed = loaded != null && (title.trim() != loaded.title || author.trim() != loaded.author || subject.trim() != loaded.subject || keywords.trim() != loaded.keywords)
    KeyboardSafeAlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Document Info") },
        text = {
            if (loaded == null) {
                CircularProgressIndicator(Modifier.padding(24.dp))
            } else {
                Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    InfoRow("Name", file.name)
                    InfoRow("Location", location ?: "In PDFoundry")
                    InfoRow("Size", formatSize(file.length()))
                    InfoRow("Pages", "${loaded.pages}")
                    loaded.firstPage?.let { InfoRow("Page size", pageSize(it.width, it.height)) }
                    loaded.created?.let { InfoRow("Created", date(it)) }
                    InfoRow("Modified", date(loaded.modified ?: file.lastModified()))
                    if (loaded.creator.isNotBlank()) InfoRow("Creator", loaded.creator)
                    if (loaded.producer.isNotBlank()) InfoRow("Producer", loaded.producer)
                    Spacer(Modifier.height(8.dp))
                    OutlinedTextField(value = title, onValueChange = { title = it }, label = { Text("Title") }, enabled = editable, singleLine = true, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(value = author, onValueChange = { author = it }, label = { Text("Author") }, enabled = editable, singleLine = true, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(value = subject, onValueChange = { subject = it }, label = { Text("Subject") }, enabled = editable, singleLine = true, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(value = keywords, onValueChange = { keywords = it }, label = { Text("Keywords") }, enabled = editable, singleLine = true, modifier = Modifier.fillMaxWidth())
                    if (state.readOnly) Text(state.notice, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        },
        confirmButton = {
            if (editable) {
                TextButton(enabled = changed && !state.busy, onClick = {
                    onDismiss()
                    state.setMetadata(MetadataEdit(title, author, subject, keywords))
                }) { Text("Save") }
            } else {
                TextButton(onClick = onDismiss) { Text("Done") }
            }
        },
        dismissButton = if (editable) ({ TextButton(onClick = onDismiss) { Text("Cancel") } }) else null
    )
}

@Composable
private fun InfoRow(label: String, value: String) {
    Column(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}) {
        Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(value, style = MaterialTheme.typography.bodyMedium)
    }
}

private fun date(millis: Long): String = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(millis))

/** Page 1's size as shown, in inches where letter paper is the norm and in millimetres elsewhere. */
private fun pageSize(width: Float, height: Float): String {
    val inches = Locale.getDefault().country in setOf("US", "LR", "MM")
    return if (inches) String.format(Locale.getDefault(), "%.1f × %.1f in", width / 72f, height / 72f)
    else String.format(Locale.getDefault(), "%.0f × %.0f mm", width / 72f * 25.4f, height / 72f * 25.4f)
}
