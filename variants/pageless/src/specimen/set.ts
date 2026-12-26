// Which words a sheet sets, and in which size. They are those of the
// foundation: what it says of itself, and the reasons of its decisions. A size
// that no reason fits says its own name, as founders set the name of a size in
// that size.
import { allReasons, type Facts, type Reason } from './facts.ts'
import { isEverLarge, type Style } from './styles.ts'
import { HANGUL, holds, isLong, linesIn, type Rooms, tallIn } from './words.ts'

export interface Asked {
  readonly lang: string
  /** Words of the brief, when somebody hands them over: the title first, then what follows it. */
  readonly words: readonly string[]
}

export interface Line {
  readonly style: Style
  readonly words: string
  /** What the words are the reason for, where they are one. */
  readonly of: string | undefined
  /** Its syllables may stand below each other, since a small screen has no room for the word. */
  readonly stacked: boolean
}
export interface Composition {
  readonly title: Line | undefined
  readonly after: Line | undefined
  /** One for each other size, and one for each face that has a reason. */
  readonly lines: readonly Line[]
  /** What is left, as far as it makes a text. */
  readonly text: readonly Reason[]
}

const line = (style: Style, words: string, of?: string, stacked = false): Line => ({ style, words, of, stacked })

// Half the screen of a phone, and lines that are still read as one.
const MOST_TITLE = 420, MOST_AFTER = 340, FEW = 3, FEWER = 2
const hasRoom = (words: string, style: Style, rooms: Rooms, tall: number, lines: number) =>
  rooms.every(room => holds(words, style, room)) && tallIn(words, style, rooms[0]) <= tall && linesIn(words, style, rooms[2]) <= lines

const plain = (name: string) => name.replaceAll(/[.-]/g, ' ')
const SYLLABLES = 4
/** The first that has room: what was handed over or the first clause that the foundation says of itself, its name, a short last word with its syllables below each other, a letter. */
function titled(title: Style, rooms: Rooms, { name, about }: Facts['decided']['read'], given: readonly string[]): { readonly line: Line; readonly rest: string | undefined } {
  const [, clause = about, others] = /^(.+?)[.:;,]\s+(.+)$/.exec(about ?? '') ?? [], [first = clause ?? plain(name), ...rest] = given
  const whole = given.length ? given.join(' ') : about, after = given.length ? rest.join(' ') || undefined : others
  const fits = (words: string) => hasRoom(words, title, rooms, MOST_TITLE, FEW)
  if (fits(first)) return { line: line(title, first), rest: after }
  if (fits(plain(name))) return { line: line(title, plain(name)), rest: whole }
  const last = /[\p{L}\p{N}]+$/u.exec(first)?.[0] ?? ''
  if (HANGUL.test(last) && last.length <= SYLLABLES && rooms.every(room => holds(last.slice(0, 1), title, room))) return { line: line(title, last, undefined, true), rest: whole }
  return { line: line(title, /\p{L}/u.exec(first)?.[0] ?? first.slice(0, 1)), rest: whole }
}

/** The name of a size without what belongs to the notation, and how large it is where that is the same on every screen. */
function sizeSays({ name, span }: Style): readonly string[] {
  const own = plain(name.replace(/\.size$/, '').split('.').at(-1) ?? name)
  return [...(span.narrow === span.wide ? [`${own} ${span.wide}`] : []), own, own.slice(0, 1)]
}

const MOST_TEXT_LINES = 7
/** `told` stands elsewhere already. The text is as wide as `measure`. */
export function compositionOf(facts: Facts, { words }: Asked, rooms: Rooms, measure: Rooms, told: ReadonlySet<string>): Composition {
  const { decided: { read, values }, styles: { all, title, reading, loud } } = facts, left = allReasons(facts).filter(r => !told.has(r.of)), taken = new Set<Reason>()
  const fits = ({ words }: Reason, style: Style) => hasRoom(words, style, rooms, MOST_AFTER, FEWER), isFree = (s: Style) => !left.some(r => r.of === s.name)
  // Where no size is a title, what was handed over or said of the foundation is a sentence.
  const opening = title && titled(title, rooms, read, words), rest = opening ? opening.rest : words.join(' ') || read.about

  const between = title ? all.filter(s => s.span.wide < title.span.wide && s.span.wide > reading.span.wide) : []
  const after = rest === undefined ? undefined : line([...between.filter(isFree), ...between].find(s => hasRoom(rest, s, rooms, MOST_AFTER, FEW)) ?? (title ? reading : loud), rest)

  const sayOwn = (style: Style) => line(style, sizeSays(style).find(says => rooms.every(room => holds(says, style, room))) ?? '')
  // The least size is there because of what is promised about it.
  const smallest = read.promises.find(p => p.measure === 'smallest')?.text, others = all.filter(s => s !== title && s !== after?.style && s !== reading)
  const lines = others.map(style => {
    const open = left.filter(r => !taken.has(r) && fits(r, style)), reason = open.find(r => r.of === style.name || (r.of === smallest && style === all.at(-1))) ?? (isFree(style) ? open[0] : undefined)
    if (!reason) return sayOwn(style)
    taken.add(reason)
    return line(style, reason.words, reason.of)
  })
  // The reason for a face is set in it.
  const faces = left.flatMap(reason => {
    const stem = reason.of.replace(/\.face$/, ''), weight = values.has(`${stem}.weight`) ? `${stem}.weight` : loud.weight, style: Style = { ...loud, name: `in.${reason.of}`, face: reason.of, weight }
    if (taken.has(reason) || values.get(reason.of)?.light.kind !== 'face' || !fits(reason, style)) return []
    taken.add(reason)
    return [line(style, reason.words, reason.of)]
  })

  const text: Reason[] = []
  for (const reason of left.filter(r => !taken.has(r))) {
    const said = [...text, reason].map(r => `${r.words} ${r.of}`).join(' ')
    if (linesIn(said, reading, measure[2]) > MOST_TEXT_LINES || (isEverLarge(reading) && isLong(said, reading, measure))) break
    text.push(reason)
  }
  // Where nothing is set in the size of the text, it says its own name among the others.
  const quiet = all.includes(reading) && !text.length && after?.style !== reading && title !== reading ? [sayOwn(reading)] : []
  return { title: opening?.line, after, lines: [...[...lines, ...quiet].toSorted((a, b) => b.style.span.wide - a.style.span.wide), ...faces].filter(l => l.words), text }
}

/** Everything whose reason is said in these words. */
export const toldIn = ({ lines, text }: Composition): string[] => [...lines.flatMap(l => l.of ?? []), ...text.map(r => r.of)]
