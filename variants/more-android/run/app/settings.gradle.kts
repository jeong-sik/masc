pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "Check"
include(":app", ":check")
// Every page lies here as a release of it would.
file("pages").listFiles()!!.filter { it.resolve("build.gradle.kts").exists() }.forEach { include(":${it.name}"); project(":${it.name}").projectDir = it }
