plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}
android {
    namespace = "design.check.app"
    compileSdk { version = release(37) { minorApiLevel = 1 } }
    defaultConfig { applicationId = "design.check"; minSdk = 24; targetSdk = 37; versionCode = 1; versionName = "1" }
    buildFeatures { compose = true }
}
dependencies {
    implementation(platform("androidx.compose:compose-bom:2026.12.00"))
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.activity:activity-compose:1.13.1")
    implementation(project(":check"))
    rootProject.file("shown.txt").readLines().filter { it.isNotBlank() }.forEach { implementation(project(":$it")) }
}
