// A foundation read off a theme of Tailwind v4: the variables of @theme, whose
// first words say what they are for, and the custom properties that they stand on.
import { OPENING } from '../carry/tailwind.ts'
import type { Browser } from '../eyes/browser.ts'
import { declarations, deep, type Span, type Term, termsOf } from '../syntax.ts'
import type { Lifted } from './account.ts'
import { fromCss, type Kind } from './css.ts'
import { refersTo, type Sort } from './decides.ts'
import { PLAIN, spelled, worded } from './decisions.ts'
import { heldBy } from './kept.ts'
import { MADE_HERE } from './ours.ts'
import { type Edit, spliced, type Statement } from './places.ts'

/** What the first words of a variable say, https://tailwindcss.com/docs/theme#theme-variable-namespaces. A longer one stands before the one that it begins with. */
const SPACES: readonly (readonly [begins: string, sort: Sort])[] = [
  ['color', 'colour'], ['font-weight', 'weight'], ['font', 'face'], ['text-shadow', 'shadow'], ['text', 'size'], ['tracking', 'track'], ['leading', 'lead'],
  ['spacing', 'space'], ['breakpoint', 'measure'], ['container', 'measure'], ['radius', 'radius'], ['shadow', 'shadow'], ['inset-shadow', 'shadow'], ['drop-shadow', 'shadow'],
  ['ease', 'curve'], ['blur', 'space'], ['perspective', 'space'], ['aspect', 'ratio'], ['zoom', 'ratio'], ['tab-size', 'ratio'],
]
/** What a size brings along, after two more hyphens. */
const BESIDE: ReadonlyMap<string, Sort> = new Map([['line-height', 'lead'], ['letter-spacing', 'track'], ['font-weight', 'weight']])
/** What belongs to words ends a name of a foundation, as in title.size. */
const OF_WORDS: ReadonlySet<Sort> = new Set(['face', 'size', 'weight', 'lead', 'track'])

const spaceOf = (variable: string) => { const whole = variable.replace(/^--/, ''); return SPACES.find(([begins]) => whole === begins || whole.startsWith(`${begins}-`)) }

/** --text-title--line-height is title.lead, --color-mint-500 is mint-500, and --radius-lg is radius.lg. */
export function readName(variable: string): { readonly sort: Sort; readonly name: string } | undefined {
  const found = spaceOf(variable)
  if (!found) return undefined
  const [space, usual] = found, [rest = '', beside] = variable.slice(`--${space}-`.length).split('--'), sort = beside === undefined ? usual : BESIDE.get(beside), word = worded(rest)
  if (!sort) return undefined
  const isName = /^[a-z]/.test(word)
  if (sort === 'colour') return { sort, name: isName ? word : [PLAIN.colour, word].filter(Boolean).join('.') }
  if (OF_WORDS.has(sort)) return { sort, name: !isName ? [PLAIN[sort], word].filter(Boolean).join('.') : word.endsWith(sort) ? word : `${word}.${sort}` }
  return { sort, name: [space === 'spacing' ? PLAIN.space : space, word].filter(Boolean).join('.') }
}

/** The rule, and a place of its own in the layer that Tailwind puts it into. Wherever else a style sheet gives such a variable a value, that is stronger. */
const THEME = '@theme', LAYER = '@layer theme.variables'
const isThemed = (one: Statement | undefined): boolean => one?.declaration.within.some(rule => rule.toLowerCase() === LAYER) ?? false

export const TAILWIND: Kind = {
  from: 'tailwind',
  naming(said, { wide }) {
    const by = (property: string) => heldBy(said, wide, property), read = (property: string) => (isThemed(by(property)) ? readName(property) : undefined)
    return {
      sortOf: property => read(property)?.sort,
      nameOf: property => read(property)?.name ?? spelled(property),
      without({ own = '', light }, all) {
        const one = by(own), [term, more] = one?.declaration.terms ?? [], of = more ? undefined : refersTo(term)
        if (!isThemed(one)) return undefined
        if (of !== undefined && all.has(of) && !isThemed(by(of))) return { of, why: 'they only make classes of names that have a line of their own' }
        return /-0$/.test(own) && light.kind === 'number' && light.wide === 0 ? { why: '0 is 0 without a name' } : undefined
      },
    }
  },
  renamed: 'The first word of a theme variable says what it is for. In a foundation the facet says that, or the last word.',
  missing: 'Values are made of them, and they stand in another file. Those of Tailwind itself are in tailwindcss/theme.css. Put all into one file, and import that.',
  nothing: 'this has no @theme with names such as --color-ink: #222, and no other custom property for the page. Tailwind v4 has its theme in CSS; a tailwind.config.js of the versions before is not read',
}

/** One that went out from here has the names alone. What somebody wrote into it since, or the values from beside it, is read like any other. */
const OURS: Kind = { ...TAILWIND, missing: `Values are made of them. ${MADE_HERE}.` }

const isWord = (term: Term | undefined, text: string): boolean => term?.kind === 'word' && term.text.toLowerCase() === text
/** The names that a theme takes away again, as --color-*: initial does with all colours before it. */
const taking = (theme: readonly Term[]): (Span & { readonly text: string })[] =>
  theme.flatMap((term, i) => { const star = theme[i + 1]; return term.kind === 'word' && term.text.startsWith('--') && star?.kind === 'mark' && star.text === '*' && isWord(theme[i + 3], 'initial') ? [term] : [] })

/**
 * The same style sheet with rules that a browser knows: every @theme is the one
 * that Tailwind makes of it, and what is for the dark is for a dark screen.
 */
export function unfolded(source: string): string {
  const edits: Edit[] = [], taken: (Span & { readonly text: string })[] = [], left: (readonly Term[])[] = [termsOf(source)]
  for (let all = left.pop(); all; all = left.pop()) for (const [i, term] of all.entries()) {
    const [next, after] = all.slice(i + 1, i + 3)
    if (term.kind === 'block') left.push(term.inside)
    if (isWord(term, '@variant') && isWord(next, 'dark') && next && after?.kind === 'block') edits.push({ from: term.from, to: next.to, text: '@media (prefers-color-scheme: dark)' })
    if (!isWord(term, THEME)) continue
    // Between the two stand words such as inline and static.
    const block = all.slice(i).find(t => t.kind === 'block' || (t.kind === 'mark' && t.text === ';'))
    if (block?.kind !== 'block') continue
    const isClosed = source[block.to - 1] === '}'
    edits.push({ from: term.from, to: block.from + 1, text: `${LAYER}{:root{` }, { from: isClosed ? block.to - 1 : block.to, to: block.to, text: '}}' })
    taken.push(...taking(block.inside))
  }
  const gone = declarations(source, 'sheet').filter(({ property, to, within }) => within.some(rule => rule.toLowerCase().startsWith(THEME)) && taken.some(by => to <= by.from && property.startsWith(by.text) && (by.text === '--' || spaceOf(property) === spaceOf(by.text))))
  return spliced(source, [...edits, ...gone.map(({ from, to }) => ({ from, to, text: '' }))])
}
export const holdsTheme = (source: string): boolean => [...deep(termsOf(source))].some(term => isWord(term, THEME))

export const fromTailwind = (source: string, name: string, lang: string, browser: Browser): Promise<Lifted> => fromCss(unfolded(source), name, lang, browser, source.includes(OPENING) ? OURS : TAILWIND)
