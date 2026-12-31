// What a sheet stands on before its author writes a line: no leftovers of the
// browser's own look, Korean lines that end between words, and the page itself
// in the paper, ink and text that the foundation decided. It lies in a cascade
// layer, so whatever the author writes wins over it.
import { cssName } from './css.ts'
import type { Values } from './values.ts'

/** The names that a foundation puts on the page itself, when it decides them. */
const ON_THE_PAGE = {
  'paper': 'background-color', 'ink': 'color', 'text.face': 'font-family', 'text.size': 'font-size',
  'text.weight': 'font-weight', 'text.lead': 'line-height', 'text.track': 'letter-spacing',
} as const

/** What the page itself wears. All that stands on it takes that over. */
export const pageStyle = (values: Values): string => [
  ...Object.entries(ON_THE_PAGE).flatMap(([name, property]) => (values.has(name) ? [`${property}: var(${cssName(name)})`] : [])),
  // A word is cut where it would run out of its box, and not to make a box narrower. With `anywhere` a column of a grid can shrink to one letter.
  'overflow-wrap: break-word', '-webkit-text-size-adjust: 100%',
].join('; ')

/** How its rules name what they are about: everything there is, the page itself, whatever is in such a state, and elements of these kinds. */
export interface Names { readonly every: string; readonly page: string; readonly such: (state: string) => string; readonly kinds: (tags: string) => string }
const asItIs = (text: string) => text
const IN_A_PAGE: Names = { every: '*, ::before, ::after', page: 'body', such: asItIs, kinds: asItIs }

/** Its rules. No two of them say the same thing of one element otherwise. */
export const groundRules = (values: Values, { every, page, such, kinds }: Names = IN_A_PAGE): readonly string[] => [
  `${every} { box-sizing: border-box; margin: 0; font-synthesis: none; }`,
  `${page} { ${pageStyle(values)}; }`,
  `${such(':lang(ko)')} { word-break: keep-all; }`,
  `${kinds('h1, h2, h3, h4, h5, h6')} { font: inherit; letter-spacing: inherit; text-wrap: balance; }`,
  `${kinds('p, li, dd, figcaption, blockquote')} { text-wrap: pretty; }`,
  `${kinds('a, button, input, select, textarea')} { font: inherit; letter-spacing: inherit; color: inherit; }`,
  `${kinds('button')} { background: none; border: 0; padding: 0; cursor: pointer; }`,
  `${kinds('img, svg, video, canvas')} { display: block; }`,
  `${kinds('img, video')} { max-width: 100%; height: auto; }`,
  `${kinds('table')} { border-collapse: collapse; }`,
]

const inside = (head: string, rules: string) => `${head} {\n${rules.replace(/^/gm, '  ')}\n}`
/** `wearer` selects what it lies under, for a page that can be somebody else's. */
export function ground(values: Values, wearer?: string): string {
  const rules = groundRules(values).join('\n')
  return `${inside('@layer ground', wearer ? inside(wearer, rules) : rules)}\n`
}
