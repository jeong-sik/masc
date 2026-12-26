// Every colour lies across the sheet as a layer, as thick as the share that is
// promised for it. What was said of a colour is written on it, in what is
// decided for words there. A strip at the right shows the same by night, as
// wide as a telephone.
import { colophon } from './colophon.ts'
import { drawingsOf } from './drawings.ts'
import { type Facts, type Paint, saidOf, saidOn } from './facts.ts'
import { layersIn, lined } from './families.ts'
import { headOf } from './head.ts'
import { type Block, DAY, distance, edgeOf, label, NIGHT, PAD, paintedIn, WIDE } from './kit.ts'
import type { Asked } from './set.ts'
import { oneSheet } from './sheet.ts'
import { evenly, heights, isSmall, partOf, rowsOf, total, type Track } from './tracks.ts'
import { byNight, voiceOf } from './voice.ts'
import { added, lineOn, NONE, PHONE, piled, type Rooms, roomsOf, screensOf, type Tall, widestPiece } from './words.ts'

/** The night is as wide as a telephone beside the day, and on a telephone at least so much of its side. */
const LEAST_STRIP = 130
/** A colour that is too small for words stands on the next layer, as a block that is wider the more it takes. */
const blockOf = (part: number) => ({ phone: Math.min(0.9, 4.5 * Math.sqrt(part)), desk: Math.min(0.6, 1.7 * Math.sqrt(part)) })
const THIN = 64, THICK = 240
const CELL = { phone: 112, desk: 128 }, IN_A_ROW = { phone: 3, desk: 6 }

interface Layer {
  readonly html: string
  readonly phone: readonly Track[]
  readonly desk: Track
  /** It shows the ground of the sheet. */
  readonly isGround: boolean
}
const percent = (part: number) => `${Math.round(part * 1000) / 10}%`

export function strata(facts: Facts, asked: Asked): string {
  const { ground, areas, night, styles, decided: { read: { definitions } } } = facts, { reading } = styles, screens = screensOf(facts.screen), voice = voiceOf(facts, screens)
  const gap = distance(facts, 'gap'), section = distance(facts, 'gap.section'), apart = gap.on(screens), NAME = lineOn(reading, screens)
  const edge = edgeOf(facts), edges = edge.on(screens), [side] = edges, isDark = night && ground?.changes === true
  const names = definitions.filter(d => d.facet === 'colour').map(d => d.name), strip = night ? Math.max(LEAST_STRIP, widestPiece(names, reading, screens[0]) + 2 * PAD) : 0
  const day = roomsOf(screens, ({ width }, i) => width - (isDark && i ? PHONE : 0) - 2 * edges[i])
  /** Beside the names, and beside a block that takes so much of the width. */
  const beside = (block: number): Rooms => roomsOf(screens, ({ width }, i) => (i ? (width - (night || !block ? PHONE : 0)) * (1 - block) - PAD : night ? width - strip - PAD : width - side) - edges[i])

  const dusk = (on: Paint | undefined) => (night && on ? `<div class="dusk ${byNight(facts, on)}"></div>` : '')

  /** What is said on a colour, each beside its name. What is only named stands with the colour itself. */
  function row(on: Paint): Layer {
    const [itself, ...inks] = saidOn(facts, on).filter(s => on !== ground || !small.includes(s.of)), quiet = inks.filter(s => !s.reasons.length).map(s => s.of), rooms = beside(0)
    const made = [...(itself ? [{ said: itself, names: [on, ...quiet] }] : []), ...inks.filter(s => s.reasons.length).map(said => ({ said, names: [said.of] }))].map(({ said, names }): Block => {
      const words = voice.say(said, on, rooms), tags = added(...names.map(() => NAME)), at = (i: 0 | 1 | 2) => (i || night ? Math.max(words?.tall[i] ?? 0, tags[i]) : (words?.tall[i] ?? 0) + tags[i])
      return { html: `${words ? `<div class="why">${words.html}</div>` : ''}<div class="name ${byNight(facts, on)}">${names.map(p => voice.name(p, on)).join('')}</div>`, tall: [at(0), at(1), at(2)] }
    })
    const isGround = on === ground, part = isGround ? undefined : partOf(on), share = part === undefined ? {} : { share: part }
    const [phone, turn, desk] = added(piled(made.map(m => m.tall), apart), apart, apart), least = isGround || part !== undefined ? 0 : evenly(areas.length, THIN, THICK)
    return { html: `<div class="row ${paintedIn(on)}">${dusk(on)}${made.map(m => m.html).join('')}</div>`, phone: [{ need: Math.max(phone, least), ...share }], desk: { need: Math.max(turn, desk, least), ...share }, isGround }
  }

  /** A colour that takes little, and what is said of it on the ground beside it. */
  function lit(paint: Paint): Layer {
    const part = partOf(paint) ?? 0, { phone, desk } = blockOf(part), at = paintedIn(paint), name = voice.name(paint, ground)
    const words = voice.say(saidOf(facts, paint), ground, beside(desk)), [onPhone, turn, onDesk] = added(words?.tall ?? NONE, NAME, apart, apart)
    const block = `<div class="block b-${at} ${at}"></div>${night ? `<div class="block b-${at} other ${at}"></div>` : ''}`
    return {
      html: `<div class="lit">${dusk(ground)}${block}<div class="why w-${at}">${words?.html ?? ''}${night ? '' : name}</div>${night ? `<div class="name w-${at} ${byNight(facts, ground)}">${name}</div>` : ''}</div>`,
      phone: [{ need: onPhone }, { need: 0, share: part / phone }], desk: { need: Math.max(turn, onDesk), share: part / desk }, isGround: true,
    }
  }

  /** Colours of which nothing is said, beside each other. */
  function cells(paints: readonly Paint[]): Layer {
    const onPhone = lined(paints.length, IN_A_ROW.phone), onDesk = lined(paints.length, IN_A_ROW.desk), each = (lines: readonly number[]) => lines.flatMap(n => Array.from({ length: n }, () => n)), [few, more] = [each(onPhone), each(onDesk)]
    const html = paints.map((p, i) => `<div class="cell p${few[i]} d${more[i]} ${paintedIn(p)}">${label(p.name)}${p.changes ? `<div class="other ${paintedIn(p)}"></div>` : ''}</div>`).join('')
    return { html: `<div class="cells">${html}</div>`, phone: [{ need: onPhone.length * CELL.phone }], desk: { need: onDesk.length * CELL.desk }, isGround: false }
  }

  const small = areas.filter(isSmall), isSaid = (p: Paint) => p.share !== undefined || saidOn(facts, p).some(s => s.reasons.length)
  const layers = [...(ground ? [row(ground)] : []), ...small.map(lit), ...layersIn(areas.filter(p => !small.includes(p)), isSaid).map(some => { const [one, ...others] = some; return one && !others.length ? row(one) : cells(some) })]

  const drawn = drawingsOf(facts, day, screens), column: Rooms = [day[0], day[0], day[0]], head = headOf(facts, asked, screens, day, isDark ? column : undefined, new Set([...voice.told, ...drawn.told]))
  const padded = (block: Block | undefined): Tall => (block ? added(block.tall, section.on(screens), section.on(screens)) : NONE), [opens, darkens] = [padded(head.day), padded(head.night)]
  const first: Layer[] = head.day || head.night ? [{
    html: `${head.day ? `<div class="open">${head.day.html}</div>` : ''}${head.night ? `<div class="night small ${byNight(facts, ground)}">${head.night.html}</div>` : ''}`,
    phone: [opens, darkens].flatMap(([need]) => (need ? [{ need }] : [])), desk: { need: Math.max(opens[1], opens[2], darkens[0]) }, isGround: true,
  }] : []

  const all = [...first, ...layers], ROOMY = 2 / 3
  /** The tracks of a screen. The ground is the largest of all, where there is one. */
  const rows = (at: (layer: Layer) => readonly Track[]) => {
    const needs = (isGround: boolean) => total(all.filter(l => l.isGround === isGround).flatMap(at).map(t => t.need)), tracks = all.flatMap(at)
    return rowsOf(heights(tracks, first.length ? (tracks[0]?.need ?? 0) + Math.max(0, ROOMY * needs(false) - needs(true)) : 0))
  }
  return oneSheet(facts, head.styles,
    `.stack { display: grid; grid-template-columns: minmax(0, 1fr)${night ? ` ${strip}px` : ''}; grid-template-rows: ${rows(l => l.phone)} }
.stack > * { grid-column: 1 / -1 }
.open { padding: ${section.css} ${edge.css} } .night { padding: ${section.css} ${side}px }
.row, .lit { position: relative; isolation: isolate; display: grid; grid-template-columns: subgrid; align-items: last baseline }
.row { align-content: end; row-gap: ${gap.css}; padding-block: ${gap.css} }
.why { grid-column: 1 / 2; padding-inline: ${edge.css} ${night ? `${PAD}px` : edge.css} } .name { grid-column: -2 / -1; padding-inline: ${night ? `${PAD}px` : edge.css} }
.dusk { position: absolute; inset: 0 0 0 auto; z-index: -1; width: ${strip}px }
.lit { grid-row: span 2; grid-template-rows: subgrid } .lit > .why, .lit > .name { grid-row: 1; padding-block: ${gap.css} }
.block { grid-area: 2 / 1; align-self: stretch } .block.other { grid-column: 2 }
${small.map(p => `.b-${paintedIn(p)} { width: ${percent(blockOf(partOf(p) ?? 0).phone)} }`).join('\n')}
.cells { display: flex; flex-wrap: wrap } .cell { display: grid; grid-template-rows: minmax(min-content, 1fr) } .cell:has(div) { grid-template-rows: minmax(min-content, ${DAY}fr) ${NIGHT}fr } .cell .n { align-self: end; padding: 10px ${PAD}px }
${[1, 2, 3].map(n => `.p${n} { flex: 1 1 ${Math.floor(100 / n) - 2}% }`).join(' ')}
${WIDE} {
  .stack { grid-template-columns: minmax(0, 1fr) ${PHONE}px; grid-template-rows: ${rows(l => [l.desk])} }
  ${isDark ? '.open { grid-column: 1 } .night { grid-column: 2 }' : ''}
  .why { padding-inline-end: ${PAD}px } .name { padding-inline: ${side}px } .dusk { width: ${PHONE}px }
  .lit { grid-row: auto; grid-template-rows: minmax(0, 1fr) } .block { grid-row: 1 } ${night ? '' : '.lit > .why, .block { grid-column: 1 / -1 }'}
  ${small.map(p => { const at = paintedIn(p), by = percent(blockOf(partOf(p) ?? 0).desk); return `.b-${at} { width: ${by} } .w-${at} { margin-inline-start: ${by} }` }).join('\n  ')}
  ${[1, 2, 3, 4, 5, 6].map(n => `.d${n} { flex-basis: ${Math.floor(100 / n) - 1}% }`).join(' ')}
}`, [`<div class="stack">\n${all.map(l => l.html).join('\n')}\n</div>`, drawn.html, colophon(facts, asked.lang, head.told, day)])
}
