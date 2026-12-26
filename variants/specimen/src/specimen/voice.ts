// What is said of a colour is written on it, or in it, in the style that is
// decided for words; and it is said once.
import { type Facts, type Paint, reads, type Reason, type Said } from './facts.ts'
import { type Block, distance, label, paintedIn, pile, written, writtenIn } from './kit.ts'
import { isLarge, type Style } from './styles.ts'
import { holds, linesIn, type Rooms, type Screens } from './words.ts'

const MOST_LINES = { phone: 5, desk: 3 }
/** The largest style of a sentence in which these words stay a sentence, and with it whether they can have the colour that they are about. */
export function styleFor(facts: Facts, words: string, ink: Paint | undefined, on: Paint | undefined, rooms: Rooms): { readonly style: Style; readonly isInked: boolean } {
  const { all, reading, loud } = facts.styles
  const isShort = (s: Style) => rooms.every(room => holds(words, s, room)) && linesIn(words, s, rooms[0]) <= MOST_LINES.phone && linesIn(words, s, rooms[2]) <= MOST_LINES.desk
  const own = ink && [loud, reading, ...all.filter(isLarge).toReversed()].find(s => (s === reading || isShort(s)) && reads(facts, ink, on, s))
  return { style: own ?? (isShort(loud) ? loud : reading), isInked: own !== undefined }
}

/** A reason in its style. `ink` is undefined where it is the ground itself that is spoken of. */
export function voiced(facts: Facts, { words }: Reason, ink: Paint | undefined, on: Paint | undefined, rooms: Rooms): Block {
  const { style, isInked } = styleFor(facts, words, ink, on, rooms)
  return written(style, words, rooms, { also: ink && isInked ? writtenIn(ink) : undefined })
}

export interface Voice {
  /** Everything whose reason was said. */
  readonly told: ReadonlySet<string>
  /** All that is said of a colour, on another one or on itself. */
  readonly say: (said: Said, on: Paint | undefined, rooms: Rooms) => Block | undefined
  readonly name: (paint: Paint, on: Paint | undefined) => string
}
export function voiceOf(facts: Facts, screens: Screens): Voice {
  const told = new Set<string>(), tight = distance(facts, 'gap.tight')
  return {
    told,
    say: ({ of, reasons }, on, rooms) => {
      for (const reason of reasons) told.add(reason.of)
      return pile(reasons.map(reason => voiced(facts, reason, of === on ? undefined : of, on, rooms)), tight, screens)
    },
    name: (paint, on) => label(paint.name, paint !== on && reads(facts, paint, on, facts.styles.reading) ? writtenIn(paint) : undefined),
  }
}

/** The classes of something that is painted as on the other side of the day, where there is one. */
export const byNight = ({ night }: Facts, on: Paint | undefined): string => (night && on ? `other ${paintedIn(on)}` : '')
