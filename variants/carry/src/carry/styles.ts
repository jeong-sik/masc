// The style sheets of a release. foundation.css holds the names of the
// foundation with their relations still in them, and why each was decided. It
// sets nothing but names, so any site can load it. ground.css is what the sheet
// stands on besides.
import { cssName, schemeOf } from '../css.ts'
import { type Definition, FACETS } from '../foundation.ts'
import { ground } from '../ground.ts'
import type { Loss, Outcome } from '../loss.ts'
import { screenOf, type Values } from '../values.ts'
import { type Decided, hasDark, madeOf, valueOf, writtenOf } from './decided.ts'
import { along, ALONG, alongName, alongWith, counted, KNOWN_WIDTH, living, SCREEN_WIDTH } from './live.ts'

export const FOUNDATION_CSS = 'foundation.css', GROUND_CSS = 'ground.css'

/** Words that nobody can end a comment with, nor the page that the styles are written into. */
const comment = (text: string) => `/* ${text.replaceAll('*/', '* /').replaceAll('</', '< /')} */`

interface Row { readonly name: string; readonly value: string; readonly note: string }
const lines = (rows: readonly Row[], indent: string) => rows.map(({ name, value, note }) => `${indent}${name}: ${value};${note && ` ${comment(note)}`}`).join('\n')

export function foundationCss(decided: Decided, faces: readonly string[]): { readonly css: string; readonly lost: readonly Loss[] } {
  const { read, values } = decided, screen = screenOf(values), lost: Loss[] = []
  const lose = (what: string, outcome: Outcome, say: string) => { lost.push({ in: FOUNDATION_CSS, what, outcome, say }) }

  const row = (d: Definition, dark: boolean): Row & { readonly alive: boolean } => {
    const said = living(madeOf(d, dark), { look: name => valueOf(decided, name, dark), screen }), value = said ?? counted(valueOf(decided, d.name, dark), screen)
    // The numbers of a line that grows, and those that stand for a relation, do not tell what was meant.
    const unclear = said === undefined || /clamp\(|--_/.test(value)
    return { name: cssName(d.name), value, alive: said !== undefined, note: [...(unclear ? [writtenOf(d, dark)] : []), ...(d.because && !dark ? [`because ${d.because}`] : [])].join(' ') }
  }
  const rows = read.definitions.map(d => {
    const light = row(d, false), dark = hasDark(decided, d.name) ? row(d, true) : undefined, value = valueOf(decided, d.name, false)
    if (!light.alive || dark?.alive === false) lose(d.name, 'frozen', 'CSS has no words for how it is made, so its number stands there. Work it out again when what it is made of changes.')
    else if (value.kind === 'number' && value.narrow !== value.wide && value.unit !== 'px') lose(d.name, 'approximated', 'One number on every screen, that of the widest, as it was drawn.')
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
  const dark = [lines(ways(true), '    '), night].filter(Boolean).join('\n'), worn = `:root, [data-wear="${read.name}"]`
  const css = [
    comment(`${read.name}${read.about ? `, "${read.about}"` : ''}. Made from foundation.txt, and says the same. Write var(--name) in your styles, never the number.`),
    ...faces,
    ...(grows ? [KNOWN_WIDTH] : []),
    `${worn} {\n  color-scheme: ${schemeOf(values)};\n${helpers}${light}\n}`,
    ...(dark ? [`@media (prefers-color-scheme: dark) {\n  ${worn} {\n${dark}\n  }\n}`] : []),
  ].join('\n\n')
  return { css: `${css}\n`, lost }
}

export const groundCss = (values: Values): string => `${comment(
  'What sheet.html stands on: no leftovers of the look of the browser, and the page in the paper, ink and text of the foundation. Load it before every other style sheet. A site that has a ground of its own does not need it.',
)}\n${ground(values)}`
