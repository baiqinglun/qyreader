import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release 签名：凭据在 android/key.properties（已 gitignore，自行备份）
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}
val releaseStoreFilePath = keystoreProperties.getProperty("storeFile")?.trim().orEmpty()
val releaseStorePassword = keystoreProperties.getProperty("storePassword")?.trim().orEmpty()
val releaseKeyAlias = keystoreProperties.getProperty("keyAlias")?.trim().orEmpty()
val releaseKeyPassword = keystoreProperties.getProperty("keyPassword")?.trim().orEmpty()
val releaseStoreFile = if (releaseStoreFilePath.isNotEmpty()) {
    rootProject.file(releaseStoreFilePath)
} else {
    null
}
val hasValidReleaseSigning = keystorePropertiesFile.exists() &&
    releaseStoreFile != null &&
    releaseStoreFile.exists() &&
    releaseStorePassword.isNotEmpty() &&
    releaseKeyAlias.isNotEmpty() &&
    releaseKeyPassword.isNotEmpty()
val allowDebugSigning = (project.findProperty("allowDebugSigning") as? String)
    ?.equals("true", ignoreCase = true) == true

gradle.taskGraph.whenReady {
    val runsReleaseTask = allTasks.any {
        it.project == project && it.name.contains("Release")
    }
    if (runsReleaseTask && !hasValidReleaseSigning && !allowDebugSigning) {
        val reason = when {
            !keystorePropertiesFile.exists() ->
                "Missing android/key.properties."
            releaseStoreFile == null || !releaseStoreFile.exists() ->
                "Release keystore file not found: ${releaseStoreFilePath.ifEmpty { "<empty>" }}"
            else ->
                "android/key.properties is missing required signing fields (storeFile, storePassword, keyAlias, keyPassword)."
        }
        throw GradleException(
            "$reason Refusing to silently fall back to debug signing for a release build. " +
                "Configure android/key.properties and the keystore, or pass -PallowDebugSigning=true explicitly for local testing."
        )
    }
}

android {
    namespace = "com.qyreader.qy_reader"
    // flutter_secure_storage 需要 compileSdk 36
    compileSdk = maxOf(flutter.compileSdkVersion, 36)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.qyreader.qy_reader"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // flutter_tts 要求 minSdk >= 24（TTS 引擎 API 约束）
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (hasValidReleaseSigning) {
                storeFile = releaseStoreFile
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // 有正式签名配置时使用正式签名；缺失时中止 release 构建，
            // 仅在显式传入 -PallowDebugSigning=true 时允许回退 debug 签名。
            signingConfig = if (hasValidReleaseSigning) {
                signingConfigs.getByName("release")
            } else if (allowDebugSigning) {
                signingConfigs.getByName("debug")
            } else {
                null
            }
        }
    }

    packaging {
        // minSdk >= 23 时 AGP 默认存未压缩 .so（安装快、包体大近一倍）。
        // 本项目侧载分发，体积优先，恢复传统压缩打包。
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

flutter {
    source = "../.."
}
