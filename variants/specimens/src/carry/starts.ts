// What somebody does to begin with a release, for each kind of code that it has:
// what that runs with, the file to read first and the lines to write. DESIGN.md
// has them among its words, and release.json has them for a program, such as the
// board of the studio.
import { picture } from '../compose.ts'
import { typeFor } from '../native/code.ts'
import { packageFor } from '../native/compose/code.ts'
import { packageFor as pubFor, snaked } from '../native/flutter/code.ts'
import { moduleFor } from '../native/swift/package.ts'
import { SCREEN_TYPES } from '../native/tree.ts'
import { attributeOf, isElement, nodesOf, partOf, written } from '../tree.ts'
import { isNewIn } from './components/attributes.ts'
import { attributesOf, type Component, type Components, PAGE, partAt, withNeeds } from './components/part.ts'

/** Where somebody writes the lines, or runs them. */
export type Where =
  | { readonly file: string }
  /** The file that the site or the app starts with, which loads them once. */
  | 'start'
  /** Where the design is to show. */
  | 'page'
  /** Not written anywhere: the page has it on a site. */
  | 'address'
  /** In a page of somebody's own, for one part alone. */
  | 'part'
  | 'shell'
  /** Before the others, and only for an app that was made without Expo. */
  | 'shell-without-expo'

export interface Lines {
  readonly at: Where
  readonly language: 'text' | 'html' | 'tsx' | 'sh' | 'swift' | 'kotlin' | 'xml' | 'dart'
  readonly code: string
}

interface Version { readonly name: string; readonly from: string }

/** `other` is for any toolkit that has no code of its own here. */
export type Kit = 'web' | 'react' | 'swiftui' | 'compose' | 'react-native' | 'flutter' | 'other'
export interface Start {
  readonly kit: Kit
  /** What has to be there, each from that version on. Either of the two is enough where there is an `or`. */
  readonly needs: readonly (Version & { readonly or?: Version })[]
  /** The file to read first. */
  readonly opens: string
  readonly writes: readonly Lines[]
  /** The files that it needs. TypeScript reads whatever lies in a site or an app, and stops at code for another one. */
  readonly takes: readonly string[]
}
type Steps = Omit<Start, 'takes'>

export interface Begins {
  /** The folder of the files. */
  readonly name: string
  /** What the foundation is called. */
  readonly foundation: string | undefined
  readonly components: Components
  /** What each of them is called in React. */
  readonly called: ReadonlyMap<string, string>
  /** What each part is called in the code for apps, where there is any, and what its widget is in Flutter. */
  readonly apps: { readonly called: ReadonlyMap<string, string>; readonly widgets: ReadonlyMap<string, string> } | undefined
  /** Whether somebody writes in the page, so that the keyboard of a phone comes up over it. */
  readonly isTyped: boolean
  /** Whether some words of the page itself are a link. What one in a part does is for the part to take. */
  readonly isLinked: boolean
  readonly files: ReadonlySet<string>
  /** Those of them that each kind of code needs. */
  readonly takes: ReadonlyMap<Kit, ReadonlySet<string>>
  /** Where a picture lies for a page beside the folder. */
  readonly address: (picture: string) => string | undefined
}

/** The first version of each that the code runs with. That of React goes by what is in a design. */
export const SINCE = { 'Xcode': '26', 'iOS': '18', 'Android Gradle plugin': '9.3.1', 'Android': '7', 'React Native': '0.87', 'Expo SDK': '58', 'Flutter': '3.47' } as const
const since = (name: keyof typeof SINCE): Version => ({ name, from: SINCE[name] })
/**
 * The first version of React that the components run with. From 17 on, JSX is read without an import of React. What came to its types later
 * needs the version that has all of that: an older one can leave it out, and what is `inert` in a drawing would take a press.
 */
export const reactFor = (components: Components): string => ([...components.values()].some(({ tree }) => [...nodesOf(tree)].some(node => isElement(node) && isNewIn(node.tagName, attributesOf(node).map(({ name }) => name)))) ? '19' : '17')

/** The page without another name beside it, unless a part is called that too. */
export const pageIn = (called: Begins['called']): string => called.get(PAGE) ?? PAGE
export const screenIn = (name: string): string => `${typeFor(name)}Screen`
/** Only an element with this wears the foundation, and not what stands around it. */
export const wearing = (foundation: string): string => `data-wear="${foundation}"`

/** What parts wear in a page of somebody else, in the order to load it in. One has a sheet that keeps to it, where there can be one. */
export const stylesOf = (files: Begins['files'], parts: readonly Component[]): readonly string[] => [
  ...['ground.css', 'foundation.css', 'fonts.css'].filter(file => files.has(file)),
  ...parts.flatMap(({ name, css }) => { const file = `components/${name}`, scoped = `${file}.scoped.css`; return css ? [files.has(scoped) ? scoped : `${file}.css`] : [] }),
]

/** A longer one says less than sheet.html does. */
const LONGEST_EXAMPLE = 400
/** The shortest use of a part in the page that a page without a framework can have as well, and what it needs. */
function exampleIn({ components, address }: Begins): { readonly markup: string; readonly needs: readonly Component[] } | undefined {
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

/** Each kind of code that the files have, in the order in which the guide tells of them. */
export const startsOf = (given: Begins): readonly Start[] => stepsOf(given).map(steps => ({ ...steps, takes: [...given.takes.get(steps.kit) ?? []].toSorted() }))
function stepsOf(given: Begins): readonly Steps[] {
  const { name, foundation, components, called, apps, isTyped, files } = given, page = pageIn(called), parts = [...components.values()].filter(c => c.name !== PAGE), isPage = components.has(PAGE), react: Version = { name: 'React', from: reactFor(components) }
  const lines = (at: Where, language: Lines['language'], all: readonly string[]): readonly Lines[] => (all.length ? [{ at, language, code: all.join('\n') }] : [])
  const loads = (file: string) => `<link rel="stylesheet" href="${name}/${file}">`, runs = (part: Component) => `<script src="${name}/components/${part.name}.js" defer></script>`, imports = (file: string) => `import './${name}/${file}'`, styles = (needs: readonly Component[]) => stylesOf(files, needs)
  if (!isPage) {
    const elements = parts.filter(c => c.element), [first] = parts
    return [
      { kit: 'web', needs: [], opens: 'specimen.html', writes: lines('page', 'html', [...styles(elements).map(loads), ...elements.map(runs)]) },
      { kit: 'react', needs: [react], opens: first ? `components/${called.get(first.name) ?? first.name}.tsx` : 'foundation.css', writes: lines('start', 'tsx', styles(parts).map(imports)) },
    ]
  }
  const example = exampleIn(given), screen = screenIn(name)
  const own = example && [...styles(example.needs).map(loads), ...example.needs.map(runs), '', ...(foundation ? [`<div ${wearing(foundation)}>`, example.markup, '</div>'] : [example.markup])]
  return [
    { kit: 'web', needs: [], opens: 'sheet.html', writes: [...lines('address', 'text', [`${name}/sheet.html`]), ...lines('part', 'html', own ?? [])] },
    { kit: 'react', needs: [react], opens: `components/${page}.tsx`, writes: lines('page', 'tsx', [imports(`components/${page}.css`), `import { ${page} } from './${name}/components/${page}'`, '', `<${page} />`]) },
    ...(apps ? [
      { kit: 'swiftui', needs: [since('Xcode'), since('iOS')], opens: `swift/${screen}.swift`, writes: lines('page', 'swift', [`import ${moduleFor(name)}`, '', `${screen}()`]) },
      { kit: 'compose', needs: [since('Android Gradle plugin'), since('Android')], opens: `compose/${screen}.kt`, writes: [
        ...lines({ file: 'settings.gradle.kts' }, 'kotlin', [`include(":${name}")`]),
        ...lines({ file: 'app/build.gradle.kts' }, 'kotlin', ['dependencies {', `    implementation(project(":${name}"))`, '}']),
        // An app is told how high the keyboard is with both of these: developer.android.com/develop/ui/compose/system/setup-e2e.
        ...(isTyped ? [
          ...lines({ file: 'app/src/main/AndroidManifest.xml' }, 'xml', ['<activity', '    android:name=".MainActivity"', '    android:windowSoftInputMode="adjustResize">']),
          ...lines({ file: 'MainActivity.kt' }, 'kotlin', [
            'import androidx.activity.compose.setContent', 'import androidx.activity.enableEdgeToEdge', `import ${packageFor(name)}.${screen}`, '',
            'override fun onCreate(savedInstanceState: Bundle?) {', '    super.onCreate(savedInstanceState)', '    enableEdgeToEdge()', `    setContent { ${screen}() }`, '}',
          ]),
        ] : lines('page', 'kotlin', [`import ${packageFor(name)}.${screen}`, '', `${screen}()`])),
      ] },
      { kit: 'react-native', needs: [{ ...since('React Native'), or: since('Expo SDK') }], opens: `react-native/${screen}.tsx`, writes: [
        ...lines('shell-without-expo', 'sh', ['npx install-expo-modules@latest --non-interactive']),
        // expo-font looks for expo-asset and does not say so. npm lays that inside of expo in an app that was made without it, where nobody finds it.
        ...lines('shell', 'sh', [`npx expo install expo-asset expo-font react-native-safe-area-context${files.has('react-native/drawings.ts') ? ' react-native-svg' : ''}`]),
        ...lines('start', 'tsx', [
          "import { useFonts } from 'expo-font'", "import { SafeAreaProvider } from 'react-native-safe-area-context'",
          `import { ${screen} } from './${name}/react-native/${screen}'`, `import { fontFiles } from './${name}/react-native/theme'`, '',
          'export default function App() {', '  const [loaded] = useFonts(fontFiles)', `  return <SafeAreaProvider>{loaded && <${screen} />}</SafeAreaProvider>`, '}',
        ]),
      ] },
      { kit: 'flutter', needs: [since('Flutter')], opens: `lib/src/${snaked(screen)}.dart`, writes: [
        ...lines('shell', 'sh', [`flutter pub add "${pubFor(name)}@{path: ${name}}"`]),
        ...lines('page', 'dart', [`import 'package:${pubFor(name)}/${pubFor(name)}.dart';`, '', `const ${screen}()`]),
      ] },
      { kit: 'other', needs: [], opens: SCREEN_TYPES, writes: [] },
    ] satisfies readonly Steps[] : []),
  ]
}
