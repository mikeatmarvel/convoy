import java.io.File
import java.util.Properties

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
val signingPropsFile: File? = listOf(
    "keystore.properties", "key.properties", "automotive/keystore.properties", "automotive/key.properties",
).map { rootProject.file(it) }.firstOrNull { it.exists() }

val signingProps = Properties()
signingPropsFile?.inputStream()?.use { signingProps.load(it) }

val storeFilePath: String? = signingProps.getProperty("storeFile")
val keystore: File? = storeFilePath?.let { p ->
    val f = File(p)
    if (f.isAbsolute) f else File(signingPropsFile?.parentFile, p)
}
val hasSigning: Boolean = keystore?.isFile == true

// Android Studio's "Generate Signed App Bundle" signs through its own injected properties.
val studioSigns: Boolean = findProperty("android.injected.signing.store.file") != null
val wantsRelease: Boolean = gradle.startParameter.taskNames.any { it.contains("Release", ignoreCase = true) }
if (wantsRelease && !studioSigns && !hasSigning) {
    val missing = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
        .filter { signingProps.getProperty(it).isNullOrBlank() }
    val why = when {
        signingPropsFile == null -> "no keystore.properties found in ${rootProject.projectDir}"
        missing.isNotEmpty() -> "${signingPropsFile?.path} is missing: ${missing.joinToString()}"
        else -> "keystore file not found: $keystore"
    }
    throw GradleException("Release builds must be signed: $why. See fastlane/README.md.")
}

// fastlane passes -Pconvoy.versionCode=<next number from Play>; local builds fall back to 1.
val convoyVersionCode = (findProperty("convoy.versionCode") as String?)?.toInt() ?: 1
val convoyVersionName = (findProperty("convoy.versionName") as String?) ?: "1.0.0"

android {
    // Unit tests run on the JVM; Android calls they touch (Log, …) return defaults instead of failing.
    testOptions { unitTests.isReturnDefaultValues = true }
    namespace = "com.marvelapps.convoy"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.marvelapps.convoy"
        minSdk = 29          // Android Automotive OS 10+
        targetSdk = 35
        versionCode = convoyVersionCode
        versionName = convoyVersionName
        buildConfigField("String", "CLAIM_BASE_URL", "\"$claimBaseUrl\"")
        // Set only by the "screenshots" build type below.
        buildConfigField("String", "EMULATOR_HOST", "\"\"")
        buildConfigField("boolean", "STORE_SCENES", "false")
    }

    buildFeatures { buildConfig = true }

    signingConfigs {
        if (hasSigning) {
            create("release") {
                storeFile = keystore
                storePassword = signingProps.getProperty("storePassword")
                keyAlias = signingProps.getProperty("keyAlias")
                keyPassword = signingProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        // Store screenshots (fastlane android screenshots): a debug build that talks only to the
        // local Firebase emulators on the host (10.0.2.2 from an Android emulator) and accepts
        // adb intents that open a given screen (car/StoreScenes.kt). Never uploaded.
        create("screenshots") {
            initWith(getByName("debug"))
            matchingFallbacks += listOf("debug")
            buildConfigField("String", "EMULATOR_HOST", "\"10.0.2.2\"")
            buildConfigField("boolean", "STORE_SCENES", "true")
        }
        release {
            if (hasSigning) signingConfig = signingConfigs.getByName("release")
            // R8 shrinks the libraries and writes mapping.txt, which Play uses to deobfuscate
            // crash reports (it travels inside the bundle; fastlane uploads it too).
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // Native symbols for MapLibre's .so files, so native crashes are readable in Play.
            ndk { debugSymbolLevel = "SYMBOL_TABLE" }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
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
    implementation(libs.firebase.functions)
    // "Wants to connect" notifications
    implementation(libs.firebase.messaging)

    implementation(libs.coroutines.android)
    implementation(libs.coroutines.play.services)
    implementation(libs.zxing.core)

    // JVM unit tests for logic that needs no device: ./gradlew :automotive:testDebugUnitTest
    testImplementation("junit:junit:4.13.2")
}
