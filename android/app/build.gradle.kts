import java.util.Properties
import java.nio.file.Files
import java.security.MessageDigest

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

fun conestSecret(propertyName: String, envName: String): String? {
    return (providers.gradleProperty(propertyName).orNull ?: System.getenv(envName))
        ?.trim()
        ?.takeIf { it.isNotEmpty() }
}

val conestReleaseStoreFile = conestSecret("conest.android.storeFile", "CONEST_ANDROID_KEYSTORE")
val conestReleaseStorePassword =
    conestSecret("conest.android.storePassword", "CONEST_ANDROID_KEYSTORE_PASSWORD")
val conestReleaseKeyAlias = conestSecret("conest.android.keyAlias", "CONEST_ANDROID_KEY_ALIAS")
val conestReleaseKeyPassword =
    conestSecret("conest.android.keyPassword", "CONEST_ANDROID_KEY_PASSWORD")
val conestReleaseSigningConfigured =
    conestReleaseStoreFile != null &&
        conestReleaseStorePassword != null &&
        conestReleaseKeyAlias != null &&
        conestReleaseKeyPassword != null

android {
    namespace = "dev.conest.conest"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.conest.conest"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["conestAppLabel"] = "Conest"
        // Only the ABIs Conest's own native code is built for: other ABIs'
        // plugin libraries (such as ML Kit's barcode reader) only add size.
        ndk {
            abiFilters += (System.getenv("CON_ANDROID_TARGETS")
                ?: "arm64-v8a,armeabi-v7a,x86,x86_64")
                .split(',')
                .map { it.trim() }
                .filter { it.isNotEmpty() }
        }
    }

    signingConfigs {
        // Debug builds (the device lab) share one public debug key, so a
        // newer CI build updates the one installed, keeping its data. Never
        // used for releases: the debug package is separate from Conest's.
        getByName("debug") {
            storeFile = file("debug-shared.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
        create("release") {
            if (conestReleaseSigningConfigured) {
                storeFile = file(conestReleaseStoreFile!!)
                storePassword = conestReleaseStorePassword
                keyAlias = conestReleaseKeyAlias
                keyPassword = conestReleaseKeyPassword
            }
        }
    }

    buildTypes {
        debug {
            // Debug battle-test builds install alongside stable/nightly and
            // use a separate Android sandbox, identity, cache, and updater
            // state. They can therefore be installed on physical devices
            // without overwriting a user's real Conest installation.
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
            manifestPlaceholders["conestAppLabel"] = "Conest Debug"
        }
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }

    sourceSets.getByName("main").jniLibs.srcDir(
        layout.buildDirectory.dir("conestNativeJniLibs")
    )
    // Tor's pluggable transport client (tool/build_lyrebird.sh), when built.
    sourceSets.getByName("main").jniLibs.srcDir(
        layout.buildDirectory.dir("lyrebirdJniLibs")
    )
    // Explicit, debug-only use of the reviewed CI artifact. Ordinary debug,
    // probe and release builds do not inspect or include this staging area.
    if (System.getenv("CONEST_TDLIB_DEBUG") == "1") {
        require(System.getenv("CON_ANDROID_TARGETS") == "arm64-v8a") {
            "TDLib debug staging requires the arm64-only target"
        }
        val stage = layout.buildDirectory.dir("tdlibDebugStage").get().asFile
        val expected = mapOf(
            "jni/arm64-v8a/libtdjson.so" to "4130e05fcf2f4ec2e23987b7f085b19d1457c2a0e140743c36aa430be3308e8c",
            "assets/tdlib-notices/openssl.txt" to "7d5450cb2d142651b8afa315b5f238efc805dad827d91ba367d8516bc9d49e7a",
            "assets/tdlib-notices/android-ndk.txt" to "faf0dc52cf6ce9ab09a04b0c074a378dd2565ee1ed9bc1179d83793bcdba012e",
            "assets/tdlib-notices/tdlib.txt" to "c9bff75738922193e67fa726fa225535870d2aa1059f91452c411736284ad566",
            "assets/tdlib-notices/manifest.json" to "2712fe4e0829e9b1dc31a9dbe2881175d9e1ecf5564bd1dbaae4514b31d63101",
        )
        require(stage.isDirectory && !Files.isSymbolicLink(stage.toPath())) {
            "Reviewed TDLib debug stage is missing"
        }
        var stageEntries = 0
        val actual = stage.walkTopDown().onEnter {
            require(!Files.isSymbolicLink(it.toPath())) { "TDLib stage contains a link" }
            true
        }.filter {
            stageEntries++
            require(stageEntries <= 16) { "Too many TDLib stage entries" }
            require(!Files.isSymbolicLink(it.toPath()) && (it.isFile || it.isDirectory)) {
                "TDLib stage contains a nonregular entry"
            }
            it.isFile
        }.associate { file ->
            val name = file.relativeTo(stage).invariantSeparatorsPath
            require(expected.containsKey(name) && file.length() <= 32L * 1024 * 1024) {
                "Unexpected TDLib stage member"
            }
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buffer = ByteArray(65536)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    digest.update(buffer, 0, count)
                }
            }
            name to digest.digest().joinToString("") { "%02x".format(it) }
        }
        require(actual == expected) { "TDLib debug stage does not match the reviewed artifact" }
        sourceSets.getByName("debug").jniLibs.srcDir(stage.resolve("jni"))
        sourceSets.getByName("debug").assets.srcDir(stage.resolve("assets"))
    }
    // Extract native libraries on install: Android only runs programs from
    // the native library directory, and lyrebird is one.
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

val conestAndroidTargets =
    (System.getenv("CON_ANDROID_TARGETS")
        ?: "arm64-v8a,armeabi-v7a,x86,x86_64")
        .split(',')
        .map { it.trim() }
        .filter { it.isNotEmpty() }

val conestAndroidSdk =
    providers.environmentVariable("ANDROID_SDK_ROOT").orNull
        ?: providers.environmentVariable("ANDROID_HOME").orNull
        ?: run {
            val localPropertiesFile = rootProject.file("local.properties")
            if (!localPropertiesFile.isFile) {
                null
            } else {
                val localProperties = Properties()
                localPropertiesFile.inputStream().use { input ->
                    localProperties.load(input)
                }
                localProperties.getProperty("sdk.dir")
            }
        }
val conestAndroidNdkHome =
    providers.environmentVariable("ANDROID_NDK_HOME").orNull
        ?: providers.environmentVariable("ANDROID_NDK_ROOT").orNull
        ?: conestAndroidSdk?.let { sdk ->
            File(sdk, "ndk/${android.ndkVersion}").takeIf { it.isDirectory }?.absolutePath
        }

val buildConestNative by tasks.registering(Exec::class) {
    val repositoryRoot = rootProject.projectDir.parentFile
    val outputDirectory = layout.buildDirectory.dir("conestNativeJniLibs")
    workingDir(repositoryRoot)
    if (conestAndroidNdkHome != null) {
        // opusic-sys needs the NDK root for its bundled CMake build. cargo-ndk
        // can locate the NDK independently but does not expose this variable
        // to dependency build scripts on every supported version.
        environment("ANDROID_NDK_HOME", conestAndroidNdkHome)
    }
    commandLine(
        buildList {
            add("cargo")
            add("ndk")
            for (target in conestAndroidTargets) {
                add("-t")
                add(target)
            }
            add("-o")
            add(outputDirectory.get().asFile.absolutePath)
            add("build")
            add("--manifest-path")
            add(File(repositoryRoot, "native/conest_native/Cargo.toml").absolutePath)
            add("--release")
        }
    )
    inputs.files(
        fileTree(File(repositoryRoot, "native/conest_native/src")),
        File(repositoryRoot, "native/conest_native/Cargo.toml"),
    )
    outputs.dir(outputDirectory)
}

tasks.named("preBuild").configure {
    dependsOn(buildConestNative)
}

flutter {
    source = "../.."
}

gradle.taskGraph.whenReady {
    val releaseTaskRequested = allTasks.any { task ->
        task.path.startsWith(":app:") &&
            (task.name.startsWith("assembleRelease") ||
                task.name.startsWith("bundleRelease") ||
                task.name.startsWith("packageRelease") ||
                task.name.startsWith("validateSigningRelease"))
    }
    if (releaseTaskRequested && !conestReleaseSigningConfigured) {
        throw GradleException(
            "Conest release signing is not configured. Set Gradle properties " +
                "conest.android.storeFile, conest.android.storePassword, " +
                "conest.android.keyAlias, conest.android.keyPassword or the " +
                "CONEST_ANDROID_KEYSTORE, CONEST_ANDROID_KEYSTORE_PASSWORD, " +
                "CONEST_ANDROID_KEY_ALIAS, CONEST_ANDROID_KEY_PASSWORD environment variables."
        )
    }
}

dependencies {
    // USB serial drivers (CDC-ACM, CP210x, CH34x, FTDI) for radios such as
    // RNodes on Android. MIT licensed; pinned.
    implementation("com.github.mik3y:usb-serial-for-android:3.11.0")
}
