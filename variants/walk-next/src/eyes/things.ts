// What a drawing holds besides words: what is pressed and typed into,
// pictures, drawings, and the spaces between things of one kind.
import { quoted, sized } from '../difference/say.ts'
import { few } from '../few.ts'
import { inParts } from '../share.ts'
import { boundOf, HUNDREDTHS, MILLIONTHS, type Notes, type Sight } from './checks.ts'
import { laidOn } from './ink.ts'
import type { Control, Picture } from './page.ts'
import { cutTo, ratio } from './reading.ts'

// The smallest thing to press, unless nothing else is near.
const PRESS = boundOf('control')
const SAME = 2          // Spaces that differ by no more come of rounding.

/** A circle as wide as the least size, around a small control, has to be free of the others. */
function crowded(c: Control, all: readonly Control[]): boolean {
  const isSmall = (o: Control) => o.w < PRESS || o.h < PRESS, middle = (o: Control) => ({ x: o.x + o.w / 2, y: o.y + o.h / 2 }), m = middle(c)
  return isSmall(c) && all.some(o => {
    if (o === c) return false
    const n = middle(o), away = Math.hypot(Math.max(o.x - m.x, 0, m.x - o.x - o.w), Math.max(o.y - m.y, 0, m.y - o.y - o.h))
    return away < PRESS / 2 || (isSmall(o) && Math.hypot(m.x - n.x, m.y - n.y) < PRESS)
  })
}

const MOST_OF_AN_ADDRESS = 100
/** What a file that did not come leaves empty, how large the hole is, and what its author can do. */
function sayLost(address: string, places: readonly Picture[]): string {
  const name = /^asset:(.+)$/.exec(address)?.[1], empty = `${few(places.map(p => `${p.at} (${sized(p.w, p.h)})`))} ${places.length > 1 ? 'show' : 'shows'} nothing`
  return name === undefined ? `${empty}: ${quoted(address, MOST_OF_AN_ADDRESS)} is not loaded. Send the file in pictures, and write asset:NAME for it`
    : `${empty}: there is no picture named ${name}. Send its file in pictures`
}

export function measureThings({ facts, figures }: Sight, note: Notes): void {
  const { pictures } = facts, controls = facts.controls.filter(c => !c.behind)
  for (const { at, by, tells } of facts.sideways) note('sideways', [tells ? 0 : by, 1], `${at} hides ${by}px at its side, and nothing is cut off there that tells of it`, at)

  const tight = new Map(controls.filter(c => crowded(c, controls)).map(c => [c.at, c]))
  for (const c of tight.values()) note('control', inParts(Math.min(c.w, c.h), HUNDREDTHS), `${c.at} is ${c.w}x${c.h}px and crowded; a finger needs ${PRESS}x${PRESS}`, c.at)
  if (controls.some(c => !tight.has(c.at))) note('control', [PRESS, 1], '', undefined)
  for (const { at, bounds } of controls) {
    if (!bounds?.on) continue
    const { on } = bounds, [ink, best] = bounds.tints.map(t => laidOn(t, on)).map(c => [c, ratio(c, on)] as const).reduce((a, b) => (b[1] > a[1] ? b : a))
    note('field', inParts(best, MILLIONTHS), `where ${at} begins and ends is hard to see: ${ink} on ${on}, contrast ${cutTo(best, 2)}, needs ${boundOf('field')}`, at, `${ink} on ${on}`)
  }

  for (const p of pictures) if (p.broken && p.lost === null) note('picture', [1, 1], `the picture at ${p.at} shows nothing: a browser cannot read its file, or it is clear all over. If another program shows it, save it there as a PNG and send that`, p.at)
  const lost = pictures.flatMap(p => (p.lost === null ? [] : [{ ...p, file: p.lost }]))
  for (const here of Map.groupBy(lost, p => JSON.stringify([p.file, note.meantAt('picture', p.at)])).values()) {
    const { at, file } = here[0]!
    note('picture', [1, 1], sayLost(file, here), at, file)
  }
  if (pictures.some(p => !p.broken)) note('picture', [0, 1], '', undefined)
  for (const p of pictures) if (!p.broken && !p.named) note('picture.named', [1, 1], `the picture at ${p.at} has no alt text`, p.at)
  if (pictures.some(p => p.named)) note('picture.named', [0, 1], '', undefined)
  for (const { at, strongest, colour, on } of figures) {
    const say = `the drawing at ${at} is hard to see: its strongest colour ${colour} on ${on} has a contrast of ${cutTo(strongest, 2)}, needs ${boundOf('figure')}`
    note('figure', inParts(strongest, MILLIONTHS), say, at)
  }

  for (const { at, marks, down, gaps } of facts.runs) {
    const usual = gaps.toSorted((a, b) => a - b)[gaps.length >> 1]!, i = gaps.reduce((far, gap, k) => (Math.abs(gap - usual) > Math.abs(gaps[far]! - usual) ? k : far), 0)
    // Where hardly two spaces are alike there is no usual one, and the things were placed one by one.
    if (gaps.filter(gap => Math.abs(gap - usual) <= SAME).length * 2 <= gaps.length) continue
    note('uneven', inParts(Math.abs(gaps[i]! - usual), HUNDREDTHS), `the space ${down ? 'below' : 'after'} ${marks[i]} is ${gaps[i]}px; between the others in ${at} it is ${usual}px`, at)
  }
}
