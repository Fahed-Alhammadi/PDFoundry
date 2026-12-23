package io.pdfoundry.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.data.TextColor
import io.pdfoundry.app.data.TypedText

/** Said when typed text is taller than the page. */
const val TextTooLong = "This text doesn't fit on one page. Choose a smaller size or use less text."

/** A text size as shown: "12", or "13.5" for text that was resized on the page. */
internal fun sizeLabel(size: Float): String = if (size % 1f == 0f) size.toInt().toString() else size.toString()

/**
 * Typing text (or a date) to place on the page, and changing it later: several lines, its size and its
 * colour. [onDone] returns a problem to show, or null when the text was taken.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TypedTextDialog(title: String, hint: String?, start: TypedText, action: String, onDismiss: () -> Unit, onDone: (TypedText) -> String?) {
    var text by remember(start) { mutableStateOf(start.text) }
    var size by remember(start) { mutableStateOf(start.size) }
    var color by remember(start) { mutableStateOf(start.color) }
    var problem by remember(start) { mutableStateOf<String?>(null) }
    val field = remember { FocusRequester() }
    LaunchedEffect(Unit) { field.requestFocus() }
    KeyboardSafeAlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                if (hint != null) {
                    Text(hint, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.height(10.dp))
                }
                OutlinedTextField(
                    value = text, onValueChange = { text = it; problem = null }, label = { Text("Text") }, isError = problem != null,
                    supportingText = problem?.let { { Text(it) } },
                    modifier = Modifier.fillMaxWidth().heightIn(max = 180.dp).focusRequester(field)
                )
                Spacer(Modifier.height(10.dp))
                Text("Size", style = MaterialTheme.typography.labelLarge)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    // Text that was resized on the page has a size of its own.
                    (TypedText.Sizes + start.size).distinct().sorted().forEach { option ->
                        FilterChip(selected = size == option, onClick = { size = option; problem = null }, label = { Text(sizeLabel(option)) })
                    }
                }
                Text("Color", style = MaterialTheme.typography.labelLarge)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextColor.entries.forEach { option ->
                        FilterChip(
                            selected = color == option, onClick = { color = option }, label = { Text(option.label) },
                            leadingIcon = { Box(Modifier.size(16.dp).clip(CircleShape).background(Color(option.argb))) }
                        )
                    }
                }
            }
        },
        confirmButton = { TextButton(enabled = text.isNotBlank(), onClick = { problem = onDone(TypedText(text.trim(), size, color)) }) { Text(action) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } }
    )
}
