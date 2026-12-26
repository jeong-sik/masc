// What stands at the head of a sheet, by day and once more by night: there the
// first words come again, and with them the text, which is read nowhere else.
import type { Facts } from './facts.ts'
import { type Block, distance, pile } from './kit.ts'
import { measured, openingOf } from './opening.ts'
import { type Asked, compositionOf, toldIn } from './set.ts'
import type { Style } from './styles.ts'
import type { Rooms, Screens } from './words.ts'

export interface Head {
  readonly day: Block | undefined
  readonly night: Block | undefined
  /** Everything whose reason is told, here or before. */
  readonly told: ReadonlySet<string>
  /** The styles that its words wear. */
  readonly styles: readonly Style[]
}
/** What a design puts between the title and the other sizes. */
export interface Between { readonly day?: Block | undefined; readonly night?: Block | undefined }

/** `night` is the room of the words by night, where there are any. `told` is told elsewhere. */
export function headOf(facts: Facts, asked: Asked, screens: Screens, day: Rooms, night: Rooms | undefined, told: ReadonlySet<string>, between: Between = {}): Head {
  const section = distance(facts, 'gap.section'), text = measured(facts, night ?? day), words = compositionOf(facts, asked, day, text, told), { title, after, lines } = words
  const { head, sizes, text: reading } = openingOf(facts, words, day, text, screens), again = night && openingOf(facts, { title: undefined, after: title ?? after, lines: [], text: [] }, night, night, screens).head
  return {
    day: pile([head, between.day, pile([sizes, night ? undefined : reading], distance(facts, 'gap.wide'), screens)], section, screens),
    night: night && pile([again, between.night, reading], section, screens),
    told: new Set([...told, ...toldIn(words)]), styles: [title, after, ...lines].flatMap(l => l?.style ?? []),
  }
}
