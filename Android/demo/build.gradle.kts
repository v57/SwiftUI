plugins {
    id("com.android.application")
}

// The Swift app library to run (lib<name>.so) and the package id: -PswiftLibrary=X -PappId=Y.
val swiftLibrary = (findProperty("swiftLibrary") as String?) ?: "DemoAndroid"
val appId = (findProperty("appId") as String?) ?: "dev.v57.swiftui.demo"
// What the app itself adds to the manifest (permissions, links, services), merged over the module's.
val appManifest = findProperty("appManifest") as String?
val appLabel = (findProperty("appLabel") as String?) ?: "SwiftUI Demo"

android {
    namespace = "dev.v57.swiftui.demo"
    compileSdk = 36
    defaultConfig {
        applicationId = appId
        manifestPlaceholders["swiftLibrary"] = swiftLibrary
        manifestPlaceholders["appLabel"] = appLabel
        minSdk = 28
        targetSdk = 35
        // Has to rise with every release, or devices and stores take it for the same one (build-app --version-code).
        versionCode = (findProperty("appVersionCode") as String?)?.toInt() ?: 1
        versionName = (findProperty("appVersion") as String?) ?: "0.1"
        ndk { abiFilters += "arm64-v8a" }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildTypes {
        // Not debuggable (ART compiles the host code fully), signed with the debug key so it
        // installs like the debug build.
        release {
            // Drops what nothing uses of Kotlin's library; Swift calls the host's own classes by name (release.pro).
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "release.pro")
            signingConfig = signingConfigs.getByName("debug")
        }
    }
    if (appManifest != null) for (type in listOf("debug", "release")) sourceSets.getByName(type).manifest.srcFile(appManifest)
    packaging {
        // The Swift runtime libraries are prebuilt; keep them as they are.
        jniLibs { useLegacyPackaging = true; keepDebugSymbols += "**/*.so" }
        resources { excludes += listOf("**/*.kotlin_builtins", "**/*.kotlin_module", "META-INF/**", "DebugProbesKt.bin") }
    }
}

dependencies {
    implementation(project(":swiftui"))
}
