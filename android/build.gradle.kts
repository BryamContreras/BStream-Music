allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

// Only the Android project opts in. Do not add repositories to Flutter's
// included Gradle tooling build.
if (providers.gradleProperty("bstream-custom-engine-release").isPresent) {
    apply(from = "custom-engine.gradle")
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

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
