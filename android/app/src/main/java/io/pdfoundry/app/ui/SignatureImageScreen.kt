package io.pdfoundry.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.data.SignatureImage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

const val SIGNATURE_IMAGE_UNREADABLE = "This image could not be opened."
const val SIGNATURE_IMAGE_EMPTY = "No signature found in this image. Turn off Remove background to use it as is."

/** The symbol for "Choose image" next to "New". */
val ChooseImageIcon = Icons.Outlined.Image

/**
 * Opens the system photo picker (no permission needed) and decodes the chosen picture off the main thread.
 * [onImage] gets the decoded picture, or null when it could not be read. Nothing happens when the user cancels.
 */
@Composable
fun rememberSignatureImageChooser(onImage: (Bitmap?) -> Unit): () -> Unit {
    val resolver = LocalContext.current.contentResolver
    val scope = rememberCoroutineScope()
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) scope.launch {
            onImage(withContext(Dispatchers.IO) { SignatureImage.decode(resolver, uri) })
        }
    }
    return { launcher.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
}

/**
 * The picture after cleanup, on a light checkerboard so transparency shows, with the Remove background switch.
 * [showSave] adds "Save for next time" (left out in Settings, where saving is the point). [action] is the button
 * title; [onUse] gets the cleaned PNG-ready bitmap and whether to keep it.
 */
@Composable
fun SignatureImagePreview(
    kind: SignatureKind,
    source: Bitmap,
    action: String,
    showSave: Boolean,
    onUse: (Bitmap, keep: Boolean) -> Unit,
    onCancel: () -> Unit
) {
    var removeBackground by remember { mutableStateOf(true) }
    var keep by remember { mutableStateOf(true) }
    // null = still working; Result(null) = nothing left after cleanup.
    val result by produceState<Result?>(null, source, removeBackground) {
        value = null
        value = Result(withContext(Dispatchers.Default) { SignatureImage.process(source, removeBackground) })
    }
    val label = if (kind == SignatureKind.Initials) "initials" else "signature"

    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onCancel) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
            Text(if (kind == SignatureKind.Initials) "Initials from image" else "Signature from image", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
        }
        Spacer(Modifier.height(8.dp))
        Box(
            Modifier.fillMaxWidth().height(190.dp).clip(RoundedCornerShape(16.dp))
                .border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(16.dp)),
            contentAlignment = Alignment.Center
        ) {
            Checkerboard(Modifier.fillMaxSize())
            when (val r = result) {
                null -> CircularProgressIndicator(Modifier.semantics { contentDescription = "Preparing image" })
                else -> r.image?.let { image ->
                    Image(
                        image.asImageBitmap(),
                        contentDescription = "Preview of the $label" + if (removeBackground) ", background removed" else "",
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.fillMaxSize().padding(12.dp)
                    )
                }
            }
        }
        if (result?.image == null && result != null) {
            Text(
                SIGNATURE_IMAGE_EMPTY,
                color = MaterialTheme.colorScheme.error,
                style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.padding(top = 8.dp).semantics { liveRegion = LiveRegionMode.Polite }
            )
        }
        Spacer(Modifier.height(8.dp))
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                .toggleable(value = removeBackground, role = Role.Switch, onValueChange = { removeBackground = it })
        ) {
            Text("Remove background", Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
            Switch(checked = removeBackground, onCheckedChange = null)
        }
        if (showSave) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                    .toggleable(value = keep, role = Role.Checkbox, onValueChange = { keep = it })
            ) {
                Checkbox(checked = keep, onCheckedChange = null, modifier = Modifier.padding(end = 12.dp))
                Text("Save for next time", style = MaterialTheme.typography.bodyLarge)
            }
        }
        Spacer(Modifier.height(6.dp))
        Button(
            enabled = result?.image != null,
            onClick = { result?.image?.let { onUse(it, keep) } },
            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
        ) { Text(action) }
    }
}

private class Result(val image: Bitmap?)

/** White with light grey squares: the same in light and dark mode, so dark ink always shows. */
@Composable
private fun Checkerboard(modifier: Modifier) {
    Canvas(modifier.background(Color.White)) {
        val cell = 10.dp.toPx()
        val grey = Color(0xFFE4E4E4)
        var y = 0f
        var row = 0
        while (y < size.height) {
            var x = if (row % 2 == 0) 0f else cell
            while (x < size.width) {
                drawRect(grey, Offset(x, y), Size(cell, cell))
                x += cell * 2
            }
            y += cell
            row++
        }
    }
}

/** A one-line error under the picker buttons ("This image could not be opened."). */
@Composable
fun SignatureImageError(message: String?) {
    if (message == null) return
    Text(
        message,
        color = MaterialTheme.colorScheme.error,
        style = MaterialTheme.typography.bodyMedium,
        modifier = Modifier.fillMaxWidth().padding(top = 8.dp).semantics { liveRegion = LiveRegionMode.Polite }
    )
}
