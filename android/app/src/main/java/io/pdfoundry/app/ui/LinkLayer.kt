package io.pdfoundry.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.pdfoundry.app.data.LinkTarget
import io.pdfoundry.app.data.PageLink

/** The links of one page, invisible over its picture: the page itself shows what is a link. */
@Composable
fun LinkLayer(links: List<PageLink>, onLink: (LinkTarget) -> Unit) {
    if (links.isEmpty()) return
    BoxWithConstraints(Modifier.fillMaxSize()) {
        for (link in links) {
            val name = when (val target = link.target) {
                is LinkTarget.Page -> "Link to page ${target.page + 1}"
                is LinkTarget.Address -> "Link to ${target.url}"
                is LinkTarget.Nowhere -> "Link"
            }
            for (area in link.areas) {
                Box(
                    Modifier.offset(maxWidth * area.left, maxHeight * area.top)
                        .size(maxWidth * area.width(), maxHeight * area.height())
                        .clickable(onClickLabel = "Follow") { onLink(link.target) }
                        .semantics { contentDescription = name }
                )
            }
        }
    }
}

/** Shows where a web or mail link leads before anything opens. */
@Composable
fun OpenLinkDialog(address: String, onDismiss: () -> Unit, onOpen: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Open this link?") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(address, color = MaterialTheme.colorScheme.onSurface)
                Spacer(Modifier.height(10.dp))
                Text(if (address.startsWith("mailto:", ignoreCase = true)) "It opens in your mail app." else "It opens in your web browser.")
            }
        },
        confirmButton = { TextButton(onClick = onOpen) { Text("Open") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } }
    )
}
