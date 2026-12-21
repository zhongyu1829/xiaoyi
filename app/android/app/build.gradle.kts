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
    implementation("com.github.gkonovalov.android-vad:webrtc:2.0.10@aar")
    implementation("com.google.ai.edge.litert:litert:1.4.1")
    implementation("net.java.dev.jna:jna:5.18.1@aar")
    implementation("com.alphacephei:vosk-android:0.3.75@aar")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
}

// The build machine fetches and verifies models. The phone needs no download.
fun prepareModel(taskName: String, filename: String, url: String, expected: String) = tasks.register(taskName) {
    val archive = file("src/main/assets/$filename")
    inputs.property("modelChecksum", expected)
    inputs.property("modelUrl", url)
    outputs.file(archive)
    doLast {
        archive.parentFile.mkdirs()
        val source = if (archive.isFile) archive else {
            val download = temporaryDir.resolve(archive.name)
            URI(url).toURL().openConnection().apply {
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
            "Model checksum mismatch: $source"
        }
        if (source != archive) source.copyTo(archive, overwrite = true)
    }
}
val chineseModel = prepareModel(
    "prepareChineseModel", "vosk-model-small-cn-0.22.zip",
    "https://alphacephei.com/vosk/models/vosk-model-small-cn-0.22.zip",
    "3af8b0e7e0f835ae9d414ce5df580237a3cfb08d586c9fbbb0f7ff29ad5b14ba"
)
val photoModel = prepareModel(
    "preparePhotoModel", "mobilenet_v3_small.tflite",
    "https://storage.googleapis.com/mediapipe-models/image_embedder/mobilenet_v3_small/float32/1/mobilenet_v3_small.tflite",
    "bbbb4c51a55a53905af1daec995ca1aae355046f8839bb8c9f5ce9271394bc40"
)
tasks.named("preBuild") { dependsOn(chineseModel, photoModel) }
