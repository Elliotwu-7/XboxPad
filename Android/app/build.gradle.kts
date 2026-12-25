import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

fun loadSigningEnv(): Map<String, String> {
    val map = mutableMapOf<String, String>()
    val envFile = File(System.getProperty("user.home"), ".config/lkstore-keys/xboxpad-z10-release.env")
    if (envFile.isFile) {
        envFile.readLines().forEach { raw ->
            val line = raw.trim()
            if (line.isNotEmpty() && !line.startsWith("#") && line.contains("=")) {
                val idx = line.indexOf('=')
                val key = line.substring(0, idx).trim()
                val value = line.substring(idx + 1).trim().removeSurrounding("\"").removeSurrounding("'")
                map[key] = value
            }
        }
    }
    listOf("KEYSTORE_FILE", "KEYSTORE_PASSWORD", "KEY_ALIAS", "KEY_PASSWORD").forEach { key ->
        System.getenv("XBOXPAD_$key")?.takeIf { it.isNotBlank() }?.let { map[key] = it }
    }
    return map
}

val releaseSigningEnv = loadSigningEnv()
val releaseKeystorePath = releaseSigningEnv["KEYSTORE_FILE"]
    ?: File(System.getProperty("user.home"), ".config/lkstore-keys/xboxpad-z10-release.jks").absolutePath
val hasReleaseKeystore = File(releaseKeystorePath).isFile &&
    !releaseSigningEnv["KEYSTORE_PASSWORD"].isNullOrBlank() &&
    !releaseSigningEnv["KEY_ALIAS"].isNullOrBlank() &&
    !releaseSigningEnv["KEY_PASSWORD"].isNullOrBlank()

android {
    namespace = "site.lynkco.xboxpad.z10"
    compileSdk = 34
    ndkVersion = (findProperty("xboxpad.ndkVersion") as String?) ?: "28.2.13676358"

    defaultConfig {
        applicationId = "site.lynkco.xboxpad.z10"
        minSdk = 29
        targetSdk = 34
        versionCode = 5
        versionName = "1.0.4-z10"

        ndk {
            abiFilters += listOf("x86_64")
        }

        externalNativeBuild {
            cmake {
                cppFlags += listOf("-std=c++17", "-O2", "-fexceptions", "-frtti")
                arguments += listOf("-DANDROID_STL=c++_shared")
            }
        }
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = File(releaseKeystorePath)
                storePassword = releaseSigningEnv["KEYSTORE_PASSWORD"]
                keyAlias = releaseSigningEnv["KEY_ALIAS"]
                keyPassword = releaseSigningEnv["KEY_PASSWORD"]
                enableV1Signing = false
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        debug {
            isDebuggable = true
            isMinifyEnabled = false
        }
        release {
            isDebuggable = false
            isMinifyEnabled = false
            isShrinkResources = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            if (hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.appcompat:appcompat:1.7.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("com.google.zxing:core:3.5.3")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
