// The fonts that a draft can ask for, read from its words alone: at every
// width, in the dark, under a pointer. A drawing shows only those of its own
// frame. This may name more than is ever drawn and never less, so that a draft
// whose fonts were all fetched is drawn whole.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { families } from './faces.ts'
import { counterLetters, type Sources, treesOf } from './letters.ts'
import type { Values } from './values.ts'

export interface Wanted {
  /** Lists of families that can be had by their name, each in the order that it is tried. */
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

// All of this goes over a text once, however it is written: no limit of a
// drawing can stop it.

/** Words in quotes, to the end of their line where they stay open, or a comment, to the end of all. */
const ASIDE = /"([^"\\\n]*(?:\\[^][^"\\\n]*)*)"?|'([^'\\\n]*(?:\\[^][^'\\\n]*)*)'?|\/\*(?:[^]*?\*\/|[^]*)/g
const uncommented = (style: string) => style.replace(ASIDE, found => (found.startsWith('/*') ? ' ' : found))

// A part writes `{face=Dongle}` for what the sheet gives it as `face`, and for
// Dongle where it gives nothing. In CSS the first of these is attr(face).
const asCss = (value: string) => value.replace(/\{([\w-]+)(?:=([^{}]*))?\}/g, (_, name: string, otherwise?: string) => `attr(${name}), ${otherwise ?? ''}`)

/** A line of a style that can set a font, also by way of a custom property, or an attribute that a part is given. */
interface Declared { readonly property: string; readonly value: string }
interface Words { styles: string; said: string; readonly tags: Set<string>; readonly given: Declared[] }

function wordsOf(sources: Sources): Words {
  const words: Words = { styles: '', said: '', tags: new Set(), given: [] }
  // By a list, since a page can nest deeper than a function can call itself.
  const left = treesOf(sources).map((node): { readonly node: Tree.Node; readonly drawn: boolean } => ({ node, drawn: true }))
  for (let next = left.pop(); next; next = left.pop()) {
    const { node, drawn } = next
    if (node.nodeName === '#text' && 'value' in node && drawn) words.said += node.value
    if ('attrs' in node) {
      words.tags.add(node.tagName)
      for (const { name, value } of node.attrs) {
        if (name === 'style') words.styles += `;${asCss(uncommented(value))};\n`
        else if (SETS[name]) words.styles += `;${SETS[name]}:${asCss(uncommented(value))};\n`
        // A part can write out any attribute that it is given, and so can a style.
        else { words.said += value; if (node.tagName.includes('-')) words.given.push({ property: name, value }) }
      }
    }
    if (!('childNodes' in node)) continue
    if (node.nodeName === 'style') words.styles += `;${uncommented(node.childNodes.map(c => ('value' in c ? c.value : '')).join(''))};\n`
    for (const child of node.childNodes) left.push({ node: child, drawn: drawn && !UNDRAWN.has(node.nodeName) })
  }
  return words
}

const ESCAPED = /\\(?:([0-9a-f]{1,6})\s?|([^]))/gi, LAST_CODE = 0x10ffff
/** CSS writes `\2192` for a letter by its number, and `Gowun\ Dodum` for a space that stays. */
const unescaped = (text: string) => text.replace(ESCAPED, (_, digits: string | undefined, letter: string | undefined) => {
  if (digits === undefined) return letter ?? ''
  const code = parseInt(digits, 16)
  return code <= LAST_CODE ? String.fromCodePoint(code) : ''
})

function lettersIn({ styles, said, tags }: Words): Set<string> {
  const written = [...styles.matchAll(ASIDE)].map(m => unescaped(m[1] ?? m[2] ?? '')).join('')
  // A letter that is written in pieces is drawn whole. Styles can set any word in capitals.
  const numbered = tags.has('ol') || /\bcounters?\(/i.test(styles)
  const letters = (said + written + counterLetters(styles, numbered)).normalize('NFC')
  return new Set([...new Set(letters)].flatMap(l => [l, ...l.toUpperCase(), ...l.toLowerCase()]).filter(l => l > ' '))
}

const MOST_WORDS = [...families.keys()].reduce((most, name) => Math.max(most, name.split(' ').length), 0)
/** The families in a list of them, also after the weight and size of the short form. */
const familiesIn = (value: string): string[] => value.split(',').flatMap(piece => {
  const words = unescaped(/["']([^"']*)["']/.exec(piece)?.[1] ?? piece.replace(/[()]|!important/g, ' ')).trim().split(/\s+/).slice(-MOST_WORDS)
  const name = words.map((_, i) => words.slice(i).join(' ')).find(n => families.has(n.toLowerCase()))
  return name === undefined ? [] : [name]
})

const DECLARED = /(?<![\w\u0080-\uffff-])(font(?:-family|-weight|-variation-settings)?|--[\w\u0080-\uffff-]+)\s*:\s*([^;{}]*)/gi
function declaredIn({ styles, given }: Words): Declared[] {
  const own = [...styles.matchAll(DECLARED)].map(([, property, value]) => ({ property: property!.toLowerCase(), value: value! }))
  const asked = new Set(own.flatMap(({ value }) => [...value.matchAll(/\battr\(([\w-]+)/g)].map(m => m[1]!.toLowerCase())))
  return [...own, ...given.filter(g => asked.has(g.property))]
}

const REGULAR = 400, BOLD = 700, BLACK = 900
/** Every weight that a browser can be asked for; CSS Fonts 4, 2.2 and 2.2.1. */
function weightsIn({ styles, tags }: Words, declared: readonly Declared[], values: Values): number[] {
  const found = new Set([REGULAR, BOLD])
  const add = (n: number) => { if (n >= 100 && n <= 1000) found.add(n) }
  for (const { property, value } of declared) if (property !== 'font-family') for (const [n] of value.matchAll(/(?<![\w.#-])\d{3,4}(?![\w.%-])/g)) add(Number(n))
  for (const settled of values.values()) for (const value of [settled.light, settled.dark]) if (value?.kind === 'number' && value.unit === '') { add(value.narrow); add(value.wide) }
  // What is reckoned from another weight can come out as any.
  if (/\blighter\b/i.test(styles) || declared.some(d => d.property === 'font-weight' && /\b(calc|min|max|clamp)\(/i.test(d.value))) return [100, 200, 300, 400, 500, 600, 700, 800, 900]
  if ([...tags].some(t => HEAVIER.has(t)) || /\bbolder\b/i.test(styles)) found.add(BLACK)
  return [...found].sort((a, b) => a - b)
}

export function wantedBy(sources: Sources, values: Values): Wanted {
  const words = wordsOf(sources), declared = declaredIn(words), letters = lettersIn(words), weights = weightsIn(words, declared, values)
  const italic = /\b(italic|oblique)\b/i.test(words.styles) || [...words.tags].some(t => SLANTED.has(t))
  const stacks = [
    ...[...values.values()].flatMap(({ light, dark }) => [light, dark]).flatMap(v => (v?.kind === 'face' ? [v.families.filter(f => families.has(f.toLowerCase()))] : [])),
    ...declared.map(d => familiesIn(d.value)),
  ].filter(stack => stack.length)
  return { stacks: [...new Map(stacks.map(stack => [stack.join().toLowerCase(), stack])).values()], weights, italic, letters }
}
