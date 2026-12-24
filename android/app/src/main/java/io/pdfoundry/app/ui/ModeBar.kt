package io.pdfoundry.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Redo
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.Abc
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.CalendarToday
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Draw
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.FormatStrikethrough
import androidx.compose.material.icons.filled.FormatUnderlined
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.HistoryEdu
import androidx.compose.material.icons.filled.TextFields
import androidx.compose.material.icons.outlined.BorderColor
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.pdfoundry.app.data.Mark
import io.pdfoundry.app.data.ShapeKind
import androidx.compose.material.icons.automirrored.filled.ArrowRightAlt
import androidx.compose.material.icons.filled.FormatColorFill
import androidx.compose.material.icons.filled.HorizontalRule
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.outlined.Category
import androidx.compose.material.icons.outlined.ChatBubbleOutline
import androidx.compose.material.icons.outlined.Circle
import androidx.compose.material.icons.outlined.CropSquare
import androidx.compose.material3.HorizontalDivider
import io.pdfoundry.app.data.TextMark

/** A highlight colour, as on iOS. */
data class HighlightColor(val name: String, val argb: Int)

val HighlightColors = listOf(
    HighlightColor("Yellow", android.graphics.Color.argb(128, 255, 204, 0)),
    HighlightColor("Green", android.graphics.Color.argb(102, 52, 199, 89)),
    HighlightColor("Pink", android.graphics.Color.argb(102, 255, 45, 85)),
    HighlightColor("Blue", android.graphics.Color.argb(89, 0, 122, 255))
)

/** Shape colours: the brand's graphite (the default) and the four highlight colours, opaque. */
val ShapeColors = listOf(HighlightColor("Graphite", io.pdfoundry.app.data.MarkInk)) +
    HighlightColors.map { it.copy(argb = it.argb or 0xFF000000.toInt()) }

/** Underline and strikethrough are drawn in red. */
val MarkRed: Int = android.graphics.Color.rgb(255, 59, 48)

/**
 * The reader's bottom bar. Reading: Markup, Fill & Sign, Pages, Undo and Redo. In a mode: close (×), that
 * mode's tools, and Undo and Redo, always at the right end. Markup shows all its eight tools with their names, on
 * two rows where one is too narrow. Fill & Sign: Signature, Initials, Text, Date, ✓, ✗;
 * where the bar is too narrow for all of them (most phones, or large text), ✓ and ✗ share one "Mark" menu, and on
 * the smallest phones Initials, Date, ✓ and ✗ share one "More" menu, so Signature and Text keep whole labels.
 */
@Composable
fun ModeBar(
    mode: ToolMode,
    canUndo: Boolean,
    canRedo: Boolean = false,
    onRedo: () -> Unit = {},
    onMode: (ToolMode) -> Unit,
    onPages: () -> Unit,
    onUndo: () -> Unit,
    onTextMark: (TextMark, Int) -> Unit,
    onText: () -> Unit,
    onDraw: () -> Unit,
    onSignature: () -> Unit,
    onInitials: () -> Unit = {},
    onDate: () -> Unit = {},
    onMark: (Mark) -> Unit = {},
    onShape: (ShapeKind, Int) -> Unit = { _, _ -> },
    onComment: () -> Unit = {},
    onRedact: () -> Unit = {},
    highlight: HighlightColor = HighlightColors.first()
) {
    Surface(tonalElevation = 3.dp) {
        BoxWithConstraints {
            // With large text the tools go on two rows, so every one keeps its name; a wide window has room in one.
            val twoRows = largeText() && maxWidth < 600.dp
            val foldMarks = maxWidth < 480.dp || largeText()
            // A 320 dp phone has room for six buttons with readable labels: ×, Signature, Text, More, Undo, Redo.
            val foldFillSign = maxWidth < FillSignFoldWidth && !twoRows
            // Markup has eight tools: two rows on a phone. Held sideways it has little height and room for one row.
            val low = with(LocalDensity.current) { LocalWindowInfo.current.containerSize.height.toDp() } < 480.dp
            val markupRows = mode == ToolMode.Markup && maxWidth < if (low) 600.dp else 720.dp
            val undo: @Composable RowScope.() -> Unit = { ToolButton(Icons.AutoMirrored.Filled.Undo, "Undo", enabled = canUndo, onClick = onUndo) }
            val tools = buildList<@Composable RowScope.() -> Unit> {
                when (mode) {
                    ToolMode.None -> {
                        add { ToolButton(Icons.Filled.Edit, "Markup") { onMode(ToolMode.Markup) } }
                        add { ToolButton(Icons.Filled.HistoryEdu, "Fill & Sign") { onMode(ToolMode.FillSign) } }
                        add { ToolButton(Icons.Filled.GridView, "Pages", onClick = onPages) }
                    }
                    ToolMode.Markup -> {
                        if (!markupRows) add { CloseButton("Close Markup", false) { onMode(ToolMode.None) } }
                        // Its colours are in the tool, which starts with the one used last.
                        add { ToolButton(Icons.Outlined.BorderColor, "Highlight") { onTextMark(TextMark.Highlight, highlight.argb) } }
                        add { ToolButton(Icons.Filled.FormatUnderlined, "Underline") { onTextMark(TextMark.Underline, MarkRed) } }
                        add { ToolButton(Icons.Filled.FormatStrikethrough, "Strikethrough") { onTextMark(TextMark.Strikethrough, MarkRed) } }
                        add { ToolButton(Icons.Filled.TextFields, "Text", onClick = onText) }
                        // Undo ends the first row, Redo the second.
                        if (markupRows) add(undo)
                        add { ToolButton(Icons.Filled.Draw, "Draw", onClick = onDraw) }
                        add { ShapesButton(onShape) }
                        add { ToolButton(Icons.Outlined.ChatBubbleOutline, "Comment", onClick = onComment) }
                        add { ToolButton(Icons.Filled.FormatColorFill, "Redact", onClick = onRedact) }
                    }
                    ToolMode.FillSign -> {
                        add { CloseButton("Close Fill & Sign", twoRows) { onMode(ToolMode.None) } }
                        add { ToolButton(SignatureIcon, "Signature", onClick = onSignature) }
                        if (foldFillSign) {
                            add { ToolButton(Icons.Filled.TextFields, "Text", onClick = onText) }
                            add { MoreFillSignButton(onInitials = onInitials, onDate = onDate, onMark = onMark) }
                        } else {
                            add { ToolButton(Icons.Filled.Abc, "Initials", onClick = onInitials) }
                            add { ToolButton(Icons.Filled.TextFields, "Text", onClick = onText) }
                            add { ToolButton(Icons.Filled.CalendarToday, "Date", onClick = onDate) }
                            if (foldMarks) {
                                add { MarkButton(onMark) }
                            } else {
                                add { ToolButton(Icons.Filled.Check, Mark.Check.label) { onMark(Mark.Check) } }
                                add { ToolButton(Icons.Filled.Close, Mark.Cross.label) { onMark(Mark.Cross) } }
                            }
                        }
                    }
                }
                if (!markupRows) add(undo)
                add { ToolButton(Icons.AutoMirrored.Filled.Redo, "Redo", enabled = canRedo, onClick = onRedo) }
            }
            // Reading has five buttons: enough room in one row at any text size, on two lines each if needed.
            if (markupRows) ToolRows(tools, true) { CloseButton("Close Markup", false) { onMode(ToolMode.None) } }
            else ToolRows(tools, twoRows && mode == ToolMode.FillSign)
        }
    }
}

/** What can be done with the text selected in the reader. [onMark] is null when the document can't be changed. */
@Composable
internal fun SelectionBar(onClose: () -> Unit, onCopy: () -> Unit, onShare: () -> Unit, onMark: ((TextMark) -> Unit)?) {
    Surface(tonalElevation = 3.dp) {
        BoxWithConstraints {
            val twoRows = largeText() && maxWidth < 600.dp && onMark != null
            ToolRows(buildList {
                add { CloseButton("End the selection", twoRows, onClose) }
                add { ToolButton(Icons.Filled.ContentCopy, "Copy", onClick = onCopy) }
                if (onMark != null) {
                    add { ToolButton(Icons.Outlined.BorderColor, "Highlight") { onMark(TextMark.Highlight) } }
                    add { ToolButton(Icons.Filled.FormatUnderlined, "Underline") { onMark(TextMark.Underline) } }
                    add { ToolButton(Icons.Filled.FormatStrikethrough, "Strikethrough") { onMark(TextMark.Strikethrough) } }
                }
                add { ToolButton(Icons.Filled.Share, "Share", onClick = onShare) }
            }, twoRows)
        }
    }
}

/** The [tools] of a bottom bar on one or [two] rows, beside [close] if there is one. A shorter second row lies in the middle. */
@Composable
internal fun ToolRows(tools: List<@Composable RowScope.() -> Unit>, two: Boolean, close: (@Composable RowScope.() -> Unit)? = null) {
    // On a phone held sideways the camera's cutout is at one end of the bar.
    val insets = WindowInsets.navigationBars.union(WindowInsets.displayCutout.only(WindowInsetsSides.Horizontal))
    Row(Modifier.fillMaxWidth().windowInsetsPadding(insets).heightIn(min = 72.dp).padding(horizontal = 4.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        close?.invoke(this)
        Column(Modifier.weight(1f)) {
            val columns = if (two) (tools.size + 1) / 2 else tools.size
            for (row in tools.chunked(columns)) {
                val side = (columns - row.size) / 2f
                // From the top, so the icons stay in line when a label takes two lines.
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
                    if (side > 0) Spacer(Modifier.weight(side))
                    row.forEach { it() }
                    if (side > 0) Spacer(Modifier.weight(side))
                }
            }
        }
    }
}

/** Shapes▾: Rectangle, Ellipse, Line, Arrow, and the colour they are drawn in (graphite to start with). */
@Composable
private fun RowScope.ShapesButton(onPick: (ShapeKind, Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    var color by remember { mutableStateOf(ShapeColors.first()) }
    Box(Modifier.weight(1f)) {
        Row { ToolButton(Icons.Outlined.Category, "Shapes", trailing = Icons.Filled.ArrowDropDown) { open = true } }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            ShapeKind.entries.forEach { kind ->
                DropdownMenuItem(
                    text = { Text(kind.label) },
                    leadingIcon = { Icon(kind.icon(), null) },
                    onClick = { open = false; onPick(kind, color.argb) }
                )
            }
            HorizontalDivider()
            ShapeColors.forEach { option ->
                DropdownMenuItem(
                    text = { Text(option.name) },
                    leadingIcon = { Box(Modifier.size(22.dp).clip(CircleShape).background(Color(option.argb)).semantics { role = Role.Image }) },
                    trailingIcon = { if (option == color) Icon(Icons.Filled.Check, "Selected") },
                    // Picking a colour keeps the menu open, so a shape can be picked next.
                    onClick = { color = option }
                )
            }
        }
    }
}

private fun ShapeKind.icon(): ImageVector = when (this) {
    ShapeKind.Rectangle -> Icons.Outlined.CropSquare
    ShapeKind.Ellipse -> Icons.Outlined.Circle
    ShapeKind.Line -> Icons.Filled.HorizontalRule
    ShapeKind.Arrow -> Icons.AutoMirrored.Filled.ArrowRightAlt
}

/** Below this width Fill & Sign keeps Signature and Text and puts Initials, Date, ✓ and ✗ under More. */
val FillSignFoldWidth = 400.dp

/** Fill & Sign's less used tools on the smallest phones. */
@Composable
private fun RowScope.MoreFillSignButton(onInitials: () -> Unit, onDate: () -> Unit, onMark: (Mark) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box(Modifier.weight(1f)) {
        Row { ToolButton(Icons.Filled.MoreHoriz, "More", trailing = Icons.Filled.ArrowDropDown) { open = true } }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuItem(text = { Text("Initials") }, leadingIcon = { Icon(Icons.Filled.Abc, null) }, onClick = { open = false; onInitials() })
            DropdownMenuItem(text = { Text("Date") }, leadingIcon = { Icon(Icons.Filled.CalendarToday, null) }, onClick = { open = false; onDate() })
            DropdownMenuItem(text = { Text(Mark.Check.label) }, leadingIcon = { Icon(Icons.Filled.Check, null) }, onClick = { open = false; onMark(Mark.Check) })
            DropdownMenuItem(text = { Text(Mark.Cross.label) }, leadingIcon = { Icon(Icons.Filled.Close, null) }, onClick = { open = false; onMark(Mark.Cross) })
        }
    }
}

/** ✓ and ✗ under one button, for a narrow bar. */
@Composable
private fun RowScope.MarkButton(onPick: (Mark) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box(Modifier.weight(1f)) {
        Row { ToolButton(Icons.Filled.Check, "Mark", trailing = Icons.Filled.ArrowDropDown) { open = true } }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuItem(text = { Text(Mark.Check.label) }, leadingIcon = { Icon(Icons.Filled.Check, null) }, onClick = { open = false; onPick(Mark.Check) })
            DropdownMenuItem(text = { Text(Mark.Cross.label) }, leadingIcon = { Icon(Icons.Filled.Close, null) }, onClick = { open = false; onPick(Mark.Cross) })
        }
    }
}

/** Accessibility text sizes. */
@Composable
private fun largeText(): Boolean = LocalDensity.current.fontScale >= 1.3f

/**
 * A labelled tool: icon above a one-line label that shrinks to fit its share of the bar. At accessibility
 * text sizes a label of several words may wrap onto two lines.
 */
@Composable
fun RowScope.ToolButton(icon: ImageVector, label: String, enabled: Boolean = true, trailing: ImageVector? = null, onClick: () -> Unit) {
    val tint = if (enabled) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.35f)
    // One word shrinks instead: wrapped, it broke in the middle ("Commen-t").
    val wraps = largeText() && ' ' in label
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
        modifier = Modifier.weight(1f).heightIn(min = 56.dp).clip(RoundedCornerShape(12.dp))
            .clickable(enabled = enabled, onClickLabel = label, role = Role.Button, onClick = onClick)
            .padding(horizontal = 2.dp, vertical = 6.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, tint = tint, modifier = Modifier.size(24.dp))
            if (trailing != null) Icon(trailing, null, tint = tint, modifier = Modifier.size(16.dp))
        }
        // The label's text size stops at 1.3×: at 200% "Fill & Sign" wrapped and pushed its icon out of line.
        CappedTextSize {
            val density = LocalDensity.current
            // No extra space between the letters: it does not shrink with them, and cut "Strikethrough" off at 320 dp.
            val base = MaterialTheme.typography.labelSmall.copy(letterSpacing = 0.sp)
            Text(
                label,
                style = base,
                color = tint,
                maxLines = if (wraps) 2 else 1,
                softWrap = wraps,
                textAlign = TextAlign.Center,
                // Shrinks a long label ("Strikethrough") on a narrow phone instead of cutting it off.
                autoSize = TextAutoSize.StepBased(minFontSize = (8f / density.fontScale).sp, maxFontSize = base.fontSize, stepSize = 0.5.sp),
                modifier = Modifier.padding(top = 2.dp)
            )
        }
    }
}

@Composable
private fun RowScope.CloseButton(label: String, wide: Boolean, onClick: () -> Unit) {
    // [wide]: as wide as the tools beside it, so two rows line up.
    IconButton(onClick = onClick, modifier = Modifier.align(Alignment.CenterVertically).then(if (wide) Modifier.weight(1f) else Modifier.widthIn(min = 44.dp))) {
        Box(Modifier.size(34.dp).clip(CircleShape).background(MaterialTheme.colorScheme.surfaceVariant), contentAlignment = Alignment.Center) {
            Icon(Icons.Filled.Close, label, Modifier.size(20.dp))
        }
    }
}
