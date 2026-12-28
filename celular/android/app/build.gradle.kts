import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Chave de assinatura do APK (android/chave, fora do git). Sempre a mesma chave: assim um APK
// novo instala por cima do anterior sem apagar os dados do app (login e músicas baixadas).
val keyProps = Properties().apply {
    val f = rootProject.file("chave/key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

android {
    namespace = "local.spotify2.spotify2_celular"
    // 37: o permission_handler pede compilar com a API 37 (plataforma android-37.0 já instalada)
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "local.spotify2.spotify2_celular"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Só celulares de 64 bits (todos os dos últimos anos). O APK é gerado com --target-platform
    // android-arm64; sem isto, a biblioteca que lê o QR code ainda levaria as outras versões.
    packaging {
        jniLibs {
            excludes += listOf("lib/x86_64/**", "lib/armeabi-v7a/**", "lib/x86/**")
        }
    }

    signingConfigs {
        create("spotify2") {
            if (keyProps.containsKey("storeFile")) {
                storeFile = file(keyProps.getProperty("storeFile"))
                storePassword = keyProps.getProperty("storePassword")
                keyAlias = keyProps.getProperty("keyAlias")
                keyPassword = keyProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keyProps.containsKey("storeFile"))
                signingConfigs.getByName("spotify2") else signingConfigs.getByName("debug")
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
