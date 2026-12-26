// A quilt block that is built like a log cabin: a square in the middle, which
// was the hearth, and strips around it, of the day above and at the left, of
// the night at the right and below. The ground lies outside, since there is
// most of it. In the hearth are the colours that take no more than is promised.
import { plain } from '../css.ts'
import { colophon } from './colophon.ts'
import { drawingsOf } from './drawings.ts'
import { type Facts, type Paint, saidOf, saidOn } from './facts.ts'
import { layersIn, lined } from './families.ts'
import { headOf } from './head.ts'
import { type Block, DAY, distance, edgeOf, NIGHT, PAD, paintedIn, pile, WIDE } from './kit.ts'
import type { Asked } from './set.ts'
import { oneSheet } from './sheet.ts'
import { heights, isSmall, partOf, rowsOf, total, type Track } from './tracks.ts'
import { voiceOf } from './voice.ts'
import { added, lineOn, NONE, piled, type Room, type Rooms, roomsOf, screensOf, type Tall } from './words.ts'

/** Past this the strips of one block are threads. */
const MOST_RINGS = 26, BLOCKS_IN_A_ROW = 3
/** How wide the middle is, as a part of its block, on a telephone and on a desk. One that takes much is as wide as it is high. */
const middleOf = (parts: number) => ({ phone: Math.max(0.56, Math.sqrt(parts)), desk: Math.max(0.26, Math.sqrt(parts)) })
const FOOT: Tall = [12, 24, 24], LEAST_MIDDLE = 140

interface Ring { readonly paint: Paint; readonly top: Block; readonly foot?: Block | undefined }
/** A colour in the middle, and the part of the whole that it takes where one is promised. */
interface Piece { readonly paint: Paint; readonly words: Block | undefined; readonly part: number | undefined }

/** The part of the width that is left inside so many rings of all. */
const inside = (middle: number, ring: number, of: number) => (of ? middle + (1 - middle) * (1 - ring / of) : 1)
const columnsOf = (middle: number, rings: number) => {
  const side = Array.from({ length: rings }, () => `minmax(0, ${plain((100 * (1 - middle)) / 2 / rings)}fr)`)
  return [...side, `minmax(0, ${plain(100 * middle)}fr)`, ...side].join(' ')
}

/** One block, and the rules for its rows and columns under this name. */
function blockOf(name: string, rings: readonly Ring[], pieces: readonly Piece[]): { readonly html: string; readonly style: string } {
  const n = rings.length, parts = total(pieces.map(p => p.part ?? 0)), middle = middleOf(parts), at = (top: number, left: number, bottom: number, right: number) => ` style="grid-area: ${top} / ${left} / ${bottom} / ${right}"`
  const made = rings.map(({ paint, top, foot }, i) => {
    const c = paintedIn(paint), end = -(i + 1)
    const night = paint.changes ? `<div class="other ${c}"${at(i + 2, end - 1, end, end)}></div>${foot ? '' : `<div class="other ${c}"${at(end - 1, i + 1, end, end)}></div>`}` : ''
    return `<div class="${c}"${at(i + 1, i + 1, end, end)}></div>${night}<div class="strip ${c}"${at(i + 1, i + 1, i + 2, end)}>${top.html}</div>${foot ? `<div class="strip ${paint.changes ? 'other ' : ''}${c}"${at(end - 1, i + 1, end, end)}>${foot.html}</div>` : ''}`
  })
  const centre = pieces.map(({ paint, words }) => { const c = paintedIn(paint); return `<div class="${words ? 'deep' : 'flat'}"><div class="${words ? 'strip ' : ''}${c}">${words?.html ?? ''}</div>${paint.changes ? `<div class="other ${c}"></div>` : ''}</div>` }).join('\n')

  const needOf = ({ paint, words, part }: Piece, on: (tall: Tall) => number) => (words ? on(words.tall) * (paint.changes ? (DAY + NIGHT) / DAY : 1) * (part ? parts / part : 1) : 0)
  const rows = (on: (tall: Tall) => number, wide: number): string => {
    const track: Track = { need: Math.max(parts ? 0 : LEAST_MIDDLE, ...pieces.map(p => needOf(p, on))), ...(parts ? { share: parts / wide } : {}) }
    return rowsOf(heights([...rings.map(r => ({ need: on(r.top.tall) })), track, ...rings.map(r => ({ need: on(r.foot?.tall ?? FOOT) })).toReversed()], 0))
  }
  return {
    html: `<div class="cabin ${name}">\n${made.join('\n')}\n<div class="middle"${at(n + 1, n + 1, n + 2, n + 2)}>${centre}</div>\n</div>`,
    style: `.${name} { grid-template: ${rows(t => t[0], middle.phone)} / ${columnsOf(middle.phone, n)} } .${name} > .middle { grid-template-rows: ${rowsOf(pieces.map(p => (p.part ?? 1) * 1000))} }
${WIDE} { .${name} { grid-template: ${rows(t => Math.max(t[1], t[2]), middle.desk)} / ${columnsOf(middle.desk, n)} } }`,
  }
}

export function hearth(facts: Facts, asked: Asked): string {
  const { ground, areas, styles } = facts, screens = screensOf(facts.screen), voice = voiceOf(facts, screens), NAME = lineOn(styles.reading, screens)
  const gap = distance(facts, 'gap'), section = distance(facts, 'gap.section'), tight = distance(facts, 'gap.tight'), edge = edgeOf(facts), edges = edge.on(screens), day = roomsOf(screens, ({ width }, i) => width - 2 * edges[i])

  /** What is said of some colours, and their names after it. */
  const said = (of: readonly Paint[], words: Block | undefined, on: Paint): Block => ({ html: `<div class="said">${words?.html ?? ''}${of.map(p => voice.name(p, on)).join('')}</div>`, tall: added(words?.tall ?? NONE, NAME) })
  /** All that is said on a colour, in the room that is left for it there. */
  const saidThere = (on: Paint, rooms: Rooms, without: readonly Paint[]): Block[] => {
    const [itself, ...inks] = saidOn(facts, on).filter(s => !without.includes(s.of)), quiet = inks.filter(s => !s.reasons.length).map(s => s.of)
    return [...(itself ? [said([on, ...quiet], voice.say(itself, on, rooms), on)] : []), ...inks.filter(s => s.reasons.length).map(s => said([s.of], voice.say(s, on, rooms), on))]
  }
  const strip = (lines: readonly Block[]): Block => ({ html: lines.map(l => l.html).join('\n'), tall: added(piled(lines.map(l => l.tall), tight.on(screens)), gap.on(screens), gap.on(screens)) })

  /** Colours around some of them. The ground is the first, with the words of the sheet on it. */
  function cabin(name: string, around: readonly Paint[], middle: readonly Paint[], blocks: number, opening?: { readonly top: Block; readonly foot: Block | undefined }) {
    const all = opening && ground ? [ground, ...around] : around, small = all.length ? middle.filter(isSmall) : [], { phone, desk } = middleOf(total(middle.map(p => partOf(p) ?? 0)))
    const roomAt = (i: number): Rooms => {
      const at = ({ screen, wide }: Room, own: number): Room => ({ screen, wide: wide * inside(own, i, all.length) - 2 * PAD }), whole = roomsOf(screens, ({ width }, k) => (k ? width / blocks : width))
      return [at(whole[0], phone), at(whole[1], desk), at(whole[2], desk)]
    }
    const rings = all.map((paint, i): Ring => {
      const first = i ? undefined : opening, rooms = first ? day : roomAt(i)
      // What has no room on itself is told where it begins.
      const own = strip([...saidThere(paint, rooms, small), ...(i === all.length - 1 ? small.map(p => said([p], voice.say(saidOf(facts, p), paint, rooms), paint)) : [])])
      return first ? { paint, top: { html: `${first.top.html}\n<div class="own">${own.html}</div>`, tall: added(first.top.tall, section.on(screens), own.tall) }, foot: first.foot } : { paint, top: own }
    })
    return blockOf(name, rings, middle.map(paint => ({ paint, part: partOf(paint), words: small.includes(paint) ? undefined : strip(saidThere(paint, roomAt(all.length), [])) })))
  }

  const isDark = ground?.changes === true, drawn = drawingsOf(facts, day, screens)
  // What the strips say of colours comes later, and takes nothing from the words at the head.
  const colours = new Set([...facts.paints, ...facts.pairs].flatMap(p => p.reasons.map(r => r.of))), head = headOf(facts, asked, screens, day, isDark ? day : undefined, new Set([...colours, ...drawn.told]))
  const padded = (block: Block | undefined): Block => ({ html: block?.html ?? '', tall: added(block?.tall ?? NONE, section.on(screens), section.on(screens)) })

  /** Those that take no more than is promised, or the last one. */
  const middleIn = (some: readonly Paint[]) => { const promised = some.filter(p => p.share !== undefined && !p.isLeast); return promised.length ? promised : some.slice(-1) }
  const isOne = areas.length > 0 && areas.length <= MOST_RINGS, isAround = isOne && ground !== undefined
  const blocks = (isOne ? [areas] : layersIn(areas, () => false)).map((some, i, all) => {
    const middle = middleIn(some)
    return cabin(`k${i}`, some.filter(p => !middle.includes(p)), middle, Math.min(all.length, BLOCKS_IN_A_ROW), isAround ? { top: padded(head.day), foot: head.night && padded(head.night) } : undefined)
  })
  const inRow = lined(blocks.length, BLOCKS_IN_A_ROW).flatMap(n => Array.from({ length: n }, () => n))
  // Without a block around which it could lie, the ground has the words by itself.
  const byItself = isAround ? undefined : pile([head.day, ground && strip(saidThere(ground, day, []))], section, screens), after = !isAround && head.night && ground ? `<div class="open other ${paintedIn(ground)}">${head.night.html}</div>` : ''
  const known = new Set([...voice.told, ...[...head.told].filter(of => !colours.has(of))])
  return oneSheet(facts, head.styles,
    `.cabin { display: grid } .strip { display: grid; align-content: center; gap: ${tight.css}; padding: ${gap.css} ${PAD}px }
.k0 > .strip:has(> .pile) { align-content: start; gap: ${section.css}; padding: ${section.css} ${edge.css} } .own { display: grid; gap: ${tight.css} }
.middle, .deep, .flat { display: grid } .deep:has(> .other) { grid-template-rows: minmax(min-content, ${DAY}fr) ${NIGHT}fr } .flat:has(> .other) { grid-template-columns: ${DAY}fr ${NIGHT}fr }
.open { padding: ${section.css} ${edge.css} } .quilt { display: flex; flex-wrap: wrap } .patch { flex: 1 1 100%; display: grid }
${WIDE} { ${[1, 2, 3].map(n => `.d${n} { flex-basis: ${Math.floor(100 / n) - 1}% }`).join(' ')} }
${blocks.map(b => b.style).join('\n')}`, [
      byItself ? `<div class="open">${byItself.html}</div>` : '',
      blocks.length > 1 ? `<div class="quilt">${blocks.map((b, i) => `<div class="patch d${inRow[i]}">${b.html}</div>`).join('\n')}</div>` : blocks.map(b => b.html).join(''),
      after, drawn.html, colophon(facts, asked.lang, known, day),
    ])
}
