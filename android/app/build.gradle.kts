import java.util.Base64

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// Тег релиза (например, v1.1.1) передаётся из CI через переменную окружения TAG.
val releaseTag: String? = System.getenv("TAG")?.takeIf { it.isNotBlank() }

android {
    namespace = "app.bloodplayer"
    compileSdk = 35

    defaultConfig {
        applicationId = "app.bloodplayer"
        minSdk = 26
        targetSdk = 35
        val runNumber: Int = System.getenv("GITHUB_RUN_NUMBER")?.toIntOrNull()?.coerceIn(0, 999) ?: 0
        versionCode = releaseTag?.let { parseVersionCode(it) * 1000 + runNumber } ?: 1
        versionName = releaseTag?.removePrefix("v") ?: "0.1.0"
        buildConfigField("long", "BUILD_TIME_MS", "${System.currentTimeMillis()}L")
        vectorDrawables {
            useSupportLibrary = true
        }
    }

    // Release-подпись: keystore приходит из GitHub Secrets как base64.
    // Пока секреты не заданы — сборка подписывается debug-ключом (fallback).
    signingConfigs {
        val keystoreBase64 = signingEnv("BLOODPLAYER_KEYSTORE_BASE64")
        if (keystoreBase64 != null) {
            create("release") {
                val keystoreFile = layout.buildDirectory.file("generated/release.keystore").get().asFile
                keystoreFile.parentFile.mkdirs()
                keystoreFile.writeBytes(Base64.getDecoder().decode(keystoreBase64))
                storeFile = keystoreFile
                storeType = "PKCS12"
                storePassword = signingEnv("BLOODPLAYER_KEYSTORE_PASSWORD").orEmpty()
                keyAlias = signingEnv("BLOODPLAYER_KEY_ALIAS") ?: "bloodplayer"
                keyPassword = signingEnv("BLOODPLAYER_KEY_PASSWORD").orEmpty()
            }
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
        }
    }

    packaging {
        resources {
            excludes += setOf(
                "/META-INF/{AL2.0,LGPL2.1}",
                "DebugProbesKt.bin",
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
}

dependencies {
    implementation(project(":core:designsystem"))
    implementation(project(":core:audio"))
    implementation(project(":core:model"))
    implementation(project(":core:data"))
    implementation(project(":core:network"))
    implementation(project(":core:visualizers"))

    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.ui)
    implementation(libs.androidx.ui.graphics)
    implementation(libs.androidx.ui.tooling.preview)
    implementation(libs.androidx.material3)
    implementation(libs.androidx.material.icons.extended)
    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.compose)

    // Аудио (Этап 1): ExoPlayer + MediaSession
    implementation(libs.androidx.media3.exoplayer)
    implementation(libs.androidx.media3.session)
    implementation(libs.androidx.media3.common)
    implementation(libs.kotlinx.coroutines.android)

    // Безопасное хранилище токена (Этап 3)
    implementation(libs.androidx.security.crypto)

    // Обложки и дисковый кэш (Этап 4)
    implementation(libs.coil.compose)
    implementation(libs.coil.network.okhttp)
    implementation(libs.okhttp)

    debugImplementation(libs.androidx.ui.tooling)

    testImplementation(libs.junit)
    androidTestImplementation(libs.androidx.junit)
    androidTestImplementation(libs.androidx.espresso.core)
}

/** Значение секрета подписи: сначала переменная окружения, затем gradle-свойство. */
fun signingEnv(name: String): String? =
    System.getenv(name)?.takeIf { it.isNotBlank() }
        ?: (project.findProperty(name) as String?)?.takeIf { it.isNotBlank() }

/** v1.2.3 → 10203; некорректный/пустой тег → 1. */
fun parseVersionCode(tag: String): Int {
    val parts = tag.removePrefix("v").substringBefore("-").split(".")
        .mapNotNull { it.toIntOrNull() }
    if (parts.isEmpty()) return 1
    val padded = parts + listOf(0, 0, 0)
    return padded[0] * 10000 + padded[1] * 100 + padded[2]
}
