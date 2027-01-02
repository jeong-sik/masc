// How somebody begins to build with a design, in words: what to open first, and
// what the lines are for that load it in a page, in a site of React or in an app.
// DESIGN.md has it before the rest.
import { snaked } from '../native/flutter/code.ts'
import { type Component, PAGE, PAGE_OF, withNeeds } from './components/part.ts'
import { type Begins, type Lines, pageIn, reactFor, SINCE, screenIn, type Start, stylesOf, type Where, wearing } from './starts.ts'

/** All the files together. Somebody can have those for one kind of code alone, so whatever these lack is said to be in this. */
export const WHOLE = 'whole release'

/** What it has for an app that we write no code for. There are no lines to copy. */
export const OTHER = '### In an app with any other toolkit'

/** Lines of code. The fence is longer than any inside. */
function fenced({ at, language, code }: Lines): string[] {
  const fence = '`'.repeat(Math.max(2, ...[...code.matchAll(/`+/g)].map(m => m[0].length)) + 1)
  return [...(typeof at === 'object' ? [`In \`${at.file}\`:`] : []), `${fence}${language}\n${code}\n${fence}`]
}

/** The lines for a kind of code, or those of them that go there. */
type Fenced = (kit: Start['kit'], ...at: readonly Where[]) => string[]

/** The page in a site of React, and a part of it alone. */
function inReact({ name, foundation, components, called, apps, files }: Begins, parts: readonly Component[], lines: readonly string[]): string[] {
  const page = `components/${pageIn(called)}`, [one] = parts, alone = one && stylesOf(files, withNeeds([one.name], components)), inOrder = alone && alone.length > 1 ? `${alone.slice(0, -1).map(file => `\`${file}\``).join(', ')} and \`${alone.at(-1)}\`, in this order` : alone?.[0] && `\`${alone[0]}\``
  return [
    `### In React ${reactFor(components)} or later`,
    `The page is a component${parts.length ? `, and so is each part. \`${page}.tsx\` shows them in use` : ''}.${apps ? ` Of the ${WHOLE}, leave \`react-native/\` out of the site: TypeScript reads whatever lies there, and that is for an app.` : ''} Where the page is to be:`,
    ...lines,
    `It stands in an element with \`${PAGE_OF}="${name}"\`, which is as wide as its place. \`${page}.css\` has all that it wears and holds in there alone, so what the site says of every \`h1\` does not reach the page, and what the page says does not reach the site. A class of the site does, where the page has one of that name. So does what the site says of a state, such as \`a:hover\`, that the design has nothing for.`,
    `In the pages router of Next.js, the line that loads the styles goes into \`pages/_app\`. In a site with Tailwind v4 it can stand in the style sheet of the site as \`@import "./${name}/${page}.css" layer(components);\`. Then a class of Tailwind wins on an element of the page.`,
    ...(one ? [`For a part alone, such as \`<${called.get(one.name)}>\`, ${inOrder ? `load ${inOrder}, where the site begins${foundation ? `, and give an element around it \`${wearing(foundation)}\`` : ''}` : 'nothing else is needed'}.`] : []),
  ]
}

/** The page in an app: it scrolls by itself, and what is to happen where somebody taps is still to be written. */
function inApps({ name, files, takes, isTyped, isLinked }: Begins, parts: readonly Component[], { called, widgets }: NonNullable<Begins['apps']>, lines: Fenced): string[] {
  const firstIn = (names: ReadonlyMap<string, string>) => parts.map(one => names.get(one.name)).find(one => one !== undefined), isDrawn = files.has('react-native/drawings.ts'), part = firstIn(called), widget = firstIn(widgets), drawing = [...takes.get('other') ?? []].find(file => file.startsWith('drawings/'))
  const own = (what: string, folder: string, ending: string, its = part, file = its) => (its ? `Each part of the design is ${what} of its own, such as \`${its}\` in \`${folder}/${file}.${ending}\`, and the page shows them in use. ` : '')
  const waits = (what: string, takes: string, type: string) => `Every \`${what}\`${part ? ` and every part that takes an \`${takes}\` or another \`${type}\`` : ''} still waits for what it does.`, waitsToo = (where: string) => (isLinked ? ` So does a link among other words, ${where}.` : '')
  return [
    '### On iOS, in SwiftUI',
    `In Xcode ${SINCE.Xcode} or later, choose File, Add Package Dependencies, Add Local, and then this folder. It brings its fonts and pictures, and runs from iOS ${SINCE.iOS} on.`,
    ...lines('swiftui'),
    `${own('a view', 'swift', 'swift')}${waits('Button {}', 'action', '() -> Void')} A link is one of them, and \`screen.json\` has where it leads.${isLinked ? ' One among other words waits in \`.onLink { to in }\` instead, which is told that.' : ''}`,
    '### On Android, in Jetpack Compose',
    `Put this folder into the project of the app, which needs the Android Gradle plugin ${SINCE['Android Gradle plugin']} or later. It brings its fonts and pictures, and runs from Android ${SINCE.Android} on.${isTyped ? ' What somebody writes in stays above the keyboard where the activity has the two lines for that below.' : ''}`,
    ...lines('compose'),
    `${own('a function', 'compose', 'kt')}${waits('clickable(role = Role.Button) {}', 'onClick', '() -> Unit')}${waitsToo('in its \`onClick = {}\`')}`,
    '### In React Native',
    `Put this folder into the app, which needs React Native ${SINCE['React Native']} or later, or Expo SDK ${SINCE['Expo SDK']}. Of the ${WHOLE}, leave \`components/\` out: TypeScript reads whatever lies in the app, and those are for a site. An app that was made without Expo needs this first, once:`,
    ...lines('react-native', 'shell-without-expo'),
    `The page keeps clear of the bars of the phone with \`react-native-safe-area-context\`, which needs its \`SafeAreaProvider\` around the app.${isDrawn ? ' Its drawings need \`react-native-svg\`.' : ''} The fonts are loaded once, before \`${screenIn(name)}\`:`,
    ...lines('react-native', 'shell', 'start'),
    `${own('a component', 'react-native', 'tsx')}${waits('Pressable', 'onPress', '() => void')}${waitsToo('which is a \`<Text role="link">\`')}`,
    '### In Flutter',
    `Put this folder into the app, which needs Flutter ${SINCE.Flutter} or later, and add it to the packages of the app. It brings its fonts and pictures.`,
    ...lines('flutter'),
    `${own('a widget', 'lib/src', 'dart', widget, widget && snaked(widget))}${waits('Press', 'onPressed', 'VoidCallback')}${waitsToo('in its \`onTap: () {}\`')}`,
    OTHER,
    `\`screen.json\` has the page as it is on a phone: rows, columns, words, pictures and fields, each with its size and its look. \`screen.d.ts\` says what every word in it means, so read that first. ${part ? 'Each part of the design is a \`Component\` there, with what it takes. Build those before the \`body\`, which shows them in use. ' : ''}${drawing ? `\`${drawing}\` shows how it has to look, and \`page.html\` does at any width.` : '\`page.html\` shows how it has to look.'}`,
    'Besides the fields, only this can be pressed: what \`means\` calls a button or a link, every run of words that has a \`to\`, which is a link too, and the first thing in whatever \`folds\`, which opens and closes the rest. Some of that first thing can have an \`instead\`, which stands in its place while the rest is open, or while it is closed. What a button does is still to be written, and a link has where it leads.',
    `The ${WHOLE} has the same page in SwiftUI, Jetpack Compose, React Native and Flutter, to see how one of them does something.`,
  ]
}

export function beginning(given: Begins, starts: readonly Start[]): string[] {
  const { foundation, components, apps } = given, lines: Fenced = (kit, ...at) => starts.filter(one => one.kit === kit).flatMap(one => one.writes.filter(({ at: there }) => !at.length || at.includes(there)).flatMap(fenced))
  const parts = [...components.values()].filter(c => c.name !== PAGE), alone = lines('web', 'part')
  const worn = foundation ? ` A page that loads its styles wears the design as a whole. Where an element has \`${wearing(foundation)}\`, only that one does, with the paper, ink and text of the page, and the site around it stays as it was.` : ''
  const elsewhere = parts.length ? ['### In another framework', `The ${WHOLE} has the parts as they were written, in \`parts/\`. Carry over their markup and styles. There \`{name}\` stands for the attribute of that name, \`{name=words}\` has the words for when there is none, and \`asset:\` is for a picture in \`pictures/\`.`] : []
  if (!components.has(PAGE)) {
    return [
      '## How to begin',
      `Nobody has written a page yet. Open \`specimen.html\` to see what is decided. It has everything inside. To build with it, put this folder beside your pages. Lines break by the language of a page, so give yours the \`lang\` that \`specimen.html\` has.${worn}`,
      '### Without a framework',
      'A page of your own begins like this:',
      ...lines('web'),
      `### In React ${reactFor(components)} or later`,
      `${parts.length ? 'Each part is a component. ' : ''}The style sheets are loaded once, where the site begins, in this order:`,
      ...lines('react'),
      ...elsewhere,
    ]
  }
  return [
    '## How to begin',
    `Open \`page.html\` to see it. It has everything inside. On a site, put this folder beside your pages. Lines break by the language of a page, so give yours the \`lang\` that \`page.html\` has.${worn}`,
    '### Without a framework',
    'A site that has this folder beside its pages has the page at this address:',
    ...lines('web', 'address'),
    `It is the page as it was written, with the files beside it. A rule in its head lets it load those files and nothing else, so take that out when the site needs more.${alone.length ? ' A part goes into a page of your own like this:' : ''}`,
    ...alone,
    ...inReact(given, parts, lines('react')),
    ...(apps ? inApps(given, parts, apps, lines) : []),
    ...elsewhere,
  ]
}
