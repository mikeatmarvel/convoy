plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.google.services)
}

import java.util.Properties

val claimBaseUrl: String = (findProperty("convoy.claimBaseUrl") as String?) ?: "https://convoy-c1dbd.web.app"

// Release signing (upload key). Lives outside git: keystore.properties at the repo root.
//   storeFile=/Users/you/keys/convoy-upload.jks
//   storePassword=...
//   keyAlias=upload
//   keyPassword=...
val keystoreProps = Properties().apply {
    val f = rootProject.file("keystore.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

// fastlane passes -Pconvoy.versionCode=<next number from Play>; local builds fall back to 1.
val convoyVersionCode = (findProperty("convoy.versionCode") as String?)?.toInt() ?: 1
val convoyVersionName = (findProperty("convoy.versionName") as String?) ?: "1.0.0"

android {
    namespace = "com.marvelapps.convoy"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.marvelapps.convoy"
        minSdk = 29          // Android Automotive OS 10+
        targetSdk = 35
        versionCode = convoyVersionCode
        versionName = convoyVersionName
        buildConfigField("String", "CLAIM_BASE_URL", "\"$claimBaseUrl\"")
    }

    buildFeatures { buildConfig = true }

    signingConfigs {
        if (keystoreProps.isNotEmpty()) {
            create("release") {
                storeFile = file(keystoreProps.getProperty("storeFile"))
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            if (keystoreProps.isNotEmpty()) signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation(libs.androidx.core)
    implementation(libs.androidx.lifecycle.runtime)
    implementation(libs.androidx.lifecycle.service)

    // Car App Library — templates + the AAOS host activity
    implementation(libs.car.app)
    implementation(libs.car.app.automotive)

    // Open-source map rendering (no Google Maps key needed)
    implementation(libs.maplibre)

    // Realtime sync + anonymous identity for the car
    implementation(platform(libs.firebase.bom))
    implementation(libs.firebase.auth)
    implementation(libs.firebase.database)

    implementation(libs.coroutines.android)
    implementation(libs.coroutines.play.services)
    implementation(libs.zxing.core)
}
