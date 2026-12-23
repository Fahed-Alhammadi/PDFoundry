import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// Release signing comes from keystore.properties (git-ignored). Without it, release builds are unsigned.
val keystoreProps = Properties().apply {
    val f = rootProject.file("keystore.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

android {
    namespace = "io.pdfoundry.app"
    // 37.1: the Compose BOM requires it. Only the compile SDK; targetSdk (the behaviour) stays 36.
    compileSdk {
        version = release(37) { minorApiLevel = 1 }
    }

    defaultConfig {
        applicationId = "io.pdfoundry.app"
        minSdk = 26
        targetSdk = 36
        // CI sets VERSION_CODE for Play uploads (every upload needs a higher number); local builds use 1.
        versionCode = System.getenv("VERSION_CODE")?.toIntOrNull() ?: 1
        versionName = "1.3.2"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        if (keystoreProps.isNotEmpty()) {
            create("release") {
                storeFile = rootProject.file(keystoreProps.getProperty("storeFile"))
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        // Installs next to the Play version (a different signing key) for testing.
        debug {
            applicationIdSuffix = ".debug"
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.findByName("release")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    androidResources {
        localeFilters += listOf("en")
        // OCR language data is copied out of the APK as is (stored, not compressed).
        noCompress += listOf("traineddata")
    }
}

kotlin {
    compilerOptions { jvmTarget = JvmTarget.JVM_17 }
}

// About shows the license and the release notes offline: both are copied from the repository into the app's assets
// (about/LICENSE, about/whatsnew), so there is one source for each.
abstract class AboutFiles : DefaultTask() {
    @get:InputFile abstract val license: RegularFileProperty
    @get:InputFile abstract val notes: RegularFileProperty
    @get:OutputDirectory abstract val output: DirectoryProperty

    @TaskAction
    fun copy() {
        val dir = File(output.get().asFile, "about")
        dir.deleteRecursively()
        dir.mkdirs()
        license.get().asFile.copyTo(File(dir, "LICENSE"))
        notes.get().asFile.copyTo(File(dir, "whatsnew"))
    }
}

val aboutFiles = tasks.register<AboutFiles>("aboutFiles") {
    license.set(rootProject.layout.projectDirectory.file("../LICENSE"))
    notes.set(rootProject.layout.projectDirectory.file("whatsnew/whatsnew-en-US"))
}

androidComponents {
    onVariants { variant -> variant.sources.assets?.addGeneratedSourceDirectory(aboutFiles, AboutFiles::output) }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2026.12.00")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.13.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.11.1")
    implementation("androidx.core:core-ktx:1.20.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
    // PDF editing: merge, page operations, and drawing onto pages (Apache 2.0).
    implementation("com.tom-roush:pdfbox-android:2.0.27.0")
    // Document scanner (Google Play services). It shows its own camera UI and needs no camera permission.
    implementation("com.google.android.gms:play-services-mlkit-document-scanner:16.0.0")
    // Make Searchable: Tesseract OCR (Apache 2.0), on the device, with bundled English and Arabic data.
    implementation("cz.adaptech.tesseract4android:tesseract4android:4.9.0")

    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
}
