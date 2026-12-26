// The fonts that a draft can ask for, read from its words alone: at every
// width, in the dark, under a pointer. A drawing shows only those of its own
// frame. This may name more than is ever drawn and never less, so that a draft
// whose fonts were all fetched is drawn whole.
import { type DefaultTreeAdapterTypes as Tree, parseFragment } from 'parse5'
import { families } from './faces.ts'
import type { Values } from './values.ts'

export interface Wanted {
  /** Lists of families that Google Fonts serves, each in the order that it is tried. */
  readonly stacks: readonly (readonly string[])[]
  readonly weights: readonly number[]
  readonly italic: boolean
  readonly letters: ReadonlySet<string>
}

const UNDRAWN = new Set(['style', 'script', 'noscript', 'template', 'title'])
/** Attributes that set a font where no style does. */
const SETS: Readonly<Record<string, string>> = { 'font-family': 'font-family', face: 'font-family', 'font-weight': 'font-weight', 'font-style': 'font-style' }
const SLANTED = new Set(['em', 'i', 'cite', 'dfn', 'address', 'var'])
const HEAVIER = new Set(['b', 'strong'])

interface Words { styles: string; said: string; readonly tags: Set<string> }

function wordsOf(sources: readonly string[]): Words {
  const words: Words = { styles: '', said: '', tags: new Set() }
  // By a list, since a page can nest deeper than a function can call itself.
  const left = sources.map((source): { readonly node: Tree.Node; readonly drawn: boolean } => ({ node: parseFragment(source), drawn: true }))
  for (let next = left.pop(); next; next = left.pop()) {
    const { node, drawn } = next
    if (node.nodeName === '#text' && 'value' in node && drawn) words.said += node.value
    if ('attrs' in node) {
      words.tags.add(node.tagName)
      for (const { name, value } of node.attrs) {
        if (name === 'style') words.styles += `;${value};`
        else if (SETS[name]) words.styles += `;${SETS[name]}:${value};`
        // A part can write out any attribute that it is given, and so can a style.
        else words.said += value
      }
    }
    if (!('childNodes' in node)) continue
    if (node.nodeName === 'style') words.styles += `;${node.childNodes.map(c => ('value' in c ? c.value : '')).join('')};`
    for (const child of node.childNodes) left.push({ node: child, drawn: drawn && !UNDRAWN.has(node.nodeName) })
  }
  words.styles = words.styles.replace(/\/\*[^]*?\*\//g, ' ')
  return words
}

const ESCAPED = /\\([0-9a-f]{1,6})\s?/gi, LAST_CODE = 0x10ffff
const unescaped = (text: string) => text.replace(ESCAPED, (_, digits: string) => { const code = parseInt(digits, 16); return code <= LAST_CODE ? String.fromCodePoint(code) : '' })

function lettersIn({ styles, said }: Words): Set<string> {
  const written = [...styles.matchAll(/"([^"]*)"|'([^']*)'/g)].map(m => unescaped(m[1] ?? m[2] ?? '')).join('')
  // Styles can set any word in capitals.
  return new Set([...`${said}${written}`].flatMap(l => [l, ...l.toUpperCase(), ...l.toLowerCase()]).filter(l => l > ' '))
}

/** The families in a list of them, also after the weight and size of the short form. */
const familiesIn = (value: string): string[] => value.split(',').flatMap(piece => {
  const words = (/["']([^"']*)["']/.exec(piece)?.[1] ?? piece.replace(/[()]|!important/g, ' ')).trim().split(/\s+/)
  const name = words.map((_, i) => words.slice(i).join(' ')).find(n => families.has(n.toLowerCase()))
  return name === undefined ? [] : [name]
})

const REGULAR = 400, BOLD = 700, BLACK = 900
/** Every weight that a browser can be asked for; CSS Fonts 4, 2.2 and 2.2.1. */
function weightsIn({ styles, tags }: Words, values: Values): number[] {
  const found = new Set([REGULAR, BOLD])
  const add = (n: number) => { if (n >= 100 && n <= 1000) found.add(n) }
  for (const [, value = ''] of styles.matchAll(/(?:font-weight|font|font-variation-settings|--[\w-]+)\s*:\s*([^;{}]*)/gi)) for (const [n] of value.matchAll(/(?<![\w.#-])\d{3,4}(?![\w.%-])/g)) add(Number(n))
  for (const settled of values.values()) for (const value of [settled.light, settled.dark]) if (value?.kind === 'number' && value.unit === '') { add(value.narrow); add(value.wide) }
  // What is reckoned from another weight can come out as any.
  if (/\blighter\b|font-weight\s*:\s*[^;{}]*\b(calc|min|max|clamp)\(/i.test(styles)) return [100, 200, 300, 400, 500, 600, 700, 800, 900]
  if ([...tags].some(t => HEAVIER.has(t)) || /\bbolder\b/i.test(styles)) found.add(BLACK)
  return [...found].sort((a, b) => a - b)
}

export function wantedBy(sources: readonly string[], values: Values): Wanted {
  const words = wordsOf(sources), letters = lettersIn(words), weights = weightsIn(words, values)
  const italic = /\b(italic|oblique)\b/i.test(words.styles) || [...words.tags].some(t => SLANTED.has(t))
  const stacks = [
    ...[...values.values()].flatMap(({ light, dark }) => [light, dark]).flatMap(v => (v?.kind === 'face' ? [v.families.filter(f => families.has(f.toLowerCase()))] : [])),
    ...[...words.styles.matchAll(/(?:font-family|font|--[\w-]+)\s*:\s*([^;{}]*)/gi)].map(m => familiesIn(m[1]!)),
  ].filter(stack => stack.length)
  return { stacks: [...new Map(stacks.map(stack => [stack.join().toLowerCase(), stack])).values()], weights, italic, letters }
}
