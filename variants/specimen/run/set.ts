// The words of a specimen, each size in its own letters, the largest first.
import { type Facts, saySpan, type Style } from './facts.ts'
import { classOf, esc, isTiny, labelOf, otherEnd, readingOf } from './kit.ts'
import { isHangul, linesAt, type Room, type Said, saidOf, sizeInWords } from './words.ts'

export interface Asked {
  readonly lang: string
  /** Words of the brief, when somebody hands them over: the title first. */
  readonly words: readonly string[]
}

export interface Line {
  readonly style: Style
  readonly words: string
  /** Its syllables may stand below each other, since the word has no room on a small screen. */
  readonly stacked: boolean
  /** Nothing but a letter has room in it. */
  readonly alone: boolean
}
export interface Composition {
  readonly said: Said
  readonly title: Style | undefined
  readonly lines: readonly Line[]
}

const usual: Style = { name: '', span: { kind: 'number', unit: 'px', narrow: 16, wide: 16 }, because: undefined, face: undefined, weight: undefined, lead: undefined, track: undefined, heavy: undefined }
const FEW_LINES = 3, SHORT = 4

/** What the foundation says about itself, or what somebody handed over. Its name, where it says nothing. */
export function compositionOf(facts: Facts, { lang, words }: Asked, room: Room): Composition {
  const { name, about } = facts.foundation, title = facts.styles.find(s => s.name === 'title.size') ?? facts.styles[0], size = (title ?? usual).span
  const [first, ...others] = words, said: Said = first !== undefined ? { title: first, rest: others.join(' ') || undefined } : about ? saidOf(about, size, room) : { title: name, rest: undefined }
  const reading = readingOf(facts), label = labelOf(facts), shown = facts.styles.filter(s => s === title || (s !== reading && s !== label))
  // What follows the title stands in the largest letters that leave it short.
  const second = said.rest === undefined ? undefined : shown.find(s => title && s.span.wide < title.span.wide && linesAt(said.rest!, s.span, room) <= FEW_LINES)
  const clause = (about ?? name).split(/[.:;,](?:\s+|$)/)[0]!.split(/\s+/)
  const lines = shown.map((style): Line => {
    const fits = (text: string | undefined, most: number) => text !== undefined && linesAt(text, style.span, room) <= most, set = (words: string): Line => ({ style, words, stacked: false, alone: false })
    if (style === title) {
      if (fits(said.title, FEW_LINES + 1)) return set(said.title)
      const last = said.title.split(/\s+/).at(-1)!
      if (isHangul(last) && last.length <= SHORT) return { style, words: last, stacked: true, alone: false }
    } else if (style === second) return set(said.rest!)
    // A reason, how large it is, or the end of what the foundation says of itself: the first that has room.
    const size = sizeInWords(style.span, lang.startsWith('ko') && !isTiny(style, true) ? lang : 'en'), found = [style.because, size, ...clause.map((_, i) => clause.slice(i).join(' ')).filter(tail => tail !== said.title)].find(text => fits(text, 2))
    return found === undefined ? { style, words: (style.because ?? said.title).match(/\p{L}/u)?.[0] ?? name[0]!, stacked: false, alone: true } : set(found)
  })
  return { said: second === undefined ? said : { title: said.title, rest: undefined }, title, lines }
}

const pieces = ({ words, stacked }: Line) => (stacked ? [...words].map(c => `<span class="piece">${esc(c)}</span>`).join('') : esc(words))
/** One line, with a letter of it at the other end of its size. */
export function lineOf(line: Line, title: Style | undefined, marked = true): string {
  const { style, words } = line, tag = style === title ? 'h1' : 'h2', tiny = isTiny(style, isHangul(words)) ? ` data-meant="tiny: ${style.name} decides this size"` : ''
  return `<${tag} class="${classOf(style)}"${tiny}>${pieces(line)}${marked ? otherEnd(style, words) : ''}</${tag}>`
}
export const nameTag = ({ name, span }: Style, label: string): string => `<p class="tag ${label}"><span class="n">${esc(name)}</span> <span>${saySpan(span)}</span></p>`

/** About how high the lines stand, in px, on the narrowest screen and on the widest. */
export function heightOf({ lines, said }: Composition, room: Room): Room {
  const LEAD = 1.25, BETWEEN = 34, at = (which: 'narrow' | 'wide') => lines.reduce((n, { style: { span }, words, stacked, alone }) => {
    const size = span[which], rows = alone ? 1 : stacked ? Math.ceil(words.length / Math.max(1, Math.floor(room[which] / size))) : linesAt(words, { ...span, narrow: size, wide: size }, { narrow: room[which], wide: room[which] })
    return n + size * LEAD * rows + BETWEEN
  }, said.rest ? 90 : 0)
  return { narrow: at('narrow'), wide: at('wide') }
}
