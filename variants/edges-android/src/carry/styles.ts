// The style sheets of a release. foundation.css holds the names of the
// foundation with their relations still in them, and why each was decided.
// ground.css is what the sheet stands on besides. A site can wear them as a
// whole, or let one element wear them and stay as it was.
import { comment, cssName, cssValue, schemeOf } from '../css.ts'
import { saysOwn } from '../expression.ts'
import { type Definition, FACETS, type Foundation } from '../foundation.ts'
import { ground, pageStyle } from '../ground.ts'
import type { Loss } from '../loss.ts'
import { screenOf } from '../values.ts'
import { type Decided, hasDark, madeOf, valueOf, writtenOf } from './decided.ts'
import { along, ALONG, alongName, alongWith, KNOWN_WIDTH, living, SCREEN_WIDTH } from './live.ts'

export const FOUNDATION_CSS = 'foundation.css', GROUND_CSS = 'ground.css'
/** Whoever reads such a file again knows it for one of ours by these words. */
export const OPENING = 'Made from foundation.txt, and says the same.'

/** An element that says so wears the foundation alone. The page does where there is none, and is left as it is where there is one. */
const cornerOf = ({ name }: Pick<Foundation, 'name'>) => `[data-wear="${name}"]`
export const wearerOf = (read: Pick<Foundation, 'name'>): string => `:root:where(:not(:has(${cornerOf(read)}))), ${cornerOf(read)}`

interface Row { readonly name: string; readonly value: string; readonly note: string }
const lines = (rows: readonly Row[], indent: string) => rows.map(({ name, value, note }) => `${indent}${name}: ${value};${note && ` ${comment(note)}`}`).join('\n')

/** The names of a foundation for whoever is said to wear them, and what a page has to know before it reads them. */
export interface Named { readonly names: (worn: string) => readonly string[]; readonly known: readonly string[] }

export function foundationCss(decided: Decided, faces: readonly string[]): Named & { readonly css: string; readonly lost: readonly Loss[] } {
  const { read, values } = decided, screen = screenOf(values), lost: Loss[] = []

  const row = (d: Definition, dark: boolean): Row & { readonly alive: boolean } => {
    const made = madeOf(d, dark), said = living(made, { look: name => valueOf(decided, name, dark), screen }), value = said ?? cssValue(valueOf(decided, d.name, dark), screen)
    // The numbers of a line that grows, and those that stand for a relation, do not tell what was meant. Nor does a list of fonts that keep their own measures.
    const unclear = said === undefined || /clamp\(|--_/.test(value) || saysOwn(made)
    return { name: cssName(d.name), value, alive: said !== undefined, note: [...(unclear ? [writtenOf(d, dark)] : []), ...(d.because && !dark ? [`because ${d.because}`] : [])].join(' ') }
  }
  const rows = read.definitions.map(d => {
    const light = row(d, false), dark = hasDark(decided, d.name) ? row(d, true) : undefined
    if (!light.alive || dark?.alive === false) lost.push({ in: FOUNDATION_CSS, what: d.name, outcome: 'frozen', say: 'CSS cannot work it out as it was worked out here, so its number stands there. Change that too when what it is made of changes.' })
    // What is made of names that change in the dark changes with them by itself.
    return { facet: d.facet, light, dark: dark?.value === light.value ? undefined : dark }
  })
  const light = [undefined, ...FACETS].flatMap(facet => {
    const some = rows.filter(r => r.facet === facet).map(r => r.light)
    return some.length ? [`${facet ? `\n  ${comment(facet)}\n` : ''}${lines(some, '  ')}`] : []
  }).join('\n')
  const night = lines(rows.flatMap(r => r.dark ?? []), '    ')

  // How the products grow, for the names that they are made of.
  const ways = (dark: boolean): Row[] => read.definitions.flatMap(({ name }) => {
    if (!`${light}${night}`.includes(`var(${alongName(name)})`) || (dark && !hasDark(decided, name))) return []
    const by = valueOf(decided, name, dark)
    return by.kind === 'number' ? [{ name: alongName(name), value: alongWith(by), note: '' }] : []
  })
  const grows = `${light}${night}`.includes(ALONG)
  const helpers = grows ? `  ${comment(`How far this screen is on the way from ${screen.narrow}px to ${screen.wide}px, from 0 to 1. What is multiplied by a size that grows itself goes the way that is weighed by that size, and so grows in a straight line, as it was drawn.`)}
${lines([{ name: SCREEN_WIDTH, value: '100vw', note: '' }, { name: ALONG, value: along(screen), note: '' }, ...ways(false)], '  ')}\n` : ''
  const dark = [lines(ways(true), '    '), night].filter(Boolean).join('\n'), known = grows ? [KNOWN_WIDTH] : []
  const names = (worn: string) => [
    `${worn} {\n  color-scheme: ${schemeOf(values)};\n${helpers}${light}\n}`,
    ...(dark ? [`@media (prefers-color-scheme: dark) {\n  ${worn} {\n${dark}\n  }\n}`] : []),
  ]
  const css = [
    comment(`${read.name}${read.about ? `, "${read.about}"` : ''}. ${OPENING} Write var(--name) in your styles, never the number. The whole page has them, and where an element has ${cornerOf(read).slice(1, -1)}, only that one.`),
    ...faces,
    ...known,
    ...names(wearerOf(read)),
    `${comment('What the page itself wears in ground.css, for an element that wears this alone. A class of Tailwind on that element does not win over it, and one inside it does.')}\n${cornerOf(read)} { ${pageStyle(values)}; }`,
  ].join('\n\n')
  return { css: `${css}\n`, names, known, lost }
}

export const groundCss = ({ read, values }: Decided): string => `${comment(
  'What a page stands on: no leftovers of the look of the browser, and the paper, ink and text of the foundation. Load it before every other style sheet. Around an element that wears the foundation alone it changes nothing.',
)}\n${ground(values, wearerOf(read))}`
