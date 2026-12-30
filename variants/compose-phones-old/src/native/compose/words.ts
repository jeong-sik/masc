// Words, and the fields that people fill in.
import type { Code } from '../code.ts'
import { number } from '../code.ts'
import { type Field, leadOf, type Node, type Run, type Type, type Words } from '../screen.ts'
import type { Miss } from '../styles.ts'
import { type Given, type Links, made, nameFor, quoted, sp, worn } from './code.ts'
import type { Ink } from './theme.ts'

/** Writes something once it is known what its modifier begins with. */
export type Draw = (links: Links, on: string) => Code
interface Names { readonly ink: Ink; readonly face: (type: Type) => string; /** A name that no other value of the screen has. */ readonly once: (wanted: string) => string }

const LINED = { under: 'TextDecoration.Underline', through: 'TextDecoration.LineThrough' } as const
const ALIGNED = { start: undefined, center: 'TextAlign.Center', end: 'TextAlign.End' } as const
/** Letters that a line can end after, where nobody says otherwise. */
const ANYWHERE = /[\p{Script=Hangul}\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/u

export interface Writer { readonly words: (node: Words) => Draw; readonly field: (node: Field) => Draw }
export function writing({ ink, face, once }: Names, missAt: (node: Node) => Miss): Writer {
  /** What is not set by the font and the size of some words. */
  const letters = ({ ink: colour, tracking, lined, even, italic }: Type) => ({ ink: ink(colour), tracking: sp(tracking), lined: lined ? LINED[lined.is] : 'TextDecoration.None', even: String(even), italic: String(italic) })
  const PLAIN = { ink: '', tracking: sp(0), lined: 'TextDecoration.None', even: 'false', italic: 'false' }
  const apart = (own: Readonly<Record<string, string>>, around: Readonly<Record<string, string>>): string[] => Object.entries(own).flatMap(([name, value]) => (value === around[name] ? [] : [`${name} = ${value}`]))
  const set = (type: Type): readonly string[] => [face(type), sp(type.size)]

  /** Some of the words among others: what they have that those have not. */
  const appended = ({ text, type, ground, raised }: Run, main: Type): string => {
    // How far something is raised is told by its own size.
    const around = { face: raised ? '' : face(main), size: raised ? '' : sp(main.size), ...letters(main) }, more = [...apart({ face: face(type), size: sp(type.size), ...letters(type) }, around), ...(ground === undefined ? [] : [`ground = ${ink(ground)}`]), ...(raised ? [`raised = ${sp(raised)}`] : [])]
    return `append(${[quoted(text), ...more].join(', ')})`
  }
  const words = (node: Words): Draw => {
    const { runs, align, straight, balanced, mostRows, byWord, rows, width } = node, main = runs.reduce((a, b) => (b.text.length > a.text.length ? b : a)).type, all = runs.map(run => run.text).join('')
    if (runs.some(run => run.to !== undefined)) missAt(node)('a link among other words', 'It looks like one, and leads nowhere yet.')
    if (runs.some(run => run.type.lined?.ink)) missAt(node)('a line in a colour of its own', 'It has the colour of its words.', 'approximated')
    const isPlain = runs.length === 1 && !runs[0]!.raised && runs[0]!.ground === undefined, text: Given = isPlain ? quoted(all) : { head: 'buildAnnotatedString', held: runs.map(run => appended(run, main)) }
    const isShort = straight && rows === 1 && width.is === 'hug'
    return (links, on) => made('Words', [
      text, ...set(main), `line = ${sp(leadOf(runs))}`, ...apart(letters(main), PLAIN), !isShort && ALIGNED[align] && `align = ${ALIGNED[align]}`, mostRows !== undefined && `rows = ${mostRows}`, straight && mostRows === undefined && 'straight = true',
      balanced && 'balanced = true', !byWord && !straight && ANYWHERE.test(all) && 'byWord = false', worn(links, on),
    ])
  }

  const field = (node: Field): Draw => {
    const { kind, value, hint, hintInk, type, on: isOn, ends, means, called } = node, change = (what: string, say: string) => missAt(node)(what, say, 'approximated'), says = means.label ?? (hint || undefined), name = says !== undefined && `name = ${quoted(says)}`
    const own = once(nameFor(means.label ?? called ?? '') ?? (kind === 'check' || kind === 'one of' ? 'isOn' : 'field'))
    if (kind === 'check' || kind === 'one of') return (links, on) => [`var ${own} by remember { mutableStateOf(${isOn}) }`, ...made('Tick', [own, `{ ${own} = it }`, kind === 'one of' && 'round = true', name, worn(links, on)])]
    if (kind === 'range') {
      change('a slider', 'It is the one of Material.')
      return (links, on) => [`var ${own} by remember { mutableFloatStateOf(${number(Number(value) || 0)}f) }`, ...made('Slider', [own, `{ ${own} = it }`, worn(says === undefined ? links : [...links, `.semantics { contentDescription = ${quoted(says)} }`], on), ends && `valueRange = ${ends.map(end => `${number(end)}f`).join('..')}`])]
    }
    if (kind === 'choice' || kind === 'other') change('a field with a list or a picker', 'It is a field to write in. A menu or a date picker can take its place.')
    return (links, on) => [`val ${own} = rememberTextFieldState(${value ? quoted(value) : ''})`, ...made('Field', [own, ...set(type), `line = ${sp(type.lead)}`, ...apart(letters(type), PLAIN), hint !== '' && `hint = ${quoted(hint)}`, hint !== '' && `hintInk = ${ink(hintInk)}`, kind === 'long text' && 'many = true', name, worn(links, on)])]
  }
  return { words, field }
}
