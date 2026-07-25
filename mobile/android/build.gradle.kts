plugins {
    id("com.android.application") version "8.7.3" apply false
    kotlin("android") version "1.9.25" apply false
    // Roborazzi 1.26.x is the JVM-screenshot line built against Kotlin
    // 1.9 — do not bump past the last Kotlin-1.9-compatible release while
    // the app stays on Kotlin 1.9.25 (see the Compose Compiler pairing
    // note in app/build.gradle.kts composeOptions).
    id("io.github.takahirom.roborazzi") version "1.26.0" apply false
}
