// Words, and the fields that people fill in.
import { call, type Code, number } from '../code.ts'
import { type Field, type FieldKind, leadOf, type Node, type Run, type Taken, type Type, type Words } from '../screen.ts'
import type { Miss } from '../styles.ts'
import { type Given, type Links, made, nameFor, quoted, sp, worn } from './code.ts'
import { changeOf, isHeard, isTick, type Kept, sayingBy, type Says } from './component.ts'
import type { Remembered } from './remembered.ts'
import type { Ink, Theme } from './theme.ts'

/** Writes something once it is known what its modifier begins with. */
export type Draw = (links: Links, on: string) => Code
interface Names { readonly ink: Ink; readonly face: Theme['face']; /** A name that no other value of the screen has. */ readonly once: (wanted: string) => string; /** What keeps which one of a group is on. */ readonly chosen: ReadonlyMap<string, string>; /** What the component is given that they are in. */ readonly takes: readonly Taken[]; readonly remember: Remembered['remember'] }
/** What is in a field to begin with. */
interface Start { readonly called?: string | undefined; readonly text: string; readonly on: boolean; readonly among?: string | undefined; readonly ends?: Field['ends'] }

const LINED = { under: 'TextDecoration.Underline', through: 'TextDecoration.LineThrough' } as const
const ALIGNED = { start: undefined, center: 'TextAlign.Center', end: 'TextAlign.End' } as const
/** Letters that a line can end after, where nobody says otherwise. */
const ANYWHERE = /[\p{Script=Hangul}\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/u

export interface Writer { readonly says: Says; readonly words: (node: Words) => Draw; /** `box` is what is around what somebody writes. */ readonly field: (node: Field, box?: Links) => Draw; /** `keeps` is what the component around it has that under. */ readonly keptBy: (keeps: string | undefined, of: FieldKind, start: Start) => Kept }
export function wording({ ink, face, once, chosen, takes, remember }: Names, missAt: (node: Node) => Miss): Writer {
  const says = sayingBy(takes)
  /** What is not set by the font and the size of some words. */
  const letters = ({ ink: colour, tracking, lined, even, italic }: Type) => ({ ink: ink(colour), tracking: sp(tracking), lined: lined ? LINED[lined.is] : 'TextDecoration.None', even: String(even), italic: String(italic) })
  const PLAIN = { ink: '', tracking: sp(0), lined: 'TextDecoration.None', even: 'false', italic: 'false' }
  const apart = (own: Readonly<Record<string, string>>, around: Readonly<Record<string, string>>): string[] => Object.entries(own).flatMap(([name, value]) => (value === around[name] ? [] : [`${name} = ${value}`]))
  const faceOf = ({ type, also }: Run): string => face(type, also)

  /** Some of the words among others: what they have that those have not. */
  const appended = (run: Run, main: Run): string => {
    // How far something is raised is told by its own size.
    const { text, made, type, ground, raised } = run, around = { face: raised ? '' : faceOf(main), size: raised ? '' : sp(main.type.size), ...letters(main.type) }, more = [...apart({ face: faceOf(run), size: sp(type.size), ...letters(type) }, around), ...(ground === undefined ? [] : [`ground = ${ink(ground)}`]), ...(raised ? [`raised = ${sp(raised)}`] : [])]
    return `append(${[says(text, made), ...more].join(', ')})`
  }
  const words = (node: Words): Draw => {
    const { runs, align, straight, balanced, mostRows, byWord, rows, width } = node, main = runs.reduce((a, b) => (b.text.length > a.text.length ? b : a)), [first] = runs, isMade = runs.some(run => run.made !== undefined), all = runs.map(run => run.text).join('')
    if (runs.some(run => run.to !== undefined)) missAt(node)('a link among other words', 'It looks like one, and leads nowhere yet.')
    if (runs.some(run => run.ground !== undefined)) missAt(node)('a colour behind a few words', 'It is as high as the whole line.', 'approximated')
    if (runs.some(run => run.type.lined?.ink)) missAt(node)('a line in a colour of its own', 'It has the colour of its words.', 'approximated')
    const isPlain = runs.length === 1 && !first!.raised && first!.ground === undefined, text: Given = isPlain ? says(all, first!.made) : { head: 'buildAnnotatedString', held: runs.map(run => appended(run, main)) }
    const isShort = straight && rows === 1 && width.is === 'hug'
    return (links, on) => made('Words', [
      text, faceOf(main), sp(main.type.size), `line = ${sp(leadOf(runs))}`, ...apart(letters(main.type), PLAIN), !isShort && ALIGNED[align] && `align = ${ALIGNED[align]}`, mostRows !== undefined && `rows = ${mostRows}`, straight && mostRows === undefined && 'straight = true',
      balanced && 'balanced = true', !byWord && !straight && (isMade || ANYWHERE.test(all)) && 'byWord = false', worn(links, on),
    ])
  }

  const keptBy: Writer['keptBy'] = (keeps, of, { called = '', text, on, among, ends }) => {
    if (keeps !== undefined) return { before: [], now: keeps, ...(isHeard(of) ? { change: changeOf(keeps, takes) } : {}) }
    const all = among === undefined ? undefined : chosen.get(among)
    if (all !== undefined) return { before: [], now: `${all} == ${quoted(text)}`, change: `{ ${all} = ${quoted(text)} }` }
    const now = once(nameFor(called) ?? (isTick(of) ? 'isOn' : of === 'choice' ? 'chosen' : 'field'))
    if (isHeard(of)) return { before: remember([`var ${now} by rememberSaveable { mutableStateOf(${isTick(of) ? on : quoted(text)}) }`]), now, change: `{ ${now} = it }` }
    // All that somebody does goes into the saved state of the app, which Android makes its screen of again when the phone is turned. A password does not.
    return { before: remember([`val ${now} = ${of === 'range' ? call('rememberSliderState', [`${number(Number(text) || 0)}f`, ends && `trackRange = ${ends.map(end => `${number(end)}f`).join('..')}`]) : of === 'password' ? `remember { TextFieldState(${text ? quoted(text) : ''}) }` : `rememberTextFieldState(${text ? quoted(text) : ''})`}`]), now }
  }
  const field = (node: Field, box: Links = []): Draw => {
    const { kind, value, hint, hintInk, type, on: isOn, among, ends, accent, means, called, keeps, made: hinted } = node, other = (what: string, say: string) => missAt(node)(what, say, 'approximated')
    const label = means.label !== undefined ? says(means.label, means.made) : hint ? says(hint, hinted) : undefined, name = label !== undefined && `name = ${label}`, off = means.disabled && 'enabled = false', { before, now, change } = keptBy(keeps, kind, { called: means.label ?? called, text: value, on: isOn, among, ends })
    if (kind === 'check' || kind === 'one of') return (links, on) => [...before, ...made('Tick', [now, change, kind === 'one of' && 'round = true', name, accent && `tint = ${ink(accent)}`, off, worn(links, on)])]
    if (kind === 'range') {
      other('a slider', 'It is the one of Material.')
      return (links, on) => [...before, ...made('Slider', [now, `{ ${now}.value = it }`, off, accent && `colors = ${call('SliderDefaults.colors', [`thumbColor = ${ink(accent)}`, `activeTrackColor = ${ink(accent)}`])}`, worn(label === undefined ? links : [...links, `.semantics { contentDescription = ${label} }`], on)])]
    }
    if (kind === 'other') other('a field with a picker', 'It is a field to write in. A picker of the toolkit can take its place.')
    return (links, on) => [...before, ...made('Field', [now, face(type), sp(type.size), `line = ${sp(type.lead)}`, ...apart(letters(type), PLAIN), hint !== '' && `hint = ${says(hint, hinted)}`, hint !== '' && `hintInk = ${ink(hintInk)}`, kind === 'long text' && 'many = true', kind === 'password' && 'secret = true', off, name, worn(links, on), worn(box, 'Modifier', 'box')])]
  }
  return { says, words, field, keptBy }
}
