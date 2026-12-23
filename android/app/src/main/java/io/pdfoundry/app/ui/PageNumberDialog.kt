package io.pdfoundry.app.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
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
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp

/** Asks for a page's number, 1 to [last]: Go to Page, and Move to… in the page organizer. [onDone] gets the page from 0. */
@Composable
fun PageNumberDialog(title: String, last: Int, action: String, hint: String? = null, onDismiss: () -> Unit, onDone: (Int) -> Unit) {
    var text by remember { mutableStateOf("") }
    /** What was typed when it was not one of the pages. */
    var refused by remember { mutableStateOf<String?>(null) }
    val field = remember { FocusRequester() }
    LaunchedEffect(Unit) { field.requestFocus() }
    fun done() {
        val number = text.trim().toIntOrNull()
        if (number != null && number in 1..last) onDone(number - 1) else if (text.isNotBlank()) refused = text.trim()
    }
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
                    value = text,
                    onValueChange = { text = it.take(9); refused = null },
                    label = { Text("Page number") },
                    singleLine = true,
                    isError = refused != null,
                    supportingText = { Text(refused?.let { "There is no page $it. Enter a number from 1 to $last." } ?: "1 to $last") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { done() }),
                    modifier = Modifier.fillMaxWidth().focusRequester(field)
                )
            }
        },
        confirmButton = { TextButton(enabled = text.isNotBlank(), onClick = { done() }) { Text(action) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } }
    )
}
