# Nanaho Timer R8 keep rules.
#
# The release build runs through R8 (``isMinifyEnabled = true``) to strip
# unused library code (Compose tooling, unused material icons, AppCompat
# variants we never reach) and shrink the APK. These rules pin the few
# things R8 cannot prove are reachable on its own.
#
# Defaults from ``proguard-android-optimize.txt`` already keep:
#   - Activities, Services, BroadcastReceivers, ContentProviders, Application
#   - Anything referenced from XML layouts (ViewBinding-resolved views)
#   - Anything annotated with @Keep
#   - native methods, enum values()/valueOf(), Parcelable CREATOR
#
# Compose supplies its own consumer rules for the runtime and UI internals.

# 1. App-package data classes ------------------------------------------------
#
# ``ConfigStore`` reads ``OffsetCache`` field-by-field directly (no
# reflection / no JSON serializer), so strictly speaking R8 does not need
# these kept. Pin them anyway as a defensive contract: the cross-platform
# warm-start cache schema is intentionally open to refactor. A later
# refactor that introduces ``kotlinx.serialization`` or Gson would
# silently break without these. Same logic for ``TimerConfig`` and the
# clock state types.
-keep class com.allbtimer.overlay.TimerConfig { *; }
-keep class com.allbtimer.overlay.OffsetCache { *; }
-keep class com.allbtimer.overlay.ClockStatus { *; }
-keep class com.allbtimer.overlay.SessionTimeline { *; }
# The Rust core's JNI entry points bind by symbol name
# (Java_com_allbtimer_overlay_NanahoCore_*), so the class and its native
# method names must survive obfuscation.
-keep class com.allbtimer.overlay.NanahoCore { native <methods>; }
-keepclassmembers class com.allbtimer.overlay.** {
    public <init>(...);
}

# 2. Coroutines --------------------------------------------------------------
-keepnames class kotlinx.coroutines.internal.MainDispatcherFactory {}
-keepnames class kotlinx.coroutines.android.AndroidDispatcherFactory {}
-keepclassmembers class kotlinx.coroutines.** {
    volatile <fields>;
}

# 3. ViewBinding-generated classes ------------------------------------------
#
# AGP keeps the binding classes themselves but R8 may strip the
# generated ``ActivityFullscreenTimerBinding.bind(View)`` static
# accessors when they look unused at the bytecode level (the call site
# is in the inflated layout XML).
-keep class com.allbtimer.overlay.databinding.** { *; }

# 4. Suppress noisy warnings -------------------------------------------------
-dontwarn org.jetbrains.annotations.**
-dontwarn kotlinx.coroutines.debug.**
