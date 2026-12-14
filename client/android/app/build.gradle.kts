plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Bundle project notices without the desktop-only MCP SDK license.
val noticeAssets = layout.buildDirectory.dir("generated/flowlensNotices").get().asFile
val syncNotices = tasks.register<Sync>("syncFlowLensNotices") {
    from(rootProject.file("../..")) {
        include("LICENSE", "NOTICE.md", "LICENSES/*.txt")
        exclude("LICENSES/mcp-go-sdk.txt")
        into("licenses")
    }
    into(noticeAssets)
}
tasks.named("preBuild") { dependsOn(syncNotices) }

android {
    sourceSets.getByName("main").assets.srcDir(noticeAssets)
    buildFeatures { buildConfig = true }
    namespace = "dev.flowlens.app"
    compileSdk = 37
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Keep the published ID so upgrades retain the existing application sandbox.
        applicationId = "dev.procs.app"
        minSdk = 29
        targetSdk = 37
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Signing with the debug keys for now, so `flutter run --release` works.
            isMinifyEnabled = true
            isShrinkResources = true
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

// Direct APK downloads include the entire offline engine. Compress it in
// release APKs and let Android extract the libraries during installation.
androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        variant.packaging.jniLibs.useLegacyPackaging.set(true)
        variant.packaging.dex.useLegacyPackaging.set(true)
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


dependencies { implementation(files(providers.gradleProperty("flowlensAar").getOrElse("libs/flowlens.aar"))) }
