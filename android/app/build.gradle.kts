plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

val firebaseResources = listOf("google_app_id", "google_api_key", "project_id", "gcm_defaultSenderId")
    .associateWith { providers.gradleProperty("zedlink.$it").orNull }
val withFirebase = firebaseResources.values.all { !it.isNullOrBlank() }

android {
    sourceSets["main"].java.srcDir(if (withFirebase) "src/firebase/java" else "src/local/java")
    namespace = "dev.zedlink.app"
    compileSdk = 35

    defaultConfig {
        applicationId = "dev.zedlink.app"
        minSdk = 26
        targetSdk = 35
        versionCode = 23
        versionName = "0.2.21"
        if (withFirebase) firebaseResources.forEach { (key, value) -> resValue("string", key, requireNotNull(value)) }
        buildConfigField("String", "UI_REVISION", "\"2026.12.14.1\"")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    buildTypes {
        release {
            isMinifyEnabled = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true; buildConfig = true }
}

dependencies {
    if (withFirebase) {
        implementation(platform("com.google.firebase:firebase-bom:33.10.0"))
        implementation("com.google.firebase:firebase-messaging")
    }
    val composeBom = platform("androidx.compose:compose-bom:2025.01.01")
    implementation(composeBom)
    androidTestImplementation(composeBom)
    implementation("androidx.activity:activity-compose:1.10.0")
    // Keep the camera capture activity on a current AndroidX Fragment runtime.
    implementation("androidx.fragment:fragment-ktx:1.8.5")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.6.1")
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
