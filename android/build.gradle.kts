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
subprojects {
    project.evaluationDependsOn(":app")
}
subprojects {
    tasks.configureEach {
        if (name.contains("lintVital")) {
            enabled = false
        }
    }
    if (name == "onnxruntime_plus") {
        afterEvaluate {
            extensions.findByType(com.android.build.gradle.LibraryExtension::class.java)?.apply {
                compileSdk = 36
                // paddle_ocr_flutter already bundles a newer libonnxruntime.so (1.24.3 vs 1.22.0);
                // exclude the older duplicate so both plugins share 1.24.3 cleanly without APK bloat.
                packaging {
                    jniLibs {
                        excludes += "**/libonnxruntime.so"
                    }
                }
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
