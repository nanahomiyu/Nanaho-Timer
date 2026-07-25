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

android {
    namespace = "com.allbtimer.overlay"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.allbtimer.overlay"
        minSdk = 26
        targetSdk = 36
versionCode = 7
versionName = "1.2.1"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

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
            // Robolectric screenshot tests (Roborazzi) inflate real
            // resources on the JVM — no emulator involved.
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

    // Jetpack Compose — BOM 2024.10.01 ships Compose 1.7.x which is the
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
    // JVM screenshot tests: Robolectric native graphics + Roborazzi
    // (record/verify tasks: `recordRoborazziDebug` / `verifyRoborazziDebug`).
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
