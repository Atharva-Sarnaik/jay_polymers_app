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
    .filter { it.isNotBlank() }
    .map { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }
    .filter { it.startsWith("APP_ENV=") }
    .singleOrNull()
    ?.substringAfter("=")

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}
val storeFilePath = keystoreProperties.getProperty("storeFile")?.trim().orEmpty()
val storePasswordProp = keystoreProperties.getProperty("storePassword")?.trim().orEmpty()
val keyAliasProp = keystoreProperties.getProperty("keyAlias")?.trim().orEmpty()
val keyPasswordProp = keystoreProperties.getProperty("keyPassword")?.trim().orEmpty()
val resolvedStoreFile = if (storeFilePath.isNotEmpty()) file(storeFilePath) else null
val hasCompleteReleaseSigning = keystorePropertiesFile.exists() &&
    storeFilePath.isNotEmpty() &&
    storePasswordProp.isNotEmpty() &&
    keyAliasProp.isNotEmpty() &&
    keyPasswordProp.isNotEmpty() &&
    resolvedStoreFile != null &&
    resolvedStoreFile.isFile

gradle.taskGraph.whenReady {
    val runsRelease = allTasks.any { task ->
        task.project == project && (
            task.name.contains("Release", ignoreCase = true) ||
                task.name.startsWith("bundle", ignoreCase = true) && task.name.contains("Release", ignoreCase = true)
            )
    }
    if (runsRelease) {
        if (keystorePropertiesFile.exists() && !hasCompleteReleaseSigning) {
            throw GradleException(
                "android/key.properties exists but is incomplete or storeFile does not exist. " +
                    "Refusing to fall back to debug signing."
            )
        }
        if (appEnvironment == "production" && !hasCompleteReleaseSigning) {
            throw GradleException(
                "Production Android release build requires complete android/key.properties " +
                    "(storeFile, storePassword, keyAlias, keyPassword) and an existing keystore file. " +
                    "Silent debug signing fallback is disabled for production."
            )
        }
        if (appEnvironment != "production" && !hasCompleteReleaseSigning) {
            logger.warn(
                "Non-production (${appEnvironment ?: "local"}) release build is using debug signing " +
                    "for isolated R8 verification only. Never distribute this APK."
            )
        }
    }
}

// Shorebird uploads as part of its command. Gate the produced APK inside
// Gradle, including the actual publishing rebuild after the dry run.
if (System.getenv("JP_VERIFY_RELEASE_APK") == "1") {
    val verifyApk = tasks.register<Exec>("verifyProductionApk") {
        commandLine(
            "python3",
            rootProject.file("../../scripts/phase0/verify_release.py").absolutePath,
            layout.buildDirectory.file("outputs/apk/release/app-release.apk").get().asFile.absolutePath,
        )
    }
    tasks.matching { it.name == "assembleRelease" }.configureEach {
        require(appEnvironment == "production") { "Expected production dart-defines" }
        finalizedBy(verifyApk)
    }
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
            if (hasCompleteReleaseSigning) {
                storeFile = resolvedStoreFile
                storePassword = storePasswordProp
                keyAlias = keyAliasProp
                keyPassword = keyPasswordProp
            }
        }
    }

    buildTypes {
        release {
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            signingConfig = if (hasCompleteReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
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
