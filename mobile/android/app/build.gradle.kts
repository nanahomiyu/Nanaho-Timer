import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    kotlin("android")
    id("io.github.takahirom.roborazzi")
}

// Load signing config from keystore.properties (gitignored). If absent,
// the release build still completes but produces an unsigned APK;
// distributed release APKs are signed locally with the project keystore.
val keystorePropertiesFile = rootProject.file("keystore.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) {
        load(FileInputStream(keystorePropertiesFile))
    }
}
val keystoreConfigured = keystorePropertiesFile.exists()

// cargo-ndk builds the Android libraries before the JNI merge. The host
// JVM can load a native build of the same core via `nanaho.core.lib`.
val coreDir: File = rootProject.file("../../core")
val cargoHome: String = System.getenv("CARGO_HOME") ?: "${System.getProperty("user.home")}/.cargo"
val cargoPath: String = "$cargoHome/bin${File.pathSeparator}${System.getenv("PATH") ?: ""}"
// Absolute: Exec resolves the executable against the daemon's PATH, not the
// task environment, and a Gradle daemon started from an IDE may lack ~/.cargo/bin.
val exeSuffix: String = if (System.getProperty("os.name").startsWith("Windows")) ".exe" else ""
val cargoExe: String = "$cargoHome/bin/cargo$exeSuffix"
val rustJniLibs = layout.buildDirectory.dir("rustJniLibs")
val coreInputs = listOf("crates", "bindings/jni", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml", ".cargo")
// Cargo's output directory is pinned for every cargo call below, so a
// CARGO_TARGET_DIR in the environment (a shared cache) can never make these
// fixed paths pick up an older build.
val cargoTargetDir: File = coreDir.resolve("target")
val hostCoreLib: File = cargoTargetDir.resolve("release/" + System.mapLibraryName("nanaho_jni"))
// The timer digit subsets in assets/fonts/ttf are the single
// source; they are copied into the APK's assets/fonts/timer at
// build time instead of being committed twice. Inter stays the 1.2.x full
// Inter-Bold.ttf in src/main/assets (the default face, byte for byte).
val timerFontAssets = layout.buildDirectory.dir("generated/timerFontAssets")
val copyTimerFonts by tasks.registering(Copy::class) {
    description = "Copies the timer face subsets (except Inter) into the generated assets."
    from(rootProject.file("../../assets/fonts/ttf")) {
        include("NanahoTimer-*.ttf")
        exclude("NanahoTimer-Inter.ttf")
    }
    into(timerFontAssets.map { it.dir("fonts/timer") })
}
// The rounded UI faces used throughout setup are the TTF equivalents
// of the desktop WOFF2s. Copy them into
// the APK's assets/fonts/ui at build time from the single source.
val uiFontAssets = layout.buildDirectory.dir("generated/uiFontAssets")
val copyUiFonts by tasks.registering(Copy::class) {
    description = "Copies the rounded UI faces into the generated assets."
    from(rootProject.file("../../assets/fonts/ttf")) {
        include("NanahoUI-*.ttf")
    }
    into(uiFontAssets.map { it.dir("fonts/ui") })
}
// Copy the shared figure, texture, manifest, staging data, voice and notice.
// Without assets/mascot the app hides the mascot button.
val mascotAssets = layout.buildDirectory.dir("generated/mascotAssets")
// `-Pnanaho.noMascot` omits the mascot even when the assets are available.
val withMascot = !project.hasProperty("nanaho.noMascot")
val copyMascot by tasks.registering(Copy::class) {
    description = "Copies Nanaho's figure, manifest, staging data and voice into the generated assets."
    if (!withMascot) doFirst { delete(mascotAssets) }
    from(rootProject.file("../../assets/mascot")) {
        if (!withMascot) exclude("**")
        include("figure.json", "figure.webp", "manifest.json", "staging.json", "NOTICE.md", "voice/*.m4a")
    }
    into(mascotAssets.map { it.dir("mascot") })
}
// The practice court and its notice (assets/practice), at assets/practice/.
val practiceAssets = layout.buildDirectory.dir("generated/practiceAssets")
val copyPractice by tasks.registering(Copy::class) {
    description = "Copies the practice court and its notice into the generated assets."
    from(rootProject.file("../../assets/practice")) {
        include("court.webp", "NOTICE.md")
    }
    into(practiceAssets.map { it.dir("practice") })
}
// The licences of everything in the APK, at assets/THIRD_PARTY_NOTICES.txt.
val noticeAssets = layout.buildDirectory.dir("generated/noticeAssets")
val copyNotices by tasks.registering(Copy::class) {
    description = "Copies the third-party notices into the generated assets."
    from(rootProject.file("../../THIRD_PARTY_NOTICES.txt"))
    into(noticeAssets)
}
// Every ABI 1.2.x shipped (x86 included: a 32-bit x86 emulator without ARM
// translation must keep upgrading). The cargo-ndk build, the abiFilters and
// the packaged-library gate all read this one list.
val shippedAbis = listOf("arm64-v8a", "armeabi-v7a", "x86", "x86_64")

android {
    namespace = "com.allbtimer.overlay"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.allbtimer.overlay"
        minSdk = 26
        targetSdk = 36
versionCode = 8
versionName = "2.0.0"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        // The shared Rust core (libnanaho_jni.so) ships for these ABIs only.
        ndk {
            abiFilters += shippedAbis
        }
    }

    // NDK used by cargo-ndk for the Rust core (docs/android-build.md).
    ndkVersion = "27.2.12479018"

    sourceSets["main"].jniLibs.srcDir(rustJniLibs)
    sourceSets["main"].assets.srcDir(timerFontAssets)
    sourceSets["main"].assets.srcDir(uiFontAssets)
    sourceSets["main"].assets.srcDir(mascotAssets)
    sourceSets["main"].assets.srcDir(practiceAssets)
    sourceSets["main"].assets.srcDir(noticeAssets)

    signingConfigs {
        if (keystoreConfigured) {
            create("release") {
                storeFile = rootProject.file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Strip unused library code (Compose tooling, unreachable
            // material icons, AppCompat variants we never hit) so the
            // release APK ships at a sensible size and obfuscates the
            // domain classes. ``proguard-rules.pro`` pins the small
            // set of classes R8 cannot prove are reachable on its own.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            if (keystoreConfigured) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
        // Every Kotlin warning fails the build (main and test sources); a
        // deliberate use of a deprecated API carries its own @Suppress.
        allWarningsAsErrors = true
    }

    buildFeatures {
        viewBinding = true
        compose = true
        // The setup header shows "v<versionName>" via BuildConfig (AGP 8
        // defaults the class off).
        buildConfig = true
    }

    testOptions {
        unitTests {
            // Robolectric needs Android resources to inflate views on the JVM.
            isIncludeAndroidResources = true
        }
    }

    // Compose Compiler 1.5.15 is the last version in the legacy line that
    // pairs with Kotlin 1.9.25. Bumping Kotlin to 2.x would let us swap to
    // the dedicated `kotlin.plugin.compose`, but 1.5.15 keeps the rest of
    // the stack stable.
    composeOptions {
        kotlinCompilerExtensionVersion = "1.5.15"
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.appcompat:appcompat:1.7.0")
    implementation("com.google.android.material:material:1.12.0")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")

    // Jetpack Compose BOM 2024.10.01 ships Compose 1.7.x, the
    // runtime that pairs with compiler 1.5.15.
    val composeBom = platform("androidx.compose:compose-bom:2024.10.01")
    implementation(composeBom)
    androidTestImplementation(composeBom)
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    debugImplementation("androidx.compose.ui:ui-tooling")

    testImplementation("junit:junit:4.13.2")
    // The android.jar stub throws when the JVM reads JSON.
    testImplementation("org.json:json:20240303")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test-jvm:1.9.0")
    // Robolectric provides native graphics on the JVM. The plugin adds
    // the record and verify tasks.
    testImplementation("org.robolectric:robolectric:4.13")
    testImplementation("io.github.takahirom.roborazzi:roborazzi:1.26.0")
    testImplementation("io.github.takahirom.roborazzi:roborazzi-compose:1.26.0")
    testImplementation("androidx.test.ext:junit:1.2.1")
    testImplementation(composeBom)
    testImplementation("androidx.compose.ui:ui-test-junit4")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.6.1")
}

val cargoNdkBuild by tasks.registering(Exec::class) {
    description = "Cross-builds libnanaho_jni.so for every shipped ABI with cargo-ndk."
    workingDir = coreDir
    coreInputs.forEach { inputs.files(coreDir.resolve(it)) }
    outputs.dir(rustJniLibs)
    environment("PATH", cargoPath)
    environment("CARGO_TARGET_DIR", cargoTargetDir.absolutePath)
    doFirst {
        environment("ANDROID_NDK_HOME", android.ndkDirectory.absolutePath)
    }
    // A fresh output dir, so the ABI inventory below sees only this build.
    doFirst { rustJniLibs.get().asFile.deleteRecursively() }
    commandLine(
        listOf(cargoExe, "ndk", "--platform", "26") +
            shippedAbis.flatMap { listOf("-t", it) } +
            listOf("-o", rustJniLibs.get().asFile.absolutePath, "build", "--release", "--locked", "-p", "nanaho_jni"),
    )
    // Every undefined symbol must resolve in bionic libc (versioned @LIBC*).
    // A no_std .so can otherwise ship a dangling symbol that only fails at
    // System.loadLibrary on that ABI (armeabi-v7a once needed
    // rust_eh_personality).
    doLast {
        val nm = android.ndkDirectory.resolve("toolchains/llvm/prebuilt")
            .listFiles()?.map { it.resolve("bin/llvm-nm$exeSuffix") }?.firstOrNull { it.isFile }
            ?: throw GradleException("llvm-nm not found in the NDK")
        val built = rustJniLibs.get().asFile.walk().filter { it.name == "libnanaho_jni.so" }.toList()
        val inventory = built.map { it.parentFile.name }.sorted()
        if (inventory != shippedAbis.sorted()) {
            throw GradleException("libnanaho_jni.so ABIs $inventory, expected ${shippedAbis.sorted()}")
        }
        built.forEach { so ->
            val out = providers.exec {
                commandLine(nm.absolutePath, "-D", "--undefined-only", so.absolutePath)
            }.standardOutput.asText.get()
            val dangling = out.lines().map { it.trim().substringAfterLast(' ') }
                .filter { it.isNotEmpty() && !it.contains("@LIBC") }
            if (dangling.isNotEmpty()) {
                throw GradleException("${so.parentFile.name}/libnanaho_jni.so has unresolved symbols: $dangling")
            }
        }
    }
}

val cargoHostBuild by tasks.registering(Exec::class) {
    description = "Builds the host libnanaho_jni dylib the JVM unit tests load."
    workingDir = coreDir
    coreInputs.forEach { inputs.files(coreDir.resolve(it)) }
    outputs.file(hostCoreLib)
    environment("PATH", cargoPath)
    environment("CARGO_TARGET_DIR", cargoTargetDir.absolutePath)
    commandLine(cargoExe, "build", "--release", "--locked", "-p", "nanaho_jni")
}

tasks.configureEach {
    if (name.startsWith("merge") && name.endsWith("JniLibFolders")) {
        dependsOn(cargoNdkBuild)
    }
    if (name.startsWith("merge") && name.endsWith("Assets") || name.startsWith("generate") && name.endsWith("Assets") ||
        name == "preBuild"
    ) {
        dependsOn(copyTimerFonts)
        dependsOn(copyUiFonts)
        dependsOn(copyMascot)
        dependsOn(copyPractice)
        dependsOn(copyNotices)
    }
}

tasks.withType<Test>().configureEach {
    dependsOn(cargoHostBuild)
    maxHeapSize = "2g"
    // The path alone does not change when the library is rebuilt.
    inputs.file(hostCoreLib)
    inputs.file(coreDir.resolve("vectors/timer.json"))
    inputs.file(coreDir.resolve("vectors/sync.json"))
    inputs.file(coreDir.resolve("vectors/custom.json"))
    inputs.file(coreDir.resolve("vectors/practice.json"))
    systemProperty("nanaho.core.lib", hostCoreLib.absolutePath)
    testLogging { showStandardStreams = true }
    systemProperty("nanaho.core.vectors", coreDir.resolve("vectors/timer.json").absolutePath)
    systemProperty("nanaho.core.sync.vectors", coreDir.resolve("vectors/sync.json").absolutePath)
    systemProperty("nanaho.core.custom.vectors", coreDir.resolve("vectors/custom.json").absolutePath)
    systemProperty("nanaho.core.practice.vectors", coreDir.resolve("vectors/practice.json").absolutePath)
    // Track changes to the timer faces' ink metrics as well.
    val timerMetrics = rootProject.file("../../assets/fonts/timer-metrics.json")
    inputs.file(timerMetrics)
    systemProperty("nanaho.timer.metrics", timerMetrics.absolutePath)
}
