// Words, and the fields that people fill in.
import type { Choices } from '../choices.ts'
import { type Field, type FieldKind, leadOf, type Node, type Run, type Type, type Words } from '../screen.ts'
import { type Choice, chosenIn } from '../seen.ts'
import type { Miss } from '../styles.ts'
import { type Dart, listed, live, type Made, made, nameFor, px, quoted } from './code.ts'
import { isShown, type Kept, nameIn, type Now, type Says, type Takes } from './component.ts'
import { isTick } from './room.ts'
import type { Ink, Theme } from './theme.ts'

const LINED = { under: 'TextDecoration.underline', through: 'TextDecoration.lineThrough' } as const
const ALIGNED = { start: undefined, center: 'TextAlign.center', end: 'TextAlign.end' } as const
/** Letters that a line can end after, where nobody says otherwise. */
const ANYWHERE = /[\p{Script=Hangul}\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/u

interface Names {
  readonly ink: Ink
  readonly face: Theme['face']
  readonly says: Says
  /** What the component is given that they are in. */
  readonly own: Takes
  readonly choices: Choices
  /** A name that nothing else has that the screen keeps. */
  readonly once: (wanted: string) => string
  readonly keep: (kept: Kept) => void
}
/** What is in a field to begin with. */
interface Start { readonly called?: string | undefined; readonly text: string; readonly on: boolean; readonly among?: string | undefined; readonly ends?: Field['ends'] }
export interface Writer {
  /** `isHeading` is how a reader of the screen hears of them. */
  readonly words: (node: Words, isHeading: boolean) => Made
  /** `padding` is what it keeps free inside, where a tap is one on the field. */
  readonly field: (node: Field, padding: Dart | undefined) => Made
  /** The words that a list shows, and what opens it around all that it wears. */
  readonly choice: (node: Choice) => { readonly shown: Words; readonly around: (child: Dart) => Dart }
  /** `keeps` is what the component around it has that under. */
  readonly keptBy: (keeps: string | undefined, of: FieldKind, start: Start) => Now
}

/** What is not set by the font and the size of some words. `same` is equal for what looks the same. */
interface Letter { readonly name: string; readonly same: string; readonly value: () => Dart }
const FROM = 0, TO = 100

export function wording({ ink, face, says, own, choices, once, keep }: Names, missAt: (node: Node) => Miss): Writer {
  const letters = ({ ink: colour, tracking, lined, even, italic }: Type): readonly Letter[] => [
    { name: 'ink', same: colour, value: () => ink(colour) },
    { name: 'tracking', same: px(tracking), value: () => px(tracking) },
    { name: 'lined', same: lined?.is ?? '', value: () => (lined ? LINED[lined.is] : 'TextDecoration.none') },
    // A line has the colour of its words unless somebody says another.
    { name: 'linedInk', same: lined?.ink ?? '', value: () => ink(lined?.ink ?? colour) },
    { name: 'even', same: String(even), value: () => String(even) },
    { name: 'italic', same: String(italic), value: () => String(italic) },
  ]
  const PLAIN: Readonly<Record<string, string>> = { tracking: px(0), lined: '', linedInk: '', even: 'false', italic: 'false' }
  const apart = (type: Type, around: Readonly<Record<string, string>>): Record<string, Dart> => Object.fromEntries(letters(type).flatMap(({ name, same, value }) => (same === around[name] ? [] : [[name, value()]])))

  /** Some of the words among others: what they have that those have not. A link stays one where nobody gives a component what it does. */
  const runOf = ({ text, made: its, type, also, ground, raised, to, does }: Run, main: Run): Dart => {
    const around = Object.fromEntries(letters(main.type).map(({ name, same }) => [name, same])), font = face(type, also)
    return made('Run', { face: font !== face(main.type, main.also) && font, size: type.size !== main.type.size && px(type.size), ...apart(type, around), ground: ground !== undefined && ink(ground), raised: raised !== undefined && raised !== 0 && px(raised), onTap: to !== undefined && live(`${does === undefined ? '' : `${nameIn(own, does)} ?? `}() {}`) }, [says(text, its)])
  }
  const words: Writer['words'] = (node, isHeading) => {
    const { runs, align, straight, balanced, mostRows, byWord, rows, width } = node, main = runs.reduce((a, b) => (b.text.length > a.text.length ? b : a)), [first] = runs, all = runs.map(run => run.text).join('')
    if (runs.some(run => run.ground !== undefined)) missAt(node)('a colour behind a few words', 'It is as high as the whole line.', 'approximated')
    const isPlain = runs.length === 1 && !first!.raised && first!.ground === undefined && first!.to === undefined, isShort = straight && rows === 1 && width.is === 'hug', isGiven = runs.some(run => run.made !== undefined)
    return made(isPlain ? 'Words' : 'Words.of', {
      size: px(main.type.size), line: px(leadOf(runs)), ...apart(main.type, PLAIN), align: !isShort && ALIGNED[align], rows: mostRows !== undefined && String(mostRows), straight: straight && mostRows === undefined && 'true',
      balanced: balanced && 'true', byWord: !byWord && !straight && (isGiven || ANYWHERE.test(all)) && 'false', heading: isHeading && 'true',
    }, [isPlain ? says(all, first!.made) : listed(runs.map(run => runOf(run, main))), face(main.type, main.also)])
  }

  /** What keeps which one of a group is on. */
  const chosen = new Map<string, string>()
  const keptBy: Writer['keptBy'] = (keeps, of, { called = '', text, on, among, ends: [from, to] = [FROM, TO] }) => {
    const known = keeps === undefined ? undefined : own.callings.get(keeps)
    if (known && keeps !== undefined) return { now: live(known.its), ...(known.change === undefined ? {} : { change: live(known.change) }), name: keeps }
    if (among !== undefined) {
      const before = chosen.get(among), name = before ?? `_${once(nameFor(among) ?? 'choice')}`
      if (before === undefined) keep({ line: `String ${name} = ${quoted(choices.first(among))};` })
      chosen.set(among, name)
      return { now: live(`${name} == ${quoted(text)}`), change: live(`(_) => setState(() => ${name} = ${quoted(text)})`), name }
    }
    const isNumber = of === 'range', name = `_${once(nameFor(called) ?? (isTick(of) ? 'isOn' : isNumber ? 'value' : of === 'choice' ? 'chosen' : 'field'))}`
    if (!isShown(of)) { keep({ line: `final ${name} = TextEditingController(${text ? `text: ${quoted(text)}` : ''});`, letsGo: `${name}.dispose();` }); return { now: live(name), name } }
    keep({ line: isNumber ? `double ${name} = ${px(Math.min(Math.max(Number(text) || 0, from), to))};` : of === 'choice' ? `String ${name} = ${quoted(text)};` : `bool ${name} = ${on};` })
    return { now: live(name), change: live(`(value) => setState(() => ${name} = value)`), name }
  }
  const choice: Writer['choice'] = list => {
    const { keeps, kind, value: text, on, means, called, offers = [] } = list, { now, change, name } = keptBy(keeps, kind, { called: means.label ?? called, text, on })
    return {
      shown: chosenIn(list, name),
      around: child => made('Choice', { chosen: now, offers: listed(offers.map(one => says(one.text, one.made))), onChanged: change, isEnabled: means.disabled && 'false', label: means.label !== undefined && says(means.label, means.made), child }),
    }
  }
  const field: Writer['field'] = (node, padding) => {
    const { kind, value, hint, hintInk, type, on, among, ends, accent, means, called, keeps, made: hinted } = node, other = (what: string, say: string) => missAt(node)(what, say, 'approximated')
    const label = means.label !== undefined ? says(means.label, means.made) : hint !== '' && says(hint, hinted), { now, change } = keptBy(keeps, kind, { called: means.label ?? called, text: value, on, among, ends }), tint = accent && ink(accent), isEnabled = means.disabled && 'false'
    if (isTick(kind)) return made('Tick', { isOn: now, onChanged: change, isRound: kind === 'one of' && 'true', isEnabled, tint, label })
    if (kind === 'range') { other('a slider', 'It is the one of Material.'); return made('Slide', { value: now, onChanged: change, from: ends && ends[0] !== FROM && px(ends[0]), to: ends && ends[1] !== TO && px(ends[1]), isEnabled, tint, label }) }
    if (kind === 'other') other('a field with a picker', 'It is a field to write in. A picker of the toolkit can take its place.')
    return made('Field', { size: px(type.size), line: px(type.lead), ...apart(type, PLAIN), hint: hint !== '' && says(hint, hinted), hintInk: hint !== '' && ink(hintInk), isLong: kind === 'long text' && 'true', isSecret: kind === 'password' && 'true', isEnabled, label: means.label !== undefined && label, padding }, [now, face(type)])
  }
  return { words, field, choice, keptBy }
}
