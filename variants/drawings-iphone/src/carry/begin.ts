// How somebody begins to build with a design: what to open first, and the lines
// that load it in a page or in a site of React. DESIGN.md has it before the rest.
import { picture } from '../compose.ts'
import { typeFor } from '../native/code.ts'
import { packageFor } from '../native/compose/code.ts'
import { packageFor as pubFor, snaked } from '../native/flutter/code.ts'
import { moduleFor } from '../native/swift/package.ts'
import { attributeOf, isElement, nodesOf, partOf, written } from '../tree.ts'
import { type Component, type Components, PAGE, partAt, withNeeds } from './components/part.ts'

/** Lines of code. The fence is longer than any inside. */
function fenced(language: string, lines: readonly string[]): string {
  const text = lines.join('\n'), fence = '`'.repeat(Math.max(2, ...[...text.matchAll(/`+/g)].map(m => m[0].length)) + 1)
  return `${fence}${language}\n${text}\n${fence}`
}

/** A longer one says less than sheet.html does. */
const LONGEST_EXAMPLE = 400
/** The shortest use of a part in the page that a page without a framework can have as well, and what it needs. */
function exampleIn(components: Components, address: Begins['address']): { readonly markup: string; readonly needs: readonly Component[] } | undefined {
  const page = components.get(PAGE)
  return [...(page ? nodesOf(page.tree) : [])].flatMap(node => {
    // One that says a slot stands in another part.
    if (!isElement(node) || !partAt(components, node) || attributeOf(node, 'slot') !== undefined) return []
    const alone = partOf(''), needs = withNeeds([...nodesOf(node)].flatMap(n => partAt(components, n)?.name ?? []), components)
    alone.childNodes = [node]
    // The tree is still that of the page, so a copy gets the addresses.
    const own = partOf(written(alone))
    picture(own, address)
    const markup = written(own)
    return markup.length <= LONGEST_EXAMPLE && needs.every(c => c.element) ? [{ markup, needs }] : []
  }).sort((a, b) => a.markup.length - b.markup.length)[0]
}

export interface Begins {
  /** The folder of the files. */
  readonly name: string
  /** What the foundation is called. */
  readonly foundation: string | undefined
  readonly components: Components
  /** What each of them is called in React. */
  readonly called: ReadonlyMap<string, string>
  /** What each part is called in the code for apps, where there is any. */
  readonly apps: ReadonlyMap<string, string> | undefined
  readonly files: ReadonlySet<string>
  /** Where a picture lies for a page beside the folder. */
  readonly address: (picture: string) => string | undefined
}

/** The page in an app: it scrolls by itself, and what is to happen where somebody taps is still to be written. */
function inApps(name: string, parts: readonly Component[], apps: ReadonlyMap<string, string>, files: ReadonlySet<string>): string[] {
  const screen = `${typeFor(name)}Screen`, isDrawn = files.has('react-native/drawings.ts'), part = parts.map(one => apps.get(one.name)).find(one => one !== undefined)
  const own = (what: string, folder: string, ending: string, file = part) => (part ? `Each part of the design is ${what} of its own, such as \`${part}\` in \`${folder}/${file}.${ending}\`, and the page shows them in use. ` : ''), pub = pubFor(name)
  const waits = (what: string, takes: string) => `Every \`${what}\`${part ? ` and every part that takes an \`${takes}\`` : ''} still waits for what it does.`
  return [
    '### On iOS, in SwiftUI',
    'In Xcode 26 or later, choose File, Add Package Dependencies, Add Local, and then this folder. It brings its fonts and pictures, and runs from iOS 18 on.',
    fenced('swift', [`import ${moduleFor(name)}`, '', `${screen}()`]),
    `${own('a view', 'swift', 'swift')}${waits('Button {}', 'action')} A link is one of them, and \`screen.json\` has where it leads.`,
    '### On Android, in Jetpack Compose',
    `Put this folder into the project of the app, which needs the Android Gradle plugin 9.3.1 or later. In \`settings.gradle.kts\` say \`include(":${name}")\`, and among the dependencies of the app \`implementation(project(":${name}"))\`. It brings its fonts and pictures, and runs from Android 7 on. The page keeps clear of the bars of the phone and of the keyboard where its activity calls \`enableEdgeToEdge()\` and has \`android:windowSoftInputMode="adjustResize"\` in the manifest.`,
    fenced('kotlin', [`import ${packageFor(name)}.${screen}`, '', `${screen}()`]),
    `${own('a function', 'compose', 'kt')}${waits('clickable(role = Role.Button) {}', 'onClick')}`,
    '### In React Native',
    `Put this folder into the app. The page keeps clear of the bars of the phone with \`react-native-safe-area-context\`, which needs its \`SafeAreaProvider\` around the app.${isDrawn ? ' Its drawings need \`react-native-svg\`.' : ''} The fonts are loaded once, before the first screen:`,
    fenced('tsx', ["import { useFonts } from 'expo-font'", `import { ${screen} } from './${name}/react-native/${screen}'`, `import { fontFiles } from './${name}/react-native/theme'`, '', 'const [loaded] = useFonts(fontFiles)', `return loaded ? <${screen} /> : null`]),
    `${own('a component', 'react-native', 'tsx')}${waits('Pressable', 'onPress')}`,
    '### In Flutter',
    'Put this folder into the app, which needs Flutter 3.47 or later, and name it in `pubspec.yaml` of the app. It brings its fonts and pictures.',
    fenced('yaml', ['dependencies:', `  ${pub}:`, `    path: ${name}`]),
    fenced('dart', [`import 'package:${pub}/${pub}.dart';`, '', `const ${screen}()`]),
    `${own('a widget', 'lib/src', 'dart', part && snaked(part))}${waits('Press', 'onPressed')}`,
  ]
}

export function beginning({ name, foundation, components, called, apps, files, address }: Begins): string[] {
  const page = called.get(PAGE) ?? PAGE, parts = [...components.values()].filter(c => c.name !== PAGE), example = exampleIn(components, address), wears = `data-wear="${foundation}"`
  const loads = (file: string) => `<link rel="stylesheet" href="${name}/${file}">`, runs = (part: Component) => `<script src="${name}/components/${part.name}.js" defer></script>`, imports = (file: string) => `import './${name}/${file}'`
  /** A part that stands alone in a site has a sheet that keeps to it, where there can be one. */
  const styles = (needs: readonly Component[], isAlone: boolean) => [
    ...['ground.css', 'foundation.css', 'fonts.css'].filter(file => files.has(file)),
    ...needs.flatMap(c => { const file = `components/${c.name === PAGE ? page : c.name}`, scoped = `${file}.scoped.css`; return c.css ? [isAlone && files.has(scoped) ? scoped : `${file}.css`] : [] }),
  ]
  const worn = foundation ? ` A page that loads its styles wears the design as a whole. Where an element has \`${wears}\`, only that one does, with the paper, ink and text of the page, and the site around it stays as it was.` : ''
  const elsewhere = parts.length ? ['### In another framework', 'Carry over the markup and styles in `parts/`. There `{name}` stands for the attribute of that name, `{name=words}` has the words for when there is none, and `asset:` is for a picture in `pictures/`.'] : []
  if (!components.has(PAGE)) {
    const elements = parts.filter(c => c.element)
    return [
      '## How to begin',
      `Nobody has written a page yet. Open \`specimen.html\` to see what is decided. It has everything inside. To build with it, put this folder beside your pages. Lines break by the language of a page, so give yours the \`lang\` that \`specimen.html\` has.${worn}`,
      '### Without a framework',
      'A page of your own begins like this:',
      fenced('html', [...styles(elements, true).map(loads), ...elements.map(runs)]),
      '### In React 19',
      `${parts.length ? 'Each part is a component. ' : ''}The style sheets are loaded once, where the site begins, in this order:`,
      fenced('tsx', styles(parts, true).map(imports)),
      ...elsewhere,
    ]
  }
  return [
    '## How to begin',
    `Open \`page.html\` to see it. It has everything inside. To build with it, put this folder beside your pages. Lines break by the language of a page, so give yours the \`lang\` that \`sheet.html\` has.${worn}`,
    '### Without a framework',
    `Begin with \`sheet.html\`, the page as it was written, with the files beside it. A rule in its head lets it load those files and nothing else, so take that out when the site needs more.${example ? ' A part goes into a page of your own like this:' : ''}`,
    ...(example ? [fenced('html', [
      ...styles(example.needs, true).map(loads),
      ...example.needs.map(runs),
      '', ...(foundation ? [`<div ${wears}>`, example.markup, '</div>'] : [example.markup]),
    ])] : []),
    '### In React 19',
    `The page is a component${parts.length ? `, and so is each part. \`components/${page}.tsx\` shows them in use` : ''}. The style sheets are loaded once, where the site begins, in this order:`,
    fenced('tsx', [...styles(withNeeds([PAGE], components), false).map(imports), `import { ${page} } from './${name}/components/${page}'`]),
    'In the drawings it stands right in the body. An element between the two, such as the one that React draws in, lays it out the same with `display: contents`.',
    ...(apps ? inApps(name, parts, apps, files) : []),
    ...elsewhere,
  ]
}
