package io.pdfoundry.app.ui

import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.data.PdfEngine
import io.pdfoundry.app.data.UnlockResult
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/** Shown before a file is protected, word for word on every platform. */
const val PasswordWarning = "If you forget the password, the file can't be opened, and it can't be recovered."

const val WrongPassword = "That password didn't work. Try again."

/** The file could not be opened for another reason than its password. */
const val OpenProblem = "The document couldn't be opened. Make sure this device has free space, then try again."

/** A field for a password, with a button that shows what is typed. The keyboard's action button is [imeAction]. */
@Composable
fun PasswordField(
    value: String, onValueChange: (String) -> Unit, modifier: Modifier = Modifier, label: String = "Password", problem: String? = null,
    imeAction: ImeAction = ImeAction.Done, onDone: () -> Unit = {}
) {
    var shown by remember { mutableStateOf(false) }
    OutlinedTextField(
        value, onValueChange, label = { Text(label) }, singleLine = true,
        isError = problem != null, supportingText = { if (problem != null) Text(problem) },
        visualTransformation = if (shown) VisualTransformation.None else PasswordVisualTransformation(),
        trailingIcon = {
            IconButton(onClick = { shown = !shown }) { Icon(if (shown) Icons.Filled.VisibilityOff else Icons.Filled.Visibility, if (shown) "Hide password" else "Show password") }
        },
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false, imeAction = imeAction),
        keyboardActions = KeyboardActions(onDone = { onDone() }),
        modifier = modifier
    )
}

/** True when Protect may go ahead: both fields hold the same, non-empty password. */
fun canProtect(password: String, confirm: String): Boolean = password.isNotEmpty() && password == confirm

/**
 * Asks for a new password twice, with the warning. Protect stays disabled until both match. The
 * password is handed to [onProtect] and kept nowhere else.
 */
@Composable
fun ProtectDialog(name: String, onDismiss: () -> Unit, onProtect: (String) -> Unit) {
    var password by remember { mutableStateOf("") }
    var confirm by remember { mutableStateOf("") }
    val field = remember { FocusRequester() }
    LaunchedEffect(Unit) { field.requestFocus() }
    KeyboardSafeAlertDialog(
        onDismissRequest = onDismiss,
        icon = { Icon(Icons.Filled.Lock, null) },
        title = { Text("Protect with Password") },
        text = {
            // Scrolls: with the keyboard up in landscape the fields are taller than the room left, and
            // without this the dialog pushed its own Cancel and Protect buttons under the keyboard.
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text("“$name” will need this password to open.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.height(12.dp))
                PasswordField(password, { password = it }, Modifier.fillMaxWidth().focusRequester(field), imeAction = ImeAction.Next)
                PasswordField(
                    confirm, { confirm = it }, Modifier.fillMaxWidth(), label = "Confirm",
                    problem = if (confirm.isNotEmpty() && confirm != password) "The passwords don't match." else null,
                    onDone = { if (canProtect(password, confirm)) onProtect(password) }
                )
                Row(verticalAlignment = Alignment.Top) {
                    Icon(Icons.Filled.Warning, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.error)
                    Spacer(Modifier.width(8.dp))
                    Text(PasswordWarning, style = MaterialTheme.typography.bodySmall)
                }
            }
        },
        confirmButton = { TextButton(enabled = canProtect(password, confirm), onClick = { onProtect(password) }) { Text("Protect") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } }
    )
}

/**
 * Asks for the password of a protected file a tool is about to read (Split, Extract). Only a password
 * that gives full access is taken, as for editing.
 */
@Composable
fun UnlockDialog(name: String, file: File, onDismiss: () -> Unit, onUnlocked: (String) -> Unit) {
    var password by remember { mutableStateOf("") }
    var problem by remember { mutableStateOf<String?>(null) }
    var checking by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val field = remember { FocusRequester() }
    LaunchedEffect(Unit) { field.requestFocus() }
    fun check() {
        if (password.isEmpty() || checking) return
        checking = true
        scope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { PdfEngine.access(file, password) }.getOrNull() }
            checking = false
            when (result) {
                UnlockResult.Full -> onUnlocked(password)
                UnlockResult.Limited -> { problem = "This password only opens the file for reading. Enter its owner password."; password = "" }
                UnlockResult.Wrong -> { problem = WrongPassword; password = "" }
                null -> problem = OpenProblem
            }
        }
    }
    KeyboardSafeAlertDialog(
        onDismissRequest = onDismiss,
        icon = { Icon(Icons.Filled.Lock, null) },
        title = { Text("Enter the password") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text("“$name” is protected with a password.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.height(12.dp))
                PasswordField(password, { password = it; problem = null }, Modifier.fillMaxWidth().focusRequester(field), problem = problem, onDone = { check() })
                if (checking) CircularProgressIndicator(Modifier.size(20.dp).align(Alignment.CenterHorizontally), strokeWidth = 2.dp)
            }
        },
        confirmButton = {
            TextButton(enabled = password.isNotEmpty() && !checking, onClick = { check() }) { Text("Continue") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } }
    )
}
