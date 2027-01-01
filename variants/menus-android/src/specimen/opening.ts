// The words at the head of a sheet: the title and what follows it, a line in
// each other size, and what else was said, as a text to read.
import type { Facts } from './facts.ts'
import { type Block, distance, esc, label, lineOf, nameHtml, pile, v, written } from './kit.ts'
import { type Composition, type Line, plainText } from './set.ts'
import { added, holds, lengthAt, NONE, type Rooms, type Screens, tallOf } from './words.ts'

export interface Opening {
  /** The title and what follows it. */
  readonly head: Block | undefined
  readonly sizes: Block | undefined
  readonly text: Block | undefined
}

/** Sizes that say nothing but their names stand beside each other, as on the scale of a type founder. */
function inRows(lines: readonly Line[]): [Line, ...Line[]][] {
  const rows: [Line, ...Line[]][] = []
  for (const line of lines) {
    const last = rows.at(-1)
    if (last && line.of === undefined && last[0].of === undefined) last.push(line); else rows.push([line])
  }
  return rows
}

/** The text is as wide as its measure. */
export function openingOf(facts: Facts, { title, after, lines, text }: Composition, rooms: Rooms, measure: Rooms, screens: Screens): Opening {
  const gap = distance(facts, 'gap'), first = title && lineOf(title, rooms, 'h1'), { reading } = facts.styles
  const sizes = inRows(lines).map((row): Block => {
    const [{ style, of }] = row
    // More than between two words of the largest one, or they would read as one line.
    const apart = row.length > 1 ? ` style="column-gap: ${style.size}"` : ''
    return {
      html: `<div class="said"${apart}>${row.map(line => lineOf(line, rooms).html).join('')}${of === undefined ? '' : label(of)}</div>`,
      tall: added(tallOf(row.map(line => line.words).join(' '), style, rooms), of === undefined ? NONE : tallOf(of, reading, rooms)),
    }
  })
  /** The last line of a text is not a piece of a name, unless there is no room for all of it. */
  const whole = (name: string) => `<span class="n">${measure.every(room => holds(name, reading, room)) ? esc(name) : nameHtml(name)}</span>`
  return {
    head: pile([first, after && lineOf(after, rooms)], gap, screens), sizes: pile(sizes, gap, screens),
    text: text.length ? written(reading, plainText(text), measure, { also: 'text', html: text.map(({ words, of }) => [esc(words), ...of.map(whole)].join(' ')).join('\n') }) : undefined,
  }
}

/** How wide a text is, as CSS. */
const measureOf = ({ decided: { values } }: Facts) => (values.get('measure')?.light.kind === 'number' ? v('measure') : '30em')
export const openingStyle = (facts: Facts): string => `.text { max-inline-size: ${measureOf(facts)} } .text .n { margin-inline-end: 1em }`

const MEASURE = 30
/** The same rooms, but no wider than a text is. */
export function measured({ decided: { values }, styles: { reading } }: Facts, [phone, turn, desk]: Rooms): Rooms {
  const own = values.get('measure')?.light, ems = own?.kind === 'number' ? own : undefined
  const at = ({ screen, wide }: Rooms[number]) => {
    const size = lengthAt(reading.span, screen), by = ems === undefined ? MEASURE * size : ems.unit === 'px' ? ems.narrow : ems.wide * size
    return { screen, wide: Math.min(wide, by) }
  }
  return [at(phone), at(turn), at(desk)]
}
