import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.paattu.paattu"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.paattu.paattu"
        // 24 for ML Kit's subject segmentation (the 3D cover).
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Release signing: android/key.properties (storeFile, storePassword,
    // keyAlias, keyPassword) or the PAATTU_KEYSTORE* environment variables
    // (CI). Without either, release builds use the debug key.
    val keyProps = Properties().apply {
        val file = rootProject.file("key.properties")
        if (file.exists()) file.inputStream().use { load(it) }
    }
    fun signing(prop: String, env: String): String? = keyProps.getProperty(prop) ?: System.getenv(env)
    val storePath = signing("storeFile", "PAATTU_KEYSTORE")

    signingConfigs {
        if (storePath != null) {
            create("release") {
                storeFile = file(storePath)
                storePassword = signing("storePassword", "PAATTU_KEYSTORE_PASSWORD")
                keyAlias = signing("keyAlias", "PAATTU_KEY_ALIAS")
                keyPassword = signing("keyPassword", "PAATTU_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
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
    // Cast 23 requires MediaRouter for API 37. This app compiles against 36.
    implementation("com.google.android.gms:play-services-cast-framework:22.3.1")
    constraints {
        implementation("com.google.guava:guava:33.7.2-android") {
            because("Require the Android fix for CVE-2026-102554")
        }
    }
}
