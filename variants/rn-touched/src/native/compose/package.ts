// The folder of a release as a module of an Android app, with the fonts and the
// pictures that its screen shows.
import { made, packageFor, quoted, written } from './code.ts'

export const GRADLE = 'build.gradle.kts'
/** FlexBox and Grid are in Compose from here on. */
const BOM = 'androidx.compose:compose-bom:2026.12.00'
interface Given {
  readonly design: string
  /** The folder of the code, and what stands in it. */
  readonly code: string
  readonly files: ReadonlyMap<string, string>
  /** The fonts and the pictures that it asks for, by where they are in the release. */
  readonly asks: readonly string[]
}
export function gradleFile({ design, code, files, asks }: Given): string {
  const parts = ['foundation:foundation', ...([...files.values()].some(text => text.includes('import androidx.compose.material3.')) ? ['material3:material3'] : []), 'ui:ui-tooling-preview']
  const shown = [...Map.groupBy(asks, file => file.slice(0, file.indexOf('/')))].flatMap(([folder, all]) => made('from', [quoted(folder)], [...made('include', all.map(file => quoted(file.slice(folder.length + 1)))), `into(${quoted(folder)})`]))
  return written([
    `// ${design} as a module of an Android app. In settings.gradle.kts of the app:`, `//   include(":${design}")`, '// and in its own build.gradle.kts:', `//   implementation(project(":${design}"))`,
    'plugins {', '  id("com.android.library")', '  id("org.jetbrains.kotlin.plugin.compose")', '}', '',
    ...(shown.length ? [
      '// What the screen shows lies in a folder of its own in the app, since another design can have a picture of the same name.',
      ...made('val shown = tasks.register<Sync>', [quoted('shown')], [...shown, `into(layout.buildDirectory.dir(${quoted(`design/${design}`)}))`]),
      'tasks.named("preBuild") { dependsOn(shown) }', '',
    ] : []),
    'android {', `  namespace = ${quoted(packageFor(design))}`, '  compileSdk { version = release(37) { minorApiLevel = 1 } }', '  defaultConfig { minSdk = 24 }', '  buildFeatures { compose = true }',
    '  sourceSets.named("main") {', `    kotlin.directories += ${quoted(code.replace(/\/$/, ''))}`, ...(shown.length ? ['    assets.directories += layout.buildDirectory.dir("design").get().asFile.path'] : []), '  }', '}', '',
    'dependencies {', `  implementation(platform(${quoted(BOM)}))`, ...parts.map(one => `  implementation("androidx.compose.${one}")`), `  debugImplementation(platform(${quoted(BOM)}))`, '  debugImplementation("androidx.compose.ui:ui-tooling")', '}',
  ])
}
