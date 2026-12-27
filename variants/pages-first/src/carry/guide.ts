// DESIGN.md: what the next one who builds with a design has to know, a person
// or an agent. The other files say how things are, and this one why. Its
// headings are those of https://github.com/google-labs-code/design.md.
import { toHex } from '../colour.ts'
import { cssName, describe } from '../css.ts'
import { listed } from '../difference/say.ts'
import type { Value } from '../expression.ts'
import { few } from '../few.ts'
import type { Facet } from '../foundation.ts'
import type { Flow } from '../leads.ts'
import type { Loss } from '../loss.ts'
import { declarations } from '../syntax.ts'
import { attributeOf, isElement, nodesOf } from '../tree.ts'
import { screenOf } from '../values.ts'
import { beginning } from './begin.ts'
import { type Component, type Components, elementOf, pagesAmong, PAGES_CSS, scopeRootOf, withNeeds } from './components/part.ts'
import { type Decided, hasDark, valueOf, writtenOf } from './decided.ts'

export const GUIDE = 'DESIGN.md'

/** Words of others as words, whatever Markdown or a page would make of them. "10시~6시, 1~2개" would be struck through. */
const prose = (text: string) => text.replace(/\s+/g, ' ').replace(/[\\`*_[\]<>~]|&(?=#?\w+;)/g, '\\$&')
/** A longer fence than any inside. */
function code(text: string): string {
  const fence = '`'.repeat(Math.max(0, ...[...text.matchAll(/`+/g)].map(m => m[0].length)) + 1), line = text.replace(/\s+/g, ' ')
  return /^`|`$/.test(line) ? `${fence} ${line} ${fence}` : `${fence}${line}${fence}`
}

const HEADINGS: readonly (readonly [heading: string, facets: readonly Facet[]])[] = [
  ['Colors', ['colour']], ['Typography', ['type', 'scale']], ['Layout', ['space']], ['Shapes', ['shape']], ['Motion & Micro-interaction', ['motion']],
]
const told = (value: Value) => (value.kind === 'colour' ? toHex(value.colour) : describe(value))
/** Without what can be written one way or the other, such as .2 and 0.2. */
const bare = (text: string) => text.replace(/["\s]|\b0(?=\.)/g, '')
/** The end of a sentence, with the reason that its author gave. */
const because = (reason: string | undefined) => (reason ? `, because ${prose(reason)}${/[.!?]$/.test(reason) ? '' : '.'}` : '.')

function decisions(decided: Decided, isPage: boolean): string[] {
  const { read, values } = decided, { narrow, wide } = screenOf(values), dark = read.definitions.some(d => hasDark(decided, d.name))
  const line = (name: string, made: string, comes: string, dark: string | undefined, reason: string | undefined) =>
    `- ${code(cssName(name))} is ${code(made)}${bare(comes) === bare(made) ? '' : `, which is ${code(comes)}`}${dark ? `, and ${code(dark)} in the dark` : ''}${because(reason)}`
  return [
    '## How to read what was decided',
    `A line is a decision: its name, how it is made, what that comes to, and the reason in the words of whoever decided. What is made of other names follows them, so change those and not the result. ${code('16px..18px')} is 16px on a screen ${narrow}px wide, 18px on one ${wide}px wide, and grows evenly between.${dark ? ' What is said of the dark is for a device that is set to it.' : ''}`,
    ...HEADINGS.flatMap(([heading, facets]) => {
      const some = read.definitions.filter(d => d.facet && facets.includes(d.facet))
      return some.length ? [`## ${heading}`, some.map(d => line(d.name, writtenOf(d, false), told(valueOf(decided, d.name, false)), hasDark(decided, d.name) ? told(valueOf(decided, d.name, true)) : undefined, d.because)).join('\n')] : []
    }),
    ...(read.promises.length ? ['## Promises', `${isPage ? 'The drawings were' : 'No page was'} measured against these${isPage ? '' : ' yet'}. A change that breaks one undoes a decision.`, read.promises.map(p => `- ${code(p.text)}${because(p.because)}`).join('\n')] : []),
  ]
}

function component(part: Component, react: string, isPage: boolean, address: Told['address']): string {
  const named = [...part.slots].filter(Boolean).map(s => code(`slot="${s}"`)).join(', ')
  const about = part.about.map(prose).join(' ')
  const content = [...(part.slots.has('') ? ['What stands inside it is its content.'] : []), ...(named ? [`An element inside it with ${named} goes to a place of its own.`] : [])].join(' ') || 'It takes no content.'
  return `- ${code(elementOf(part, address))}, in React ${code(`<${react}>`)}${part.element ? '' : ` and nowhere else${isPage ? `, so ${code('sheet.html')} has its markup written out` : ''}`}.${about ? ` ${about}` : ''} ${content}${part.needs.size ? ` It is built from ${[...part.needs].map(code).join(', ')}.` : ''}`
}

/** A selector without a name in it finds every such element there is. */
const NAME = /[.#[]/
/** How far the style sheets of the components reach: scoped parts stay inside `@scope`, while `@keyframes` and any unscoped sheets hold for the whole site. */
function reachOf(components: Components, files: Told['files']): string | undefined {
  const classes = new Set<string>(), animations = new Set<string>(), kinds = new Set<string>()
  let scopedCount = 0, unscopedCount = 0, shared = 0
  for (const component of components.values()) {
    const isScoped = scopeRootOf(component, components) !== undefined
    let hasRules = false
    for (const { selectors, within } of declarations(component.css, 'sheet')) {
      // Words in a selector, such as ".pdf", name nothing.
      const [outer = '', ...inner] = selectors.map(s => s.replace(/"[^"]*"|'[^']*'/g, '""'))
      hasRules = true
      const moves = within.flatMap(rule => /^@(?:-\w+-)?keyframes\s+(.+)$/i.exec(rule)?.[1] ?? [])
      for (const name of moves) animations.add(name)
      if (moves.length || isScoped) continue
      for (const [, name = ''] of [outer, ...inner].join(' ').matchAll(/\.((?:[\w\u0080-\u{10ffff}-]|\\[^])+)/gu)) classes.add(name)
      if (!inner.some(s => NAME.test(s))) for (const one of outer.split(/,(?![^(]*\))/)) if (one.trim() && !NAME.test(one)) kinds.add(one.trim())
    }
    if (hasRules) {
      if (isScoped) scopedCount++
      else if (component.isPage && files.has(PAGES_CSS)) shared++
      else unscopedCount++
    }
  }
  if (!scopedCount && !unscopedCount && !shared) return undefined
  const all = (what: string, names: ReadonlySet<string>) => (names.size ? [`${what} ${[...names].map(code).join(', ')}`] : [])
  const named = [...all('classes', classes), ...all('animations', animations)]
  const sentences: string[] = []
  if (scopedCount) sentences.push(`Each part style sheet in ${code('components/')} is wrapped in ${code('@layer components')} and ${code('@scope')}, so its selectors stay inside that part and unlayered site styles win over them.`)
  if (unscopedCount) sentences.push(scopedCount ? `Unscoped style sheets in ${code('components/')} still hold for the whole site, as they did for the whole page in the drawings.` : `What the style sheets in ${code('components/')} say holds for the whole site, as it did for the whole page in the drawings.`)
  if (shared) sentences.push(`What ${code(PAGES_CSS)} says holds for the whole site, as it did for every page in the drawings.`)
  if (named.length) sentences.push(`Where the site has one of these global names for something else, one of the two has to change: ${named.join('; ')}.`)
  for (const say of all('They speak of every', kinds)) sentences.push(`${say} as well.`)
  return sentences.join(' ')
}

function componentsIn({ components, called, files, address }: Pick<Told, 'components' | 'called' | 'files' | 'address'>): string[] {
  if (!components.size) return []
  const pages = pagesAmong(components), isPage = pages.length > 0, parts = [...components.values()].filter(c => !c.isPage), one = parts.find(c => c.element)?.name, shown = withNeeds(pages.map(c => c.name), components), hidden = parts.filter(p => !shown.includes(p)), reach = reachOf(components, files)
  const isMeant = [...components.values()].some(c => [...nodesOf(c.tree)].some(n => isElement(n) && attributeOf(n, 'data-meant') !== undefined))
  const about = [
    ...(!isPage ? ['No page shows them in use yet.'] : parts.length ? [`${code('sheet.html')} shows them in use${hidden.length ? `, all but ${hidden.map(p => code(p.name)).join(', ')}` : ''}.`] : []),
    ...(one ? [`In a page each needs an end tag, as in ${code(`<${one}></${one}>`)}. A browser takes all that follows ${code(`<${one}/>`)} for its content. It knows one element by each name, so where two designs have a part of the same name, the one that is loaded first draws both.`] : []),
    ...(parts.some(p => [...p.slots].some(Boolean)) ? ['In React, what goes to a slot by its name is a prop of that name.'] : []),
    ...(isMeant ? [`Where an element has ${code('data-meant')}, something that looks like a fault is there on purpose, and it says why.`] : []),
  ].join(' ')
  return ['## Components', ...(about ? [about] : []), ...(reach ? [reach] : []), [...parts.map(c => component(c, called.get(c.name) ?? '', isPage, address)), ...(isPage ? [`- In React, ${listed(pages.map(c => code(`<${called.get(c.name) ?? c.name}>`)))} ${pages.length > 1 ? 'are the pages. They take' : 'is the page itself. It takes'} nothing.`] : [])].join('\n')]
}

/** What is told alike of several things is told once. */
function losses(lost: readonly Loss[]): string {
  const together = new Map<string, string[]>()
  for (const { in: file, what, say } of lost) { const key = JSON.stringify([file, say]); together.set(key, [...together.get(key) ?? [], what]) }
  return [...together].map(([key, what]) => { const [file, say] = JSON.parse(key) as [string, string]; return `- ${code(file)}, ${what.map(code).join(', ')}: ${prose(say)}` }).join('\n')
}

export interface Told {
  readonly name: string
  readonly version: string
  readonly decided: Decided | undefined
  readonly components: Components
  /** What each of them is called in React. */
  readonly called: ReadonlyMap<string, string>
  /** Where its pages lead, by their names. Empty for a page without one. */
  readonly flow: Flow
  readonly files: ReadonlySet<string>
  /** Where a picture lies for a page beside the folder. */
  readonly address: (picture: string) => string | undefined
  readonly lost: readonly Loss[]
}

export function guide({ name, version, decided, components, called, flow, files, address, lost }: Told): string {
  const has = (start: string) => [...files].some(f => f.startsWith(start)), about = decided?.read.about, isPage = pagesAmong(components).length > 0, several = flow.size > 1
  const asComponents = [
    ...(isPage ? [`${several ? 'each' : 'the'} page as a component of React 19`] : []),
    ...([...components.values()].some(c => !c.isPage) ? [`the parts as custom elements and as components of React${isPage ? '' : ' 19'}, with one scoped style sheet for both. Each custom element keeps its host node in place with ${code('display: contents')}, so frameworks can reconcile it without losing the node`] : []),
  ].join(', and ')
  const uses = [
    [`${[...flow.keys()][0] ?? 'page'}.html`, `is the ${several ? 'first ' : ''}page as it was drawn. It opens alone, with its fonts and pictures inside.${several ? ` So do the others, ${few([...flow.keys()].slice(1).map(page => code(`${page}.html`)))}.` : ''}`],
    ...(isPage ? [] : [['specimen.html', 'is no page, since nobody had written one yet. It shows what is decided, in use and in the amounts that it is meant for. It opens alone, with its fonts inside.'] as const]),
    ['sheet.html', several ? 'has all pages as they were written, one below the other, with the files beside it. It looks like none of the drawings.' : 'is the page as it was written, with the files beside it.'],
    ['foundation.css', `has every name as a custom property, with what it is made of still in it, and the fonts with their measures. It goes before the styles of the site. ${code('foundation.txt')} says the same for Design Studio, which drew this.`],
    ['fonts.css', 'has the fonts of the page with their measures.'],
    [PAGES_CSS, 'has the styles that all pages wear. What one page wears alone is in its component.'],
    ['ground.css', `takes away the look of the browser from whatever wears the foundation, and sets the page in its paper, ink and text. The parts were drawn on it. Everything else wins over it, so what a site says of every ${code('p')} or ${code('a')} shows in them too.`],
    ['tailwind.css', 'makes the names a theme of Tailwind v4. Its first lines say how to load it.'],
    ['tokens.json', `has the values for design tools that read the Design Tokens format${has('tokens.dark.json') ? `, and ${code('tokens.dark.json')} those of a dark screen` : ''}.`],
    ['components/', `has ${asComponents}.`],
    ['parts/', 'has the parts as they were written.'],
    ['pictures/', 'has the pictures.'],
    ['fonts/', 'has the whole fonts, for words that the drawing did not have. The licence of a font goes wherever the font goes.'],
    ['drawings/', several ? 'shows how each page has to look. A drawing that is called by a size alone has all of them beside each other.' : isPage ? 'shows how it has to look.' : `has pictures of ${code('specimen.html')}.`],
    ['story.txt', 'tells where the design came from and who chose it.'],
    ['release.json', 'names every file with its SHA-256.'],
    ['verify.mjs', `checks every file in ${code('release.json')} against its SHA-256 and verifies token completeness; run ${code('node verify.mjs')} in CI.`],
  ] as const
  return `${[
    `# ${name}`,
    `Version ${version}, for whoever builds with it next.${about ? ` ${prose(about)}` : ''}`,
    ...beginning({ name, foundation: decided?.read.name, components, called, flow, files, address }),
    ...(decided ? decisions(decided, isPage) : []),
    ...componentsIn({ components, called, files, address }),
    '## Files',
    uses.filter(([file]) => has(file)).map(([file, say]) => `- ${code(file)} ${say}`).join('\n'),
    ...(lost.length ? ['### What did not come along', losses(lost)] : []),
  ].join('\n\n')}\n`
}
