allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory = rootProject.layout.buildDirectory.dir("../../build").get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
// app_badge_plus 1.4+ is written for AGP 9's built-in Kotlin and never applies
// the Kotlin plugin itself, so on AGP 8 its `kotlin { }` block fails. Apply the
// Kotlin Android plugin to it here (Android-only; iOS is unaffected).
subprojects {
    if (project.name == "app_badge_plus") {
        project.pluginManager.withPlugin("com.android.library") {
            project.pluginManager.apply("org.jetbrains.kotlin.android")
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
