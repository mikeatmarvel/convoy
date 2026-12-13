plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.google.services)
}

val claimBaseUrl: String = (findProperty("convoy.claimBaseUrl") as String?) ?: "https://convoy-c1dbd.web.app"

// Release signing (upload key). Lives outside git, in keystore.properties (or Flutter-style
// key.properties) at the repo root or in automotive/:
//   storeFile=/Users/you/keys/convoy-upload.jks   (absolute, or relative to the properties file)
//   storePassword=...
//   keyAlias=upload
//   keyPassword=...
val keystoreFile: File? = listOf("keystore.properties", "key.properties", "automotive/keystore.properties", "automotive/key.properties")
    .map { rootProject.file(it) }
    .firstOrNull { it.exists() }
val keystoreProps = java.util.Properties().apply {
    keystoreFile?.inputStream()?.use { load(it) }
}
// Android Studio's "Generate Signed App Bundle" signs through its own injected properties.
val studioSigns = findProperty("android.injected.signing.store.file") != null
val wantsRelease = gradle.startParameter.taskNames.any { it.contains("Release", ignoreCase = true) }
if (wantsRelease && !studioSigns) {
    val missing = listOf("storeFile", "storePassword", "keyAlias", "keyPassword").filter { keystoreProps.getProperty(it).isNullOrBlank() }
    if (keystoreFile == null) {
        throw GradleException("Release builds must be signed: no keystore.properties found at ${rootProject.projectDir}. See fastlane/README.md.")
    }
    if (missing.isNotEmpty()) {
        throw GradleException("${keystoreFile.path} is missing: ${missing.joinToString()}")
    }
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
                val path = keystoreProps.getProperty("storeFile")
                storeFile = File(path).let { if (it.isAbsolute) it else File(keystoreFile!!.parentFile, path) }
                if (!storeFile!!.isFile) throw GradleException("Keystore not found: $storeFile (storeFile in ${keystoreFile.path})")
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
