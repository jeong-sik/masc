// DESIGN.md: what the next one who builds with a design has to know, a person
// or an agent. The other files say how things are, and this one why. Its
// headings are those of https://github.com/google-labs-code/design.md.
import { toHex } from '../colour.ts'
import { cssName, describe } from '../css.ts'
import { saysOwn, type Value } from '../expression.ts'
import type { Definition, Facet } from '../foundation.ts'
import type { Loss } from '../loss.ts'
import { declarations } from '../syntax.ts'
import { attributeOf, isElement, nodesOf } from '../tree.ts'
import { madeFor } from '../values.ts'
import { beginning, WHOLE } from './begin.ts'
import { GIVES_WAY } from './components/element.ts'
import { type Component, type Components, elementOf, PAGE, scopeRootOf, withNeeds } from './components/part.ts'
import { type Decided, hasDark, valueOf, writtenOf } from './decided.ts'
import type { Begins, Start } from './starts.ts'

export const GUIDE = 'DESIGN.md'
/** Whoever reads such a file again knows it for one of ours by this sentence. */
export const OPENING = 'A line is a decision: its name, how it is made, what that comes to, and the reason in the words of whoever decided.'

/** Words of others as words, whatever Markdown or a page would make of them. "10시~6시, 1~2개" would be struck through. */
const prose = (text: string) => text.replace(/\s+/g, ' ').replace(/[\\`*_[\]<>~]|&(?=#?\w+;)/g, '\\$&')
/** A longer fence than any inside. */
function code(text: string): string {
  const fence = '`'.repeat(Math.max(0, ...[...text.matchAll(/`+/g)].map(m => m[0].length)) + 1), line = text.replace(/\s+/g, ' ')
  return /^`|`$/.test(line) ? `${fence} ${line} ${fence}` : `${fence}${line}${fence}`
}

export const HEADINGS: readonly (readonly [heading: string, facets: readonly Facet[]])[] = [
  ['Colors', ['colour']], ['Typography', ['type', 'scale']], ['Layout', ['space']], ['Shapes', ['shape']], ['Motion & Micro-interaction', ['motion']],
]
export const told = (value: Value): string => (value.kind === 'colour' ? toHex(value.colour) : describe(value))
/** Without what can be written one way or the other, such as .2 and 0.2. */
export const bare = (text: string): string => text.replace(/["'\s]|\b0(?=\.)/g, '')
/** The end of a sentence, with the reason that its author gave. */
const because = (reason: string | undefined) => (reason ? `, because ${prose(reason)}${/[.!?]$/.test(reason) ? '' : '.'}` : '.')

function decisions(decided: Decided, isPage: boolean): string[] {
  const { read, values } = decided, { narrow, wide } = madeFor(values), dark = read.definitions.some(d => hasDark(decided, d.name))
  const line = (d: Definition): string => {
    const comes = (dark: boolean) => told(valueOf(decided, d.name, dark))
    const made = (dark: boolean) => { const text = writtenOf(d, dark), is = comes(dark); return `${code(text)}${bare(is) === bare(text) ? '' : `, which is ${code(is)}`}` }
    // What only follows others into the dark comes to something else there, and nobody decided that.
    const dark = d.dark ? `, and in the dark ${made(true)}` : hasDark(decided, d.name) ? `, and ${code(comes(true))} in the dark` : ''
    return `- ${code(cssName(d.name))} is ${made(false)}${dark}${because(d.because)}`
  }
  return [
    '## How to read what was decided',
    `${OPENING} What is made of other names follows them, so change those and not the result. ${narrow < wide ? `${code('16px..18px')} is 16px on a screen ${narrow}px wide, 18px on one ${wide}px wide, and grows evenly between.` : `All of it is for one width, ${narrow}px, and no length grows with the screen.`}${read.definitions.some(d => saysOwn(d.value) || saysOwn(d.dark)) ? ` ${code('own( )')} stands around fonts that are as large as they are by themselves.` : ''}${dark ? ' What is said of the dark is for a device that is set to it.' : ''}`,
    ...HEADINGS.flatMap(([heading, facets]) => {
      const some = read.definitions.filter(d => d.facet && facets.includes(d.facet))
      return some.length ? [`## ${heading}`, some.map(line).join('\n')] : []
    }),
    ...(read.promises.length ? ['## Promises', `${isPage ? 'The drawings were' : 'No page was'} measured against these${isPage ? '' : ' yet'}. A change that breaks one undoes a decision.`, read.promises.map(p => `- ${code(p.text)}${because(p.because)}`).join('\n')] : []),
  ]
}

function component(part: Component, react: string, isPage: boolean, address: Told['address']): string {
  const named = [...part.slots].filter(Boolean).map(s => code(`slot="${s}"`)).join(', ')
  const about = part.about.map(prose).join(' ')
  const content = [...(part.slots.has('') ? ['What stands inside it is its content.'] : []), ...(named ? [`An element inside it with ${named} goes to a place of its own.`] : [])].join(' ') || 'It takes no content.'
  return `- ${code(elementOf(part, address))}, in React ${code(`<${react}>`)}${part.element ? '' : ` and nowhere else${isPage ? ': without React a page has its markup written out' : ''}`}.${about ? ` ${about}` : ''} ${content}${part.needs.size ? ` It is built from ${[...part.needs].map(code).join(', ')}.` : ''}`
}

/** A selector without a name in it finds every such element there is. */
const NAME = /[.#[]/
/** How far the style sheets of the components reach: their names, which a site can have too, and what those say of elements by their kind that hold for a whole site. */
function reachOf(components: Components): string | undefined {
  const classes = new Set<string>(), animations = new Set<string>(), kinds = new Set<string>()
  const parts = [...components.values()].filter(c => c.css && c.name !== PAGE), open = parts.filter(c => scopeRootOf(c, components) === undefined), scoped = parts.find(c => !open.includes(c))?.name
  for (const component of components.values()) for (const { selectors, within } of declarations(component.css, 'sheet')) {
    // Words in a selector, such as ".pdf", name nothing.
    const [outer = '', ...inner] = selectors.map(s => s.replace(/"[^"]*"|'[^']*'/g, '""'))
    const moves = within.flatMap(rule => /^@(?:-\w+-)?keyframes\s+(.+)$/i.exec(rule)?.[1] ?? [])
    for (const name of moves) animations.add(name)
    if (moves.length) continue
    for (const [, name = ''] of [outer, ...inner].join(' ').matchAll(/\.((?:[\w\u0080-\u{10ffff}-]|\\[^])+)/gu)) classes.add(name)
    if (open.includes(component) && !inner.some(s => NAME.test(s))) for (const one of outer.split(/,(?![^(]*\))/)) if (one.trim() && !NAME.test(one)) kinds.add(one.trim())
  }
  const listed = (what: string, names: ReadonlySet<string>) => (names.size ? [`${what} ${[...names].map(code).join(', ')}`] : []), named = [...listed('classes', classes), ...listed('animations', animations)]
  return [
    ...(scoped ? [`In a site, the styles of a part are in a sheet such as ${code(`components/${scoped}.scoped.css`)}. Its rules hold inside that part alone: in its element, and in what has ${code(`data-part="${scoped}"`)}, as its component of React has. What is named for a whole page, such as an animation, and what is said of ${code(':root')}, ${code('html')} and ${code('body')} still hold everywhere. Where there is a sheet of the same name without ${code('.scoped')}, that one holds for the whole page that loads it.`] : []),
    ...listed('What is said for a part holds for the whole site, as it did for the whole page in the drawings, for', new Set(open.map(c => c.name))).map(say => `${say}.`),
    ...listed('It is about every', kinds).map(say => `${say} there.`),
    ...(named.length ? [`Where the site has one of these names for something else, one of the two has to change: ${named.join('; ')}.`] : []),
  ].join(' ') || undefined
}

function componentsIn(components: Components, called: ReadonlyMap<string, string>, address: Told['address']): string[] {
  if (!components.size) return []
  const isPage = components.has(PAGE), parts = [...components.values()].filter(c => c.name !== PAGE), one = parts.find(c => c.element)?.name, shown = withNeeds([PAGE], components), hidden = parts.filter(p => !shown.includes(p)), reach = reachOf(components)
  const isMeant = [...components.values()].some(c => [...nodesOf(c.tree)].some(n => isElement(n) && attributeOf(n, 'data-meant') !== undefined))
  const about = [
    ...(!isPage ? ['No page shows them in use yet.'] : parts.length ? [`The page shows them in use${hidden.length ? `, all but ${hidden.map(p => code(p.name)).join(', ')}` : ''}.`] : []),
    ...(one ? [`In a page each needs an end tag, as in ${code(`<${one}></${one}>`)}. A browser takes all that follows ${code(`<${one}/>`)} for its content. It knows one element by each name, so where two designs have a part of the same name, the one that is loaded first draws both.`] : []),
    ...(parts.some(p => [...p.slots].some(Boolean)) ? ['In React, what goes to a slot by its name is a prop of that name.'] : []),
    ...(isMeant ? [`Where an element has ${code('data-meant')}, something that looks like a fault is there on purpose, and it says why.`] : []),
  ].join(' ')
  return ['## Components', ...(about ? [about] : []), ...(reach ? [reach] : []), [...parts.map(c => component(c, called.get(c.name) ?? '', isPage, address)), ...(isPage ? [`- In React, ${code(`<${called.get(PAGE) ?? PAGE}>`)} is the page itself. It takes nothing.`] : [])].join('\n')]
}

/** What a site has to know that has some of these fonts already, or takes others. */
function sizes(fonts: Told['fonts']): string {
  const some = (isLevelled: boolean) => [...fonts].flatMap(([family, is]) => (is === isLevelled ? [code(family)] : [])), level = some(true), own = some(false)
  return [
    ...(level.length ? [` It levels ${level.join(', ')}: at one size the letters of every font come out equally tall. A rule of the site for ${level.length > 1 ? 'one of these fonts' : 'this font'} would show other sizes than those that were drawn, so take that out.`] : []),
    ...(own.length ? [` ${own.join(', ')} ${own.length > 1 ? 'keep their' : 'keeps its'} own measures, so a copy that the site has already shows the same sizes.`] : []),
  ].join('')
}

/** What is told alike of several things is told once. */
function losses(lost: readonly Loss[]): string {
  const together = new Map<string, string[]>()
  for (const { in: file, what, say } of lost) { const key = JSON.stringify([file, say]); together.set(key, [...together.get(key) ?? [], what]) }
  return [...together].map(([key, what]) => { const [file, say] = JSON.parse(key) as [string, string]; return `- ${code(file)}, ${what.map(code).join(', ')}: ${prose(say)}` }).join('\n')
}

export interface Told extends Begins {
  readonly version: string | undefined
  readonly decided: Decided | undefined
  /** How to begin with each kind of code. */
  readonly starts: readonly Start[]
  /** The families that it has fonts of, each with whether its rules level it. */
  readonly fonts: ReadonlyMap<string, boolean>
  readonly lost: readonly Loss[]
}

export function guide(whole: Told): string {
  const { name, version, decided, components, called, files, takes, starts, fonts, address, lost } = whole
  const has = (start: string) => [...files].some(f => f.startsWith(start)), isTaken = (start: string) => [...takes.values()].some(all => [...all].some(f => f.startsWith(start))), about = decided?.read.about, isPage = components.has(PAGE)
  const asComponents = [
    ...(isPage ? ['the page as a component of React'] : []),
    ...([...components.keys()].some(c => c !== PAGE) ? [`the parts as custom elements and as components of React, with the same style sheets. An element stays where it is put, so React can change its attributes and what stands inside it. Where a server sends the page that React wakes up, take the components of React, since an element can draw itself before that and React then finds other children than it sent. With ${code(GIVES_WAY)} on its script${isPage ? `, as in ${code('sheet.html')},` : ''} what the part draws takes the place of the element`] : []),
  ].join(', and ')
  const uses = [
    ['page.html', 'is the page as it was drawn. It opens alone, with its fonts and pictures inside.'],
    ['specimen.html', 'is no page, since nobody had written one yet. It shows what is decided, in use and in the amounts that it is meant for. It opens alone, with its fonts inside.'],
    ['sheet.html', 'is the page as it was written, with the files beside it.'],
    ['foundation.css', `has every name as a custom property, with what it is made of still in it, and the fonts with their measures. It goes before the styles of the site.${sizes(fonts)}`],
    ['foundation.txt', `says the same as ${code('foundation.css')} for Design Studio, which drew this.`],
    ['fonts.css', `has the fonts of the page with their measures.${sizes(fonts)}`],
    ['ground.css', `takes away the look of the browser from whatever wears the foundation, and sets the page in its paper, ink and text. The parts were drawn on it. Everything else wins over it, so what a site says of every ${code('p')} or ${code('a')} shows in them too.`],
    ['tailwind.css', 'makes the names a theme of Tailwind v4. Its first lines say how to load it.'],
    ['tokens.json', `has the values for design tools that read the Design Tokens format${has('tokens.dark.json') ? `, and ${code('tokens.dark.json')} those of a dark screen` : ''}.`],
    ['components/', `has ${asComponents}.`],
    ['parts/', 'has the parts as they were written.'],
    ['pictures/', 'has the pictures.'],
    ['fonts/', `has the whole fonts, for words that the drawing did not have.${has('screen.json') ? ` An app takes those that end in ${code('.ttf')} or ${code('.otf')}, one for each weight.` : ''} The licence of a font goes wherever the font goes.`],
    ['Package.swift', `makes this folder a package for Xcode, and ${code('swift/')} has its code: the page as it is on a phone, in SwiftUI.`],
    ['build.gradle.kts', `makes this folder a module of an Android app, and ${code('compose/')} has its code: the page as it is on a phone, in Jetpack Compose.`],
    ['react-native/', 'has the page as it is on a phone, as a component of React Native.'],
    ['pubspec.yaml', `makes this folder a package for Flutter, and ${code('lib/')} has its code: the page as it is on a phone, as a widget.`],
    ['screen.json', 'says how that page is laid out, as rows and columns with their sizes, colours and fonts, and has each part of the design once, with what it takes. It is there for whoever writes the page for another toolkit.'],
    ['screen.d.ts', `says what every word of ${code('screen.json')} means, as types of TypeScript.`],
    ['drawings/', isPage ? 'shows how it has to look.' : `has pictures of ${code('specimen.html')}.`],
    ['story.txt', 'tells where the design came from, and when somebody chose it or that nobody did.'],
    ['release.json', 'names every file with its SHA-256, and tells a program how to begin with each kind of code, as it stands above, and which of the files that takes.'],
    ['verify.mjs', `checks every file in ${code('release.json')} against its SHA-256${has('tokens.json') ? ' and verifies token completeness' : ''}; run ${code('node verify.mjs')} in CI.`],
  ] as const
  /** What the files are that some kind of code takes, or those that none does. */
  const listed = (isFor: boolean): string => uses.filter(([file]) => has(file) && isTaken(file) === isFor).map(([file, say]) => `- ${code(file)} ${say}`).join('\n'), apart = listed(false)
  return `${[
    `# ${name}`,
    `${version === undefined ? 'For' : `Version ${version}, for`} whoever builds with it next.${about ? ` ${prose(about)}` : ''}`,
    ...beginning(whole, starts),
    ...(decided ? decisions(decided, isPage) : []),
    ...componentsIn(components, called, address),
    '## Files',
    'Whoever takes the files for one kind of code has those that it needs, and none that are only for another.',
    listed(true),
    ...(apart ? [`### Only in the ${WHOLE}`, apart] : []),
    ...(lost.length ? ['### What did not come along', losses(lost)] : []),
  ].join('\n\n')}\n`
}
