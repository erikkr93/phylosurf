import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

val releaseStorePath = (keystoreProperties.getProperty("storeFile")
    ?: System.getenv("ANDROID_KEYSTORE_PATH"))
    ?.trim()
    ?.takeIf { it.isNotEmpty() }
val releaseStoreFile = releaseStorePath?.let { path ->
    val candidate = file(path)
    if (candidate.isAbsolute || candidate.exists()) candidate else rootProject.file(path)
}
val releaseStorePassword = (keystoreProperties.getProperty("storePassword")
    ?: System.getenv("ANDROID_KEYSTORE_PASSWORD"))
    ?.takeIf { it.isNotEmpty() }
val releaseKeyAlias = (keystoreProperties.getProperty("keyAlias")
    ?: System.getenv("ANDROID_KEY_ALIAS"))
    ?.trim()
    ?.takeIf { it.isNotEmpty() }
val releaseKeyPassword = (keystoreProperties.getProperty("keyPassword")
    ?: System.getenv("ANDROID_KEY_PASSWORD"))
    ?.takeIf { it.isNotEmpty() }
val hasReleaseSigning = releaseStoreFile != null &&
    releaseStoreFile.exists() &&
    releaseStorePassword != null &&
    releaseKeyAlias != null &&
    releaseKeyPassword != null

android {
    namespace = "io.github.erikkr93.phylosurf"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.erikkr93.phylosurf"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = maxOf(flutter.minSdkVersion, 21)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = releaseStoreFile
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
                storeType = "PKCS12"
            }
        }
    }

    buildTypes {
        release {
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            } else {
                val isCiReleaseTag = System.getenv("GITHUB_ACTIONS") == "true" &&
                    (System.getenv("GITHUB_REF") ?: "").startsWith("refs/tags/v")
                val requestsReleaseTask = gradle.startParameter.taskNames.any {
                    it.contains("release", ignoreCase = true)
                }
                if (isCiReleaseTag && requestsReleaseTask) {
                    throw GradleException(
                        "Android release signing is not configured for tag release build. " +
                            "Set ANDROID_KEYSTORE_BASE64, ANDROID_KEYSTORE_PASSWORD, " +
                            "ANDROID_KEY_ALIAS, and ANDROID_KEY_PASSWORD in GitHub Actions Secrets."
                    )
                }
                // Fall back to debug signing for local `flutter run --release` and non-tag CI runs.
                signingConfig = signingConfigs.getByName("debug")
            }
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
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
    val cameraxVersion = "1.4.2"
    implementation("androidx.camera:camera-core:$cameraxVersion")
    implementation("androidx.camera:camera-camera2:$cameraxVersion")
    implementation("androidx.camera:camera-lifecycle:$cameraxVersion")
    implementation("androidx.camera:camera-view:$cameraxVersion")
    implementation("com.google.mlkit:text-recognition:16.0.1")
}

tasks.configureEach {
    if (name == "assembleRelease") {
        doLast {
            val outDir = rootProject.layout.buildDirectory.dir("app/outputs/flutter-apk").get().asFile
            if (outDir.exists()) {
                outDir.listFiles { f ->
                    f.name != "app-release.apk" &&
                        f.name.startsWith("app-") &&
                        f.name.endsWith("-release.apk")
                }?.forEach { src ->
                    val targetName = src.name
                        .removePrefix("app-")
                        .replace("-release.apk", ".apk")
                    src.copyTo(file("${outDir.path}/phylosurf-$targetName"), overwrite = true)
                }
                val universal = file("${outDir.path}/app-release.apk")
                if (universal.exists()) {
                    universal.copyTo(file("${outDir.path}/phylosurf.apk"), overwrite = true)
                }
            }
        }
    }
}
