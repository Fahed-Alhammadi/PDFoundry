package io.pdfoundry.app.ui

import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.unit.dp
import androidx.compose.ui.Modifier
import androidx.compose.ui.Alignment
import androidx.compose.material3.Surface
import androidx.compose.material3.ProvideTextStyle
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.AlertDialogDefaults
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.runtime.CompositionLocalProvider
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.PrintManager
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.activity.compose.LocalActivity
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheetProperties
import androidx.compose.material3.SheetState
import androidx.compose.material3.SheetValue
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.graphics.Color
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.pdfoundry.app.data.Appearance
import java.io.File

/** PDFoundry's brand palette: furnace graphite and ember orange. */
object Brand {
    val Ember = Color(0xFFE2511B)
    /** The ember a little deeper, so white text and symbols on it read well. */
    val EmberDeep = Color(0xFFD14815)
    val EmberBright = Color(0xFFFF7438)
    val EmberLight = Color(0xFFFFC299)
    val Graphite = Color(0xFF12141C)
    val Steel = Color(0xFF2B3042)
}

// surfaceTint is the surface itself: a raised surface is told apart by its shadow or line, not by a tint.
private val LightColors = lightColorScheme(
    primary = Brand.EmberDeep,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFFFE6D6),
    onPrimaryContainer = Color(0xFFBD3D0E),
    secondary = Color(0xFF565B68),
    secondaryContainer = Color(0xFFFFE6D6),
    onSecondaryContainer = Color(0xFFBD3D0E),
    background = Color(0xFFF4F0EA),
    onBackground = Color(0xFF16181F),
    surface = Color(0xFFFAF8F5),
    onSurface = Color(0xFF16181F),
    surfaceVariant = Color(0xFFE9E4DD),
    onSurfaceVariant = Color(0xFF565B68),
    surfaceTint = Color(0xFFFAF8F5),
    outlineVariant = Color(0xFFDDD8D1),
    surfaceContainerLowest = Color.White,
    surfaceContainerLow = Color(0xFFFAF8F5),
    surfaceContainer = Color.White,
    surfaceContainerHigh = Color(0xFFFAF8F5),
    surfaceContainerHighest = Color(0xFFE9E4DD)
)

private val DarkColors = darkColorScheme(
    primary = Brand.EmberBright,
    onPrimary = Color(0xFF2A0A00),
    primaryContainer = Color(0xFF4A2413),
    onPrimaryContainer = Color(0xFFFF9A6C),
    secondary = Color(0xFFC3C6D3),
    secondaryContainer = Color(0xFF4A2413),
    onSecondaryContainer = Color(0xFFFF9A6C),
    background = Brand.Graphite,
    onBackground = Color(0xFFF4F1EC),
    surface = Color(0xFF1B1E29),
    onSurface = Color(0xFFF4F1EC),
    surfaceVariant = Color(0xFF353A4A),
    onSurfaceVariant = Color(0xFFADB0BB),
    surfaceTint = Color(0xFF1B1E29),
    outlineVariant = Color(0xFF3B4050),
    surfaceContainerLowest = Brand.Graphite,
    surfaceContainerLow = Color(0xFF1B1E29),
    surfaceContainer = Color(0xFF252937),
    surfaceContainerHigh = Color(0xFF1F2330),
    surfaceContainerHighest = Color(0xFF353A4A)
)

@Composable
fun PDFoundryTheme(appearance: Appearance, content: @Composable () -> Unit) {
    val dark = when (appearance) {
        Appearance.System -> isSystemInDarkTheme()
        Appearance.Light -> false
        Appearance.Dark -> true
    }
    val window = LocalActivity.current?.window
    // The clock and the navigation buttons follow the app's colours, which need not be the system's.
    if (window != null) SideEffect {
        WindowCompat.getInsetsController(window, window.decorView).apply {
            isAppearanceLightStatusBars = !dark
            isAppearanceLightNavigationBars = !dark
        }
    }
    CompositionLocalProvider(LocalLook provides if (dark) DarkLook else LightLook) {
        MaterialTheme(colorScheme = if (dark) DarkColors else LightColors, content = content)
    }
}

// region Leaving the app: share, print, links

private fun Context.shareUri(file: File): Uri = FileProvider.getUriForFile(this, "$packageName.files", file)

fun Context.sharePdfs(files: List<File>) {
    if (files.isEmpty()) return
    val intent = if (files.size == 1) {
        Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, shareUri(files[0]))
    } else {
        Intent(Intent.ACTION_SEND_MULTIPLE).putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(files.map { shareUri(it) }))
    }
    intent.type = "application/pdf"
    intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    startActivity(Intent.createChooser(intent, null))
}

/** Shares pictures (Export as Images) through the system share sheet. */
fun Context.shareImages(files: List<File>, mime: String) {
    if (files.isEmpty()) return
    val uris = ArrayList(files.map { shareUri(it) })
    val intent = if (uris.size == 1) Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, uris[0])
    else Intent(Intent.ACTION_SEND_MULTIPLE).putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
    intent.type = mime
    intent.clipData = android.content.ClipData.newUri(contentResolver, files[0].name, uris[0]).apply { uris.drop(1).forEach { addItem(android.content.ClipData.Item(it)) } }
    intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    startActivity(Intent.createChooser(intent, null))
}

/** False when no app on the device can open [url]. */
fun Context.openUrl(url: String): Boolean =
    runCatching { startActivity(Intent(if (url.startsWith("mailto:", ignoreCase = true)) Intent.ACTION_SENDTO else Intent.ACTION_VIEW, Uri.parse(url).normalizeScheme()).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }.isSuccess

/** Sends the file to the system print dialog as it is. Must be called with an Activity context. */
fun Context.printPdf(file: File, name: String = file.name) {
    val manager = getSystemService(Context.PRINT_SERVICE) as? PrintManager ?: return
    val adapter = object : PrintDocumentAdapter() {
        override fun onLayout(old: PrintAttributes?, new: PrintAttributes?, signal: CancellationSignal?, callback: LayoutResultCallback, extras: Bundle?) {
            if (signal?.isCanceled == true) {
                callback.onLayoutCancelled()
                return
            }
            val info = PrintDocumentInfo.Builder(name).setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT).build()
            callback.onLayoutFinished(info, old != new)
        }

        override fun onWrite(pages: Array<out PageRange>?, destination: ParcelFileDescriptor, signal: CancellationSignal?, callback: WriteResultCallback) {
            // Called on the main thread, and answered there: only the copying happens elsewhere.
            val main = android.os.Handler(android.os.Looper.getMainLooper())
            Thread {
                val failure = runCatching {
                    file.inputStream().use { input ->
                        ParcelFileDescriptor.AutoCloseOutputStream(destination).use { input.copyTo(it) }
                    }
                }.exceptionOrNull()
                main.post {
                    when {
                        signal?.isCanceled == true -> callback.onWriteCancelled()
                        failure == null -> callback.onWriteFinished(arrayOf(PageRange.ALL_PAGES))
                        else -> callback.onWriteFailed(failure.message)
                    }
                }
            }.start()
        }
    }
    manager.print(name.removeSuffix(".pdf"), adapter, null)
}

// endregion

/**
 * Draws [content] with the system text size held at [max] times the standard size. For the fixed bars
 * (bottom tabs, the reader's tool bar, the page counter): their short labels have no room to grow, and at
 * 200% they wrapped, touched the screen edge or covered the page. Everything else follows the full size.
 */
@Composable
fun CappedTextSize(max: Float = 1.3f, content: @Composable () -> Unit) {
    val density = LocalDensity.current
    if (density.fontScale <= max) content()
    else CompositionLocalProvider(LocalDensity provides Density(density.density, max), content = content)
}

/**
 * An alert dialog that stays clear of the keyboard. Material's AlertDialog sits in a window that does not
 * shrink for the keyboard, so with large text or in landscape its buttons ended up under it. This one fills
 * the screen with a transparent window, pads it by the keyboard and system bars, and centres the same card
 * in what is left; [text] gets the room between the title and the buttons and should scroll if it is long.
 */
@Composable
fun KeyboardSafeAlertDialog(
    onDismissRequest: () -> Unit,
    title: @Composable () -> Unit,
    text: @Composable () -> Unit,
    confirmButton: @Composable () -> Unit,
    dismissButton: (@Composable () -> Unit)? = null,
    icon: (@Composable () -> Unit)? = null
) {
    Dialog(onDismissRequest, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        // Pointer input, not clickable: a clickable box would take the focus the first text field should get.
        BoxWithConstraints(
            Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { onDismissRequest() } }.safeDrawingPadding().padding(horizontal = 24.dp, vertical = 12.dp),
            contentAlignment = Alignment.Center
        ) {
            Surface(
                shape = AlertDialogDefaults.shape, color = AlertDialogDefaults.containerColor, tonalElevation = AlertDialogDefaults.TonalElevation,
                // Taps on the card are not taps outside it.
                modifier = Modifier.widthIn(min = 280.dp, max = 560.dp).pointerInput(Unit) { detectTapGestures { } }
            ) {
                // The keyboard on a phone held sideways: the title makes way, or nothing else would fit.
                val low = this@BoxWithConstraints.maxHeight < 240.dp
                Column(if (low) Modifier.padding(horizontal = 24.dp, vertical = 8.dp) else Modifier.padding(24.dp)) {
                    if (icon != null && !low) {
                        CompositionLocalProvider(LocalContentColor provides AlertDialogDefaults.iconContentColor) {
                            Box(Modifier.align(Alignment.CenterHorizontally).padding(bottom = 16.dp)) { icon() }
                        }
                    }
                    if (!low) CompositionLocalProvider(LocalContentColor provides AlertDialogDefaults.titleContentColor) {
                        ProvideTextStyle(MaterialTheme.typography.headlineSmall) {
                            Box(Modifier.align(if (icon != null) Alignment.CenterHorizontally else Alignment.Start).padding(bottom = 16.dp)) { title() }
                        }
                    }
                    CompositionLocalProvider(LocalContentColor provides AlertDialogDefaults.textContentColor) {
                        ProvideTextStyle(MaterialTheme.typography.bodyMedium) {
                            Box(Modifier.weight(1f, fill = false).padding(bottom = if (low) 0.dp else 16.dp)) { text() }
                        }
                    }
                    Row(Modifier.align(Alignment.End)) {
                        dismissButton?.invoke()
                        confirmButton()
                    }
                }
            }
        }
    }
}

/**
 * For a tool's sheet that stays while it is [working]: a tap beside it, a swipe or Back would otherwise hide the sheet, and
 * with it the progress and the result, while its window still covered the screen. Needs [workingSheetProperties] too.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun rememberWorkingSheetState(working: () -> Boolean): SheetState =
    rememberModalBottomSheetState(skipPartiallyExpanded = true, confirmValueChange = { it != SheetValue.Hidden || !working() })

/** Back is not even started while the sheet is [working]: its gesture makes the sheet smaller, and it would stay so. */
@OptIn(ExperimentalMaterial3Api::class)
fun workingSheetProperties(working: Boolean) = ModalBottomSheetProperties(shouldDismissOnBackPress = !working)

/**
 * What a tool's sheet holds: [content] scrolls when the window is low or the text large, and the [actions] stay
 * in sight below it. With next to no room (the keyboard on a phone held sideways) they follow the content, so
 * the field being typed in can be seen.
 */
@Composable
fun SheetBody(actions: @Composable ColumnScope.() -> Unit, content: @Composable ColumnScope.() -> Unit) {
    BoxWithConstraints(Modifier.navigationBarsPadding().padding(horizontal = 24.dp).padding(bottom = 20.dp)) {
        val pinned = maxHeight >= 200.dp
        Column {
            Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState())) {
                content()
                if (!pinned) actions()
            }
            if (pinned) actions()
        }
    }
}
