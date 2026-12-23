plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.careconnect.patient_app"
    // Newer androidx.core and flutter_local_notifications need API 37 to compile against.
    // This does not change which Android versions the app runs on (minSdk/targetSdk).
    compileSdk = 37
    // Pinned to an NDK that is fully installed locally (flutter.ndkVersion's NDK 28.2 download was incomplete).
    ndkVersion = "27.1.12297006"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Needed by the notification plugin (medicine reminders) on older Android versions.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.careconnect.patient_app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            // Keep rules for the Razorpay checkout when the release build is shrunk.
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}

// Also leaves a copy named healthhub.apk next to Flutter's app-<type>.apk. The original name stays because `flutter run` looks for it.
listOf("debug", "release").forEach { type ->
    val name = type.replaceFirstChar { it.uppercase() }
    val copyApk = tasks.register<Copy>("copyHealthHub${name}Apk") {
        from(layout.buildDirectory.file("outputs/apk/$type/app-$type.apk"))
        into(layout.buildDirectory.dir("outputs/flutter-apk"))
        rename { "healthhub.apk" }
    }
    tasks.matching { it.name == "assemble$name" }.configureEach { finalizedBy(copyApk) }
}
