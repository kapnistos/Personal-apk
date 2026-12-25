import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The editions of Ember (lib/core/build_switches.dart). Flutter hands every --dart-define on to Gradle, so the same switch
// decides about the Dart code and about the Android side.
val dartDefines = (findProperty("dart-defines") as String?).orEmpty().split(",").filter { it.isNotEmpty() }
    .map { String(Base64.getDecoder().decode(it)) }
val withAirPods = "AIRPODS=false" !in dartDefines
val withBankLinks = "BANK_LINKS=false" !in dartDefines

android {
    namespace = "app.hub.personal"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // -Pdemo builds the demo app: its own package and name, so it installs beside the real
        // one with its own database, filled from assets/demo/hub.sqlite.
        applicationId = if (project.hasProperty("demo")) "app.hub.demo" else "app.hub.personal"
        manifestPlaceholders["appLabel"] = if (project.hasProperty("demo")) "Ember demo" else "Ember"
        manifestPlaceholders["bankCallback"] = if (withBankLinks) "eb-callback" else "connected"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        // Pinned, not Flutter's own: from 37 on, Android blocks the home network until the person allows it
        // (ACCESS_LOCAL_NETWORK), which would stop sync. Google Play asks for 36 since 31 August 2026.
        targetSdk = 36
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        // An APK for one kind of processor gets a number on top of it (arm64: 2000), an app bundle does not. CI passes the
        // same number for the bundle, so the one on Google Play never counts lower than Ember.apk of the same run.
        versionCode = flutter.versionCode + (System.getenv("HUB_VERSION_CODE_OFFSET")?.toInt() ?: 0)
        versionName = flutter.versionName
    }

    sourceSets {
        getByName("main").java.directories.add(if (withAirPods) "src/airpods/kotlin" else "src/noairpods/kotlin")
        // Only what is given to other people is built without, so debug keeps its own manifest.
        if (!withAirPods) getByName("release").manifest.srcFile("src/noairpods/AndroidManifest.xml")
    }

    // Release key comes from CI secrets when present. Without them the debug
    // key is used; CI caches it so new builds still install over old ones.
    val keystorePath = System.getenv("HUB_KEYSTORE_PATH")
    signingConfigs {
        if (keystorePath != null) {
            create("release") {
                storeFile = file(keystorePath)
                storePassword = System.getenv("HUB_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("HUB_KEY_ALIAS")
                keyPassword = System.getenv("HUB_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (keystorePath != null) "release" else "debug")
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

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // FileProvider, for opening a kept file in another app.
    implementation("androidx.core:core:1.13.1")
}
