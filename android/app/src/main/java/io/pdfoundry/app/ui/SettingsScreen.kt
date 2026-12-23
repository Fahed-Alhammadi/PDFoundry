package io.pdfoundry.app.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.widget.Toast
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.outlined.Article
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.outlined.Code
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Abc
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowOutward
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Contrast
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Storage
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Feedback
import androidx.compose.material.icons.outlined.Language
import androidx.compose.material.icons.outlined.PrivacyTip
import androidx.compose.material.icons.outlined.StarOutline
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.pdfoundry.app.BuildConfig
import io.pdfoundry.app.R
import io.pdfoundry.app.app
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import io.pdfoundry.app.data.AppInfo
import io.pdfoundry.app.data.Appearance
import io.pdfoundry.app.data.formatSize
import java.util.Calendar

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen() {
    val context = LocalContext.current
    val settings = context.app.settings
    val store = context.app.store
    val signatures = context.app.signatures
    var page by rememberSaveable { mutableStateOf("root") }
    var appearanceMenu by remember { mutableStateOf(false) }

    when (page) {
        "about" -> {
            BackHandler { page = "root" }
            AboutScreen(onBack = { page = "root" }, onOpen = { page = it })
            return
        }
        in AboutText.entries.map { it.name } -> {
            BackHandler { page = "about" }
            AboutTextScreen(AboutText.valueOf(page), onBack = { page = "about" })
            return
        }
        "signatures", "initials" -> {
            BackHandler { page = "root" }
            SavedSignaturesScreen(if (page == "initials") SignatureKind.Initials else SignatureKind.Signature, onBack = { page = "root" })
            return
        }
    }

    Scaffold(topBar = { TopAppBar(title = { Text("Settings", fontWeight = FontWeight.Bold) }) }) { padding ->
        Column(Modifier.padding(top = padding.calculateTopPadding()).fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
            SettingsGroup {
                Box {
                    SettingsRow(Icons.Filled.Contrast, Color(0xFF5E5CE6), "Appearance", value = settings.appearance.title) { appearanceMenu = true }
                    DropdownMenu(expanded = appearanceMenu, onDismissRequest = { appearanceMenu = false }) {
                        Appearance.entries.forEach { option ->
                            DropdownMenuItem(text = { Text(option.title) }, onClick = { settings.update(option); appearanceMenu = false })
                        }
                    }
                }
            }
            Column {
                SettingsGroup {
                    SettingsRow(SignatureIcon, Brand.Ember, "Signatures", value = signatures.signatures.size.takeIf { it > 0 }?.toString(), chevron = true) { page = "signatures" }
                    HorizontalDivider(Modifier.padding(start = 60.dp))
                    SettingsRow(Icons.Filled.Abc, Color(0xFF5B6478), "Initials", value = context.app.initials.signatures.size.takeIf { it > 0 }?.toString(), chevron = true) { page = "initials" }
                    HorizontalDivider(Modifier.padding(start = 60.dp))
                    SettingsRow(Icons.Filled.Storage, Color(0xFF8E8E93), "Documents", value = "${store.items.size} · ${formatSize(store.items.sumOf { it.size })}")
                }
                Text(
                    "Scans, new PDFs and received files are stored on this device, inside PDFoundry. Files you open from elsewhere stay where they are; when one can't be changed there, PDFoundry works on a copy in Documents. Use Share to send a copy anywhere else.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp)
                )
            }
            SettingsGroup {
                SettingsRow(Icons.Filled.Info, Brand.Steel, "About ${AppInfo.NAME}", chevron = true) { page = "about" }
            }
        }
    }
}

@Composable
private fun SettingsGroup(content: @Composable () -> Unit) {
    Surface(shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainerLow, tonalElevation = 1.dp) {
        Column { content() }
    }
}

/** A Settings row: a white symbol on a coloured rounded tile, a title, and an optional value. */
@Composable
private fun SettingsRow(icon: ImageVector, tile: Color, title: String, value: String? = null, chevron: Boolean = false, onClick: (() -> Unit)? = null) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier).padding(horizontal = 16.dp, vertical = 14.dp)
    ) {
        Box(Modifier.size(30.dp).clip(RoundedCornerShape(8.dp)).background(tile), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = Color.White, modifier = Modifier.size(18.dp))
        }
        Text(title, Modifier.weight(1f).padding(start = 14.dp), style = MaterialTheme.typography.bodyLarge)
        if (value != null) Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (chevron) Icon(Icons.Filled.ChevronRight, null, tint = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(start = 6.dp))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SavedSignaturesScreen(kind: SignatureKind, onBack: () -> Unit) {
    val app = LocalContext.current.app
    val initials = kind == SignatureKind.Initials
    val store = if (initials) app.initials else app.signatures
    var adding by remember { mutableStateOf(false) }
    var picture by remember { mutableStateOf<android.graphics.Bitmap?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val chooseImage = rememberSignatureImageChooser { image ->
        error = if (image == null) SIGNATURE_IMAGE_UNREADABLE else null
        picture = image
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(if (initials) "Initials" else "Signatures") },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },
                actions = {
                    IconButton(onClick = { error = null; chooseImage() }) { Icon(ChooseImageIcon, "Choose image") }
                    IconButton(onClick = { error = null; adding = true }) { Icon(Icons.Filled.Add, kind.newTitle) }
                }
            )
        }
    ) { padding ->
        Column(Modifier.padding(top = padding.calculateTopPadding()).fillMaxSize().padding(16.dp)) {
            if (!adding && picture == null) SignatureImageError(error)
            if (store.signatures.isEmpty() && store.deleted == null) {
                Column(Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(SignatureIcon, null, Modifier.size(52.dp), tint = MaterialTheme.colorScheme.outline)
                    Spacer(Modifier.height(12.dp))
                    Text(if (initials) "No initials" else "No signatures", style = MaterialTheme.typography.titleLarge)
                    Text(if (initials) "Draw your initials, or choose a picture of them, once and reuse them in any document." else "Draw your signature, or choose a picture of it, once and reuse it in any document.", textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            } else {
                SignatureList(kind, modifier = Modifier.weight(1f))
                Text(if (initials) "Initials are stored only on this device." else "Signatures are stored only on this device.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 8.dp))
            }
        }
    }
    if (adding) {
        ModalBottomSheet(onDismissRequest = { adding = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
            Column(Modifier.navigationBarsPadding().padding(horizontal = 20.dp).padding(bottom = 16.dp)) {
                SignaturePad(kind, action = kind.save, showSave = false, onChooseImage = { adding = false; error = null; chooseImage() }, onUse = { image, _ ->
                    app.scope.launch(Dispatchers.IO) { store.add(image) }
                    adding = false
                })
            }
        }
    }
    picture?.let { chosen ->
        ModalBottomSheet(onDismissRequest = { picture = null }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
            Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 24.dp)) {
                SignatureImagePreview(kind, chosen, action = kind.save, showSave = false, onUse = { image, _ ->
                    app.scope.launch(Dispatchers.IO) { store.add(image) }
                    picture = null
                }, onCancel = { picture = null })
            }
        }
    }
}

// region About

/** About PDFoundry, in the layout every app of the developer shares: brand panel, Support, Project, Legal, footer. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AboutScreen(onBack: () -> Unit, onOpen: (String) -> Unit) {
    val context = LocalContext.current
    val year = Calendar.getInstance().get(Calendar.YEAR)
    Scaffold(
        topBar = {
            TopAppBar(title = { Text("About ${AppInfo.NAME}") }, navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } })
        }
    ) { padding ->
        Box(Modifier.padding(top = padding.calculateTopPadding()).fillMaxSize().verticalScroll(rememberScrollState()), contentAlignment = Alignment.TopCenter) {
            Column(Modifier.widthIn(max = 620.dp).fillMaxWidth().padding(16.dp).navigationBarsPadding(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                BrandPanel()
                AboutSection("Support") {
                    LinkRow(Icons.AutoMirrored.Outlined.MenuBook, "Help and documentation") { context.openUrl(AppInfo.HELP) }
                    HorizontalDivider(Modifier.padding(start = 56.dp))
                    LinkRow(Icons.Outlined.Feedback, "Send feedback") { context.openUrl(AppInfo.FEEDBACK) }
                    HorizontalDivider(Modifier.padding(start = 56.dp))
                    LinkRow(Icons.Outlined.StarOutline, "Rate ${AppInfo.NAME}") { context.openUrl(AppInfo.PLAY_LISTING) }
                }
                AboutSection("Project") {
                    LinkRow(Icons.Outlined.Language, "Official website") { context.openUrl(AppInfo.WEBSITE) }
                    HorizontalDivider(Modifier.padding(start = 56.dp))
                    LinkRow(Icons.Outlined.Code, "Source code") { context.openUrl(AppInfo.SOURCE) }
                    if (context.hasAsset(AboutText.WhatsNew.asset)) {
                        HorizontalDivider(Modifier.padding(start = 56.dp))
                        ScreenRow(Icons.Outlined.AutoAwesome, "What's new") { onOpen(AboutText.WhatsNew.name) }
                    }
                }
                AboutSection("Legal") {
                    LinkRow(Icons.Outlined.PrivacyTip, "Privacy policy") { context.openUrl(AppInfo.PRIVACY) }
                    if (context.hasAsset(AboutText.License.asset)) {
                        HorizontalDivider(Modifier.padding(start = 56.dp))
                        ScreenRow(Icons.Outlined.Description, "Software license", detail = "MIT") { onOpen(AboutText.License.name) }
                    }
                    if (context.hasAsset(AboutText.Notices.asset)) {
                        HorizontalDivider(Modifier.padding(start = 56.dp))
                        ScreenRow(Icons.AutoMirrored.Outlined.Article, "Third-party licenses") { onOpen(AboutText.Notices.name) }
                    }
                }
                Text(
                    "© $year Fahed Alhammadi", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(top = 16.dp, bottom = 8.dp)
                )
            }
        }
    }
}

/** The texts About shows inside the app, bundled so they open offline. */
enum class AboutText(val asset: String) {
    WhatsNew("about/whatsnew"), License("about/LICENSE"), Notices("third-party-notices.txt");

    fun title(): String = when (this) {
        WhatsNew -> "What's new in ${BuildConfig.VERSION_NAME}"
        License -> "Software license"
        Notices -> "Third-party licenses"
    }
}

private fun Context.hasAsset(path: String): Boolean = runCatching { assets.open(path).close() }.isSuccess

private fun Context.readAsset(path: String): String = runCatching { assets.open(path).bufferedReader().use { it.readText() }.trim() }.getOrDefault("")

/** A bundled text (release notes, license), readable offline. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AboutTextScreen(text: AboutText, onBack: () -> Unit) {
    val context = LocalContext.current
    val body = remember(text) { context.readAsset(text.asset) }
    Scaffold(
        topBar = {
            TopAppBar(title = { Text(text.title()) }, navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } })
        }
    ) { padding ->
        Box(Modifier.padding(top = padding.calculateTopPadding()).fillMaxSize().verticalScroll(rememberScrollState()), contentAlignment = Alignment.TopCenter) {
            SelectionContainer {
                Text(body, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.widthIn(max = 620.dp).fillMaxWidth().padding(20.dp).navigationBarsPadding())
            }
        }
    }
}

/** A labelled group of About rows. */
@Composable
private fun AboutSection(title: String, content: @Composable () -> Unit) {
    Column {
        Text(
            title, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 8.dp).semantics { heading() }
        )
        SettingsGroup(content)
    }
}

/** The one bold element on About: the app's mark on its dark brand colour. */
@Composable
private fun BrandPanel() {
    val context = LocalContext.current
    val version = BuildConfig.VERSION_NAME
    Box(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp))
            .background(Brush.linearGradient(listOf(Brand.Graphite, Brand.Steel)))
            .background(Brush.verticalGradient(0f to Color.Transparent, 1f to Brand.Ember.copy(alpha = 0.55f)))
    ) {
        // A faint oversized page as the brand motif.
        Icon(Icons.Outlined.Description, null, tint = Color.White.copy(alpha = 0.05f), modifier = Modifier.align(Alignment.CenterEnd).offset(x = 50.dp, y = 16.dp).size(190.dp).rotate(-14f))
        Column(Modifier.fillMaxWidth().padding(vertical = 22.dp, horizontal = 20.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Image(
                painterResource(R.drawable.brand_logo), null,
                Modifier.size(72.dp).shadow(12.dp, RoundedCornerShape(17.dp)).clip(RoundedCornerShape(17.dp)).border(1.dp, Color.White.copy(alpha = 0.18f), RoundedCornerShape(17.dp))
            )
            Spacer(Modifier.height(10.dp))
            Text(AppInfo.NAME, color = Color.White, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, modifier = Modifier.semantics { heading() })
            Text(
                "Version $version",
                color = Brand.EmberLight, style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.heightIn(min = 48.dp).clip(RoundedCornerShape(50))
                    .clickable(onClickLabel = "Copy the version number", role = Role.Button) { context.copyVersion(version) }
                    .padding(vertical = 12.dp)
                    .clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = 0.12f)).padding(horizontal = 12.dp, vertical = 5.dp)
            )
            Text("Developed by Fahed Alhammadi", color = Color.White.copy(alpha = 0.7f), style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center)
        }
    }
}

/** Copies the version and confirms it (Android 13 and later confirm a copy themselves). */
private fun Context.copyVersion(version: String) {
    val clipboard = getSystemService(ClipboardManager::class.java) ?: return
    clipboard.setPrimaryClip(ClipData.newPlainText("${AppInfo.NAME} version", version))
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) Toast.makeText(this, "Version copied", Toast.LENGTH_SHORT).show()
}

/** A row that opens a page outside the app. */
@Composable
private fun LinkRow(icon: ImageVector, title: String, onClick: () -> Unit) {
    AboutRow(icon, title, null, Icons.Filled.ArrowOutward, "Open outside the app", onClick)
}

/** A row that opens a screen inside the app. */
@Composable
private fun ScreenRow(icon: ImageVector, title: String, detail: String? = null, onClick: () -> Unit) {
    AboutRow(icon, title, detail, Icons.AutoMirrored.Filled.KeyboardArrowRight, null, onClick)
}

@Composable
private fun AboutRow(icon: ImageVector, title: String, detail: String?, trailing: ImageVector, clickLabel: String?, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(onClickLabel = clickLabel, role = Role.Button, onClick = onClick).padding(horizontal = 16.dp, vertical = 14.dp)
    ) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.width(26.dp))
        Text(title, Modifier.weight(1f).padding(start = 14.dp), style = MaterialTheme.typography.bodyLarge)
        if (detail != null) Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 8.dp))
        Icon(trailing, null, tint = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(start = 6.dp).size(18.dp))
    }
}

// endregion
