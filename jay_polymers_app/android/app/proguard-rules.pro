# Project-specific R8/ProGuard rules for Jay Polymers OMS.
# Flutter Gradle Plugin appends its own default rules and Android plugins ship
# consumer-rules.pro files merged automatically by AGP/R8.
# Keep rules narrowly scoped here; do not add blanket keeps or -dontwarn **.

# Retain application entry point and Flutter embedding callbacks.
-keep class com.jaypolymers.jay_polymers_app.MainActivity { *; }
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Preserve source file/line metadata for readable crash diagnostics.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# Preserve annotations required by AndroidX / Kotlin / runtime reflection.
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod

# Optional Play Core deferred-components classes referenced by Flutter embedding
# (FlutterPlayStoreSplitApplication / PlayStoreDeferredComponentManager).
# This app does not use Play Store deferred components.
-dontwarn com.google.android.play.core.splitcompat.SplitCompatApplication
-dontwarn com.google.android.play.core.splitinstall.SplitInstallException
-dontwarn com.google.android.play.core.splitinstall.SplitInstallManager
-dontwarn com.google.android.play.core.splitinstall.SplitInstallManagerFactory
-dontwarn com.google.android.play.core.splitinstall.SplitInstallRequest$Builder
-dontwarn com.google.android.play.core.splitinstall.SplitInstallRequest
-dontwarn com.google.android.play.core.splitinstall.SplitInstallSessionState
-dontwarn com.google.android.play.core.splitinstall.SplitInstallStateUpdatedListener
-dontwarn com.google.android.play.core.tasks.OnFailureListener
-dontwarn com.google.android.play.core.tasks.OnSuccessListener
-dontwarn com.google.android.play.core.tasks.Task
