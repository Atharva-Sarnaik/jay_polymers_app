import java.io.FileInputStream
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Keep test installs away from the client's package and pending device data.
val appEnvironment = providers.gradleProperty("dart-defines").orNull.orEmpty()
    .split(",")
    .map { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }
    .filter { it.startsWith("APP_ENV=") }
    .singleOrNull()
    ?.substringAfter("=")

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

android {
    namespace = "com.jaypolymers.jay_polymers_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.jaypolymers.jay_polymers_app"
        if (appEnvironment != "production") {
            applicationIdSuffix = if (appEnvironment == "staging") ".staging" else ".local"
        }
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            val storeFilePath = keystoreProperties.getProperty("storeFile")
            if (storeFilePath != null) {
                storeFile = file(storeFilePath)
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

// Defer checks until a release is actually requested so debug builds remain keyless.
tasks.matching { it.name == "preReleaseBuild" || it.name == "validateSigningRelease" }.configureEach {
    doFirst {
        check(listOf("storeFile", "keyAlias", "keyPassword", "storePassword").all {
            !keystoreProperties.getProperty(it).isNullOrBlank()
        }) { "Release signing requires android/key.properties and a managed keystore." }
        val alias = keystoreProperties.getProperty("keyAlias")
        val store = file(keystoreProperties.getProperty("storeFile"))
        check(store.isFile && !store.name.equals("debug.keystore", ignoreCase = true) &&
            !alias.equals("androiddebugkey", ignoreCase = true)) {
            "Missing release keystore or debug signing identity configured."
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
