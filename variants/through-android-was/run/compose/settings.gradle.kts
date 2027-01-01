pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "Typing"
include(":app")
file("shown.txt").readLines().filter { it.isNotBlank() }.forEach { include(":$it"); project(":$it").projectDir = file("/tmp/released/$it") }
