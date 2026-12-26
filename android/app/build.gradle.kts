import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

val homeDirectory = System.getProperty("user.home")
val releaseKeystore = file(
    System.getenv("ANTENNA_KEYSTORE") ?: "$homeDirectory/.config/antenna-android/release.keystore"
)
val releasePasswordFile = file(
    System.getenv("ANTENNA_KEYSTORE_PASSWORD_FILE")
        ?: "$homeDirectory/.config/antenna-android/release.keystore.password"
)
val hasReleaseSigning = releaseKeystore.isFile && releasePasswordFile.isFile
if (!hasReleaseSigning) {
    logger.warn("WARNING: release keystore not found, signing with the debug key")
}

// The date and short number of the change being built, so that the tablet tells one build from the next.
val change: String = providers.exec {
    commandLine("git", "log", "-1", "--format=%cs.%h")
    isIgnoreExitValue = true
}.standardOutput.asText.get().trim()

val copyAntennaAssets by tasks.registering(Copy::class) {
    from(rootProject.layout.projectDirectory.dir("../Resources")) {
        include("guide-map.json", "popular.json", "pirate/**")
    }
    into(layout.buildDirectory.dir("generated/antennaAssets"))
}

tasks.configureEach {
    if (name.startsWith("assemble") || name.startsWith("test") || name.contains("lint", ignoreCase = true) || name.startsWith("merge") && name.endsWith("Assets")) {
        dependsOn(copyAntennaAssets)
    }
}

android {
    sourceSets.getByName("main").assets.srcDir(file("$buildDir/generated/antennaAssets"))
    namespace = "io.github.rhan1.antenna"
    compileSdk = 36
    buildToolsVersion = "36.0.0"

    defaultConfig {
        applicationId = "io.github.rhan1.antenna"
        minSdk = 26
        targetSdk = 36
        versionCode = 2
        versionName = if (change.isEmpty()) "1.1.0" else "1.1.0 ($change)"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        testProguardFiles("test-proguard-rules.pro")
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = releaseKeystore
                storePassword = releasePasswordFile.readText().trim()
                keyAlias = "antenna"
                keyPassword = storePassword
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            isDebuggable = false
            signingConfig = signingConfigs.getByName(if (hasReleaseSigning) "release" else "debug")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
    // AGP creates tests for one build type per invocation.
    testBuildType = if (gradle.startParameter.taskNames.any {
        val task = it.substringAfterLast(':')
        task == "testReleaseUnitTest" || task.endsWith("ReleaseAndroidTest")
    }) "release" else "debug"
    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    // The unit tests run the real player and view model; Android's own classes answer with empty values there.
    testOptions {
        unitTests.isReturnDefaultValues = true
        unitTests.all { it.systemProperty("antenna.versionName", defaultConfig.versionName.orEmpty()) }
    }
    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
}

kotlin {
    compilerOptions { jvmTarget.set(JvmTarget.JVM_17) }
}

dependencies {
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.ui.graphics)
    implementation(libs.compose.ui.tooling.preview)
    implementation(libs.compose.material3)
    implementation(libs.compose.material.icons.extended)
    implementation(libs.activity.compose)
    implementation(libs.lifecycle.runtime.compose)
    implementation(libs.lifecycle.viewmodel.compose)
    implementation(libs.media3.exoplayer)
    implementation(libs.media3.exoplayer.hls)
    implementation(libs.media3.datasource.okhttp)
    implementation(libs.media3.ui)
    implementation(libs.okhttp)
    implementation(libs.serialization.json)
    implementation(libs.coroutines.android)
    implementation(libs.coil.compose)
    implementation(libs.coil.network.okhttp)

    testImplementation(libs.junit)
    testImplementation(libs.coroutines.test)
    testImplementation(libs.okhttp.mockwebserver)
    testImplementation(libs.okhttp.tls)

    androidTestImplementation(platform(libs.compose.bom))
    androidTestImplementation(libs.test.runner)
    androidTestImplementation(libs.test.ext.junit)
    androidTestImplementation(libs.compose.ui.test.junit4)
}
