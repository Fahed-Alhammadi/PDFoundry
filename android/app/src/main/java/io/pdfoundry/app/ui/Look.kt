package io.pdfoundry.app.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ProvideTextStyle
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/*
 * The look, as in the desktop app: clear panels of glass over a field of warm light. What lies on the field is
 * see-through ([glass]); what floats over a document or a list ([BottomPanel], [TabBar], menus, sheets) is solid, or the
 * text below would show through it. Nothing is blurred.
 */

/** What the look needs beyond Material's colours. */
@Immutable
data class Look(val glass: Color, val line: Color, val ground: Color, val ember: Color, val light: Color, val coal: Brush)

internal val LightLook = Look(
    glass = Color.White.copy(alpha = 0.72f), line = Color(0x1C16181F), ground = Color(0xFFF4F0EA), ember = Brand.Ember.copy(alpha = 0.2f), light = Color(0x73FFC299),
    coal = Brush.verticalGradient(listOf(Color(0xFF363C50), Color(0xFF1B1E29)))
)
internal val DarkLook = Look(
    glass = Color(0x992B3042), line = Color(0x24FFFFFF), ground = Brand.Graphite, ember = Brand.Ember.copy(alpha = 0.34f), light = Color(0x8C485070),
    coal = Brush.verticalGradient(listOf(Color(0xFF5A6076), Color(0xFF3C4156)))
)
val LocalLook = staticCompositionLocalOf { LightLook }

/** The height at the bottom that the floating tabs cover: lists go on below them, with this much room at their end. */
val LocalBottomRoom = compositionLocalOf { 0.dp }

/** The field of light behind the whole app: ember from the foot, a paler light from the top. */
@Composable
fun Modifier.field(): Modifier {
    val look = LocalLook.current
    return drawBehind {
        drawRect(look.ground)
        glow(look.ember, Offset(0f, size.height), size.width * 0.95f, size.height * 0.42f)
        glow(look.light, Offset(size.width, 0f), size.width * 0.85f, size.height * 0.36f)
    }
}

private fun DrawScope.glow(color: Color, at: Offset, wide: Float, high: Float) {
    if (wide <= 0f || high <= 0f) return
    scale(1f, high / wide, at) { drawCircle(Brush.radialGradient(listOf(color, color.copy(alpha = 0f)), at, wide), wide, at) }
}

/** A clear panel. */
@Composable
fun Modifier.glass(shape: Shape): Modifier {
    val look = LocalLook.current
    return clip(shape).background(look.glass).border(1.dp, look.line, shape)
}

val PanelShape = RoundedCornerShape(22.dp)

/** The colours of the tiles behind white symbols: the brand's ember, steel and graphite. */
enum class Tile { Ember, Steel, Coal }

@Composable
fun Tile.brush(): Brush = when (this) {
    Tile.Ember -> EmberTile
    Tile.Steel -> SteelTile
    Tile.Coal -> LocalLook.current.coal
}

private val EmberTile = Brush.verticalGradient(listOf(Color(0xFFF0632C), Color(0xFFD64A16)))
private val SteelTile = Brush.verticalGradient(listOf(Color(0xFF58617D), Color(0xFF3A4159)))

/** A screen on the field. Without a [bottomBar] of its own its content and messages keep clear of the floating tabs. */
@Composable
fun AppScaffold(
    topBar: @Composable () -> Unit = {},
    bottomBar: (@Composable () -> Unit)? = null,
    snackbarHost: @Composable () -> Unit = {},
    floatingActionButton: @Composable () -> Unit = {},
    content: @Composable (PaddingValues) -> Unit
) {
    val room = LocalBottomRoom.current
    Scaffold(
        topBar = topBar,
        bottomBar = { if (bottomBar != null) bottomBar() else if (room > 0.dp) Spacer(Modifier.height(room)) },
        snackbarHost = snackbarHost,
        floatingActionButton = floatingActionButton,
        containerColor = Color.Transparent,
        contentColor = MaterialTheme.colorScheme.onBackground,
        content = content
    )
}

/** The bar at the top: a floating panel, or for the three tabs only their large name on the field. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AppBar(title: @Composable () -> Unit, navigationIcon: @Composable () -> Unit = {}, actions: @Composable RowScope.() -> Unit = {}, floating: Boolean = true) {
    val clear = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent, scrolledContainerColor = Color.Transparent)
    if (!floating) TopAppBar(title, navigationIcon = navigationIcon, actions = actions, colors = clear)
    else Box(Modifier.windowInsetsPadding(TopAppBarDefaults.windowInsets).padding(start = 10.dp, end = 10.dp, top = 2.dp, bottom = 8.dp).glass(RoundedCornerShape(28.dp))) {
        val name = MaterialTheme.typography.titleLarge.copy(fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        TopAppBar({ ProvideTextStyle(name, title) }, navigationIcon = navigationIcon, actions = actions, colors = clear, windowInsets = WindowInsets(0), expandedHeight = 60.dp)
    }
}

/** The floating panel of tools at the bottom of a screen, above the tabs where there are any. */
@Composable
fun BottomPanel(content: @Composable () -> Unit) {
    val room = LocalBottomRoom.current
    Box(Modifier.fillMaxWidth().then(if (room > 0.dp) Modifier.padding(bottom = room) else Modifier.windowInsetsPadding(bottomBarInsets())).padding(start = 10.dp, end = 10.dp, top = 4.dp, bottom = 8.dp)) {
        Floating(RoundedCornerShape(26.dp), Modifier.fillMaxWidth(), content)
    }
}

/** What floats over a document or a list: solid, with a shadow. */
@Composable
fun Floating(shape: Shape, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Surface(modifier, shape = shape, color = MaterialTheme.colorScheme.surfaceContainer, shadowElevation = 8.dp, border = BorderStroke(1.dp, LocalLook.current.line), content = content)
}

/** Documents, Tools and Settings. */
@Composable
fun TabBar(tab: Int, onTab: (Int) -> Unit) {
    Box(Modifier.fillMaxWidth().windowInsetsPadding(bottomBarInsets()).padding(start = 14.dp, end = 14.dp, top = 4.dp, bottom = 8.dp), contentAlignment = Alignment.Center) {
        Floating(RoundedCornerShape(32.dp), Modifier.widthIn(max = 520.dp)) {
            Row(Modifier.fillMaxWidth().padding(5.dp).selectableGroup(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                TabButton(Icons.Filled.Description, "Documents", tab == 0) { onTab(0) }
                TabButton(Icons.Filled.GridView, "Tools", tab == 1) { onTab(1) }
                TabButton(Icons.Filled.Settings, "Settings", tab == 2) { onTab(2) }
            }
        }
    }
}

@Composable
private fun RowScope.TabButton(icon: ImageVector, label: String, selected: Boolean, onClick: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val ink = if (selected) colors.onSecondaryContainer else colors.onSurfaceVariant
    Column(
        Modifier.weight(1f).clip(RoundedCornerShape(27.dp)).background(if (selected) colors.secondaryContainer else Color.Transparent)
            .selectable(selected = selected, role = Role.Tab, onClick = onClick).padding(vertical = 7.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Icon(icon, null, Modifier.size(24.dp), tint = ink)
        CappedTextSize { Text(label, color = ink, style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold, maxLines = 1, modifier = Modifier.padding(top = 2.dp)) }
    }
}

/** A white symbol on a tile of the brand's colours. */
@Composable
fun SymbolTile(icon: ImageVector, tile: Tile, size: Dp) {
    Box(Modifier.size(size).clip(RoundedCornerShape(size * 0.29f)).background(tile.brush()), contentAlignment = Alignment.Center) {
        Icon(icon, null, tint = Color.White, modifier = Modifier.size(size * 0.59f))
    }
}
