import java.net.URI
import java.security.MessageDigest

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.zhongyu.xiaoyi"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "27.0.12077973"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        applicationId = "com.zhongyu.xiaoyi"
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64") }
    }

    androidResources { noCompress += "zip" }

    buildTypes {
        release {
            // Personal installations only. Keep the same local key for updates.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("net.java.dev.jna:jna:5.18.1@aar")
    implementation("com.alphacephei:vosk-android:0.3.75@aar")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
}

// Keep model weights out of git. Only the build machine needs to fetch the archive.
val voiceArchive = file("src/main/assets/vosk-model-small-cn-0.22.zip")
val chineseModel = tasks.register("prepareChineseModel") {
    val expected = "3af8b0e7e0f835ae9d414ce5df580237a3cfb08d586c9fbbb0f7ff29ad5b14ba"
    inputs.property("modelChecksum", expected)
    outputs.file(voiceArchive)
    doLast {
        val archive = voiceArchive
        archive.parentFile.mkdirs()
        val source = if (archive.isFile) archive else {
            val download = temporaryDir.resolve(archive.name)
            val url = URI("https://alphacephei.com/vosk/models/${archive.name}").toURL()
            url.openConnection().apply {
                connectTimeout = 15000
                readTimeout = 60000
            }.getInputStream().use { input ->
                download.outputStream().use { input.copyTo(it) }
            }
            download
        }
        val digest = MessageDigest.getInstance("SHA-256")
        source.inputStream().buffered().use { stream ->
            val bytes = ByteArray(65536)
            while (true) {
                val count = stream.read(bytes)
                if (count < 0) break
                digest.update(bytes, 0, count)
            }
        }
        check(digest.digest().joinToString("") { "%02x".format(it) } == expected) {
            "Chinese model checksum mismatch: $source"
        }
        if (source != archive) source.copyTo(archive, overwrite = true)
    }
}
tasks.named("preBuild") { dependsOn(chineseModel) }
