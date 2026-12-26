// The words at the head of a sheet: the title and what follows it, a line in
// each other size, and what else was said, as a text to read.
import type { Facts } from './facts.ts'
import { type Block, distance, esc, label, lineOf, nameHtml, pile, v } from './kit.ts'
import type { Composition } from './set.ts'
import { added, lengthAt, type Rooms, type Screens, tallOf } from './words.ts'

export interface Opening {
  /** The title and what follows it. */
  readonly head: Block | undefined
  readonly sizes: Block | undefined
  readonly text: Block | undefined
}

/** The text is as wide as its measure. */
export function openingOf(facts: Facts, { title, after, lines, text }: Composition, rooms: Rooms, measure: Rooms, screens: Screens): Opening {
  const gap = distance(facts, 'gap'), first = title && lineOf(title, rooms, 'h1'), { reading } = facts.styles
  const sizes = lines.map((line): Block => {
    const { html, tall } = lineOf(line, rooms)
    return { html: `<div class="said">${html}${line.of === undefined ? '' : label(line.of)}</div>`, tall: line.of === undefined ? tall : added(tall, tallOf(line.of, reading, rooms)) }
  })
  return {
    head: pile([first, after && lineOf(after, rooms)], gap, screens), sizes: pile(sizes, gap, screens),
    text: text.length ? {
      html: `<p class="text">${text.map(({ words, of }) => `${esc(words)} <span class="n">${nameHtml(of)}</span>`).join('\n')}</p>`,
      tall: tallOf(text.map(({ words, of }) => `${words} ${of}`).join(' '), reading, measure),
    } : undefined,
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
