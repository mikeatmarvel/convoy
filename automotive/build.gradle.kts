plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.google.services)
}

val claimBaseUrl: String = (findProperty("convoy.claimBaseUrl") as String?) ?: "https://YOUR-FIREBASE-PROJECT.web.app"

android {
    namespace = "com.marvelapps.convoy"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.marvelapps.convoy"
        minSdk = 29          // Android Automotive OS 10+
        targetSdk = 35
        versionCode = 1
        versionName = "1.0.0"
        buildConfigField("String", "CLAIM_BASE_URL", "\"$claimBaseUrl\"")
    }

    buildFeatures { buildConfig = true }

    buildTypes {
        release {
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
