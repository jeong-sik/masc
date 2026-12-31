pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "Touched"
include(":app", ":touched")
project(":touched").projectDir = file("/tmp/released/touched")
