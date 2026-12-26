// Two or three foundations on one sheet, each in its own decisions. The same
// name stands in the same row, so that one look goes from one to the other.
import { toCss } from '../css.ts'
import { ground as reset, pageStyle } from '../ground.ts'
import { colophon } from './colophon.ts'
import { drawingsOf } from './drawings.ts'
import { type Facts, type Paint, type Said, saidOf, saidOn } from './facts.ts'
import { type Block, distance, edgeOf, label, PAD, paintedIn, pile, WIDE } from './kit.ts'
import { measured, openingOf } from './opening.ts'
import { type Asked, compositionOf, toldIn } from './set.ts'
import { rulesFor, sheetOf } from './sheet.ts'
import { evenly, heights, isSmall, partOf, rowsOf, type Track } from './tracks.ts'
import { type Voice, voiceOf } from './voice.ts'
import { added, holds, lineOn, linesIn, NONE, type Rooms, roomsOf, type Screens, screensOf, type Tall } from './words.ts'

/** Of the colours that are too small for words, the one that takes most is so wide. */
const WIDEST = 0.62
const THIN = 44, THICK = 160
/** A reason that takes more lines beside the other world is told at the end. */
const MOST_LINES = 6

interface World {
  readonly facts: Facts
  readonly screens: Screens
  readonly voice: Voice
  /** The room of a block, which has the whole of a telephone, and of a cell, which has its part of every screen. */
  readonly block: Rooms
  readonly cell: Rooms
  readonly small: readonly Paint[]
}
function worldOf(facts: Facts, of: number): World {
  const screens = screensOf(facts.screen), edges = edgeOf(facts).on(screens)
  return {
    facts, screens, voice: voiceOf(facts, screens), small: facts.areas.filter(isSmall),
    block: roomsOf(screens, ({ width }, i) => (i ? width / of : width) - 2 * edges[i]), cell: roomsOf(screens, ({ width }, i) => width / of - 2 * (i ? edges[i] : PAD)),
  }
}

/** Colours that have a name in common stand in one row, and the others beside each other as they come. */
function rowsIn(worlds: readonly World[]): (readonly (Paint | undefined)[])[] {
  const all = worlds.map(({ facts: { areas }, small }) => areas.filter(p => !small.includes(p))), names = [...new Set(all.flat().map(p => p.name))]
  const shared = names.filter(name => all.filter(some => some.some(p => p.name === name)).length > 1), left = all.map(some => some.filter(p => !shared.includes(p.name)))
  return [...shared.map(name => all.map(some => some.find(p => p.name === name))), ...Array.from({ length: Math.max(0, ...left.map(some => some.length)) }, (_, i) => left.map(some => some[i]))]
}

/** A part of the sheet in which every world has its own: a cell, or a block, which on a telephone lie below each other. */
interface Layer { readonly html: string; readonly phone: readonly Track[]; readonly desk: Track }
const tallest = (all: readonly Tall[]): Tall => { const at = (i: 0 | 1 | 2) => Math.max(0, ...all.map(tall => tall[i])); return [at(0), at(1), at(2)] }

export function worldsOf(some: readonly Facts[], asked: Asked): string {
  const worlds = some.map(facts => worldOf(facts, some.length)), inWorld = (i: number, html: string, kind = '') => `<div class="w${i}${kind}">${html}</div>`
  const blocksOf = (blockIn: (world: World, i: number) => Block | undefined): Layer => {
    const all = worlds.map((world, i) => {
      const block = blockIn(world, i), around = distance(world.facts, 'gap.section').on(world.screens)
      return { html: inWorld(i, block ? `<div class="own">${block.html}</div>` : '', ' block'), tall: block ? added(block.tall, around, around) : NONE }
    })
    const [, turn, desk] = tallest(all.map(b => b.tall))
    return { html: all.map(b => b.html).join('\n'), phone: all.map(b => ({ need: b.tall[0] })), desk: { need: Math.max(turn, desk) } }
  }

  /** What is said on a colour of a world, and the names at its foot. */
  function cellOf({ facts, screens, voice, cell }: World, on: Paint | undefined, said: readonly Said[]): Block {
    const { reading } = facts.styles, gap = distance(facts, 'gap').on(screens), isShort = (words: string) => cell.every(room => holds(words, reading, room)) && linesIn(words, reading, cell[0]) <= MOST_LINES
    const words = pile(said.map(({ of, reasons }) => voice.say({ of, reasons: reasons.filter(r => isShort(r.words)) }, on, cell)), distance(facts, 'gap.tight'), screens)
    return { html: `${words?.html ?? '<div></div>'}<div>${said.map(s => voice.name(s.of, on)).join('')}</div>`, tall: added(words?.tall ?? NONE, ...said.map(() => lineOn(reading, screens)), gap, gap, gap) }
  }
  /** `painted` is the colour of the cell. Without one it shows the ground of its world. */
  const cellsOf = (cellIn: (world: World, i: number) => { readonly painted: Paint | undefined; readonly block: Block } | undefined, least: number): Layer => {
    const cells = worlds.map(cellIn), [phone, turn, desk] = tallest(cells.map(c => c?.block.tall ?? NONE))
    return {
      html: cells.map((cell, i) => inWorld(i, cell ? `<div class="cell${cell.painted ? ` ${paintedIn(cell.painted)}` : ''}">${cell.block.html}</div>` : '')).join('\n'),
      phone: [{ need: Math.max(phone, least) }], desk: { need: Math.max(turn, desk, least) },
    }
  }
  const saidIn = ({ facts, small }: World, on: Paint) => saidOn(facts, on).filter(s => !small.includes(s.of))
  const painted = (paintIn: (world: World, i: number) => Paint | undefined, least: number) => cellsOf((world, i) => { const paint = paintIn(world, i); return paint && { painted: paint, block: cellOf(world, paint, saidIn(world, paint)) } }, least)

  const grounds = worlds.some(w => w.facts.ground) ? [painted(w => w.facts.ground, 0)] : []
  /** What is said of a colour that takes little, and below it the colour, as wide as its share asks for. */
  const lit = Array.from({ length: Math.max(0, ...worlds.map(w => w.small.length)) }, (_, k) => k).flatMap((k): Layer[] => {
    const most = Math.max(...worlds.flatMap(w => { const paint = w.small[k]; return (paint && partOf(paint)) ?? [] })), share: Track = { need: 0, share: most / WIDEST }
    const blocks = worlds.map(({ small }, i) => { const paint = small[k], part = paint && partOf(paint); return inWorld(i, paint && part ? `<div class="${paintedIn(paint)}" style="width: ${Math.round((part / most) * WIDEST * 1000) / 10}%"></div>` : '') })
    return [cellsOf(world => { const paint = world.small[k]; return paint && { painted: undefined, block: cellOf(world, world.facts.ground, [saidOf(world.facts, paint)]) } }, 0), { html: blocks.join('\n'), phone: [share], desk: share }]
  })
  const rows = rowsIn(worlds), least = evenly(rows.length, THIN, THICK), colours = rows.map(row => painted((_, i) => row[i], least))

  // The words come after the colours have taken their reasons.
  const parts = worlds.map(({ facts, screens, voice, block }) => {
    const { read } = facts.decided, drawn = drawingsOf(facts, block, screens), text = measured(facts, block), words = compositionOf(facts, asked, block, text, new Set([...voice.told, ...drawn.told])), { title, after, lines } = words
    const { head, sizes, text: reading } = openingOf(facts, words, block, text, screens), name: Block = { html: label(read.name), tall: lineOn(facts.styles.reading, screens) }
    return {
      drawn, head: pile([name, head], distance(facts, 'gap'), screens), rest: pile([sizes, reading], distance(facts, 'gap.wide'), screens), styles: [title, after, ...lines].flatMap(l => l?.style ?? []),
      end: colophon(facts, asked.lang, new Set([...voice.told, ...drawn.told, ...toldIn(words)]), block),
    }
  })
  const layers = [blocksOf((_, i) => parts[i]?.head), ...grounds, ...lit, ...colours, ...(parts.some(p => p.rest) ? [blocksOf((_, i) => parts[i]?.rest)] : [])]
  const rules = worlds.map(({ facts }, i) => {
    const { read, values } = facts.decided, gap = distance(facts, 'gap').css, edge = edgeOf(facts).css
    return `.w${i} {
${toCss(read, values).replaceAll(':root', '&')}& { ${pageStyle(values)} }
${rulesFor(facts, parts[i]?.styles ?? [], true)}
.own { padding: ${distance(facts, 'gap.section').css} ${edge} } .cell { padding: ${gap} ${PAD}px; gap: ${gap} }
${WIDE} { .cell { padding-inline: ${edge} } }
}`
  })
  const template = (at: (layer: Layer) => readonly Track[]) => rowsOf(heights(layers.flatMap(at), 0)), ends = [...(parts.some(p => p.drawn.html) ? [parts.map(p => p.drawn.html)] : []), parts.map(p => p.end)]
  return sheetOf([
    // The page itself has no foundation, since there are several on it.
    reset(new Map()), ...rules,
    `.worlds { display: grid; grid-template-columns: repeat(${worlds.length}, minmax(0, 1fr)) } .worlds > * { display: grid; grid-template-columns: minmax(0, 1fr) } .worlds > .block { grid-column: 1 / -1 }
.cell { display: grid; grid-template-columns: minmax(0, 1fr); align-content: space-between } .layers { grid-template-rows: ${template(l => l.phone)} }
${WIDE} { .worlds > .block { grid-column: auto } .layers { grid-template-rows: ${template(l => [l.desk])} } }`,
  ], [
    `<div class="worlds layers">\n${layers.map(l => l.html).join('\n')}\n</div>`,
    `<div class="worlds">\n${ends.flatMap(all => all.map((html, i) => inWorld(i, html, ' block'))).join('\n')}\n</div>`,
  ])
}
