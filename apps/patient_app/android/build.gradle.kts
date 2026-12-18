allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
// Plugins (e.g. flutter_secure_storage) default to Flutter's NDK 28.2, which is not fully installed on this machine.
// Pin them to the same NDK as the app so Gradle never tries to download it.
subprojects {
    // afterEvaluate: runs after the plugin's own build script (which sets flutter.ndkVersion) but before AGP validates it.
    afterEvaluate {
        if (plugins.hasPlugin("com.android.library")) {
            extensions.configure<com.android.build.api.dsl.LibraryExtension> {
                ndkVersion = "27.1.12297006"
            }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
