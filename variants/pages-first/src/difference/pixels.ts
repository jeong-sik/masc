// What the pictures say beside the facts: places that look otherwise although
// nothing that was read of them does, and what is the same to the pixel.
import { hashes, TILE } from '../eyes/prints.ts'
import type { Remembered } from '../remember.ts'
import type { Causes, Such } from './causes.ts'
import type { Finding } from './finding.ts'
import type { Laid, One, Thing } from './laid.ts'
import { bounded } from './edges.ts'
import { between, called, listed, px, sized } from './say.ts'
import type { Other } from './shared.ts'

export interface Box { readonly x: number; readonly y: number; readonly right: number; readonly bottom: number }
type Tile = readonly [column: number, row: number]

/** Tiles that differ. The last row of a picture that is higher or lower now is cut elsewhere and says nothing. */
function differing(before: Remembered, after: Remembered): Tile[] {
  // Both are the same frame, so they have the same columns.
  const was = hashes(before.prints), is = hashes(after.prints), { columns } = after.prints, found: Tile[] = []
  const rows = Math.min(was.length, is.length) / columns - Number(before.height !== after.height)
  for (let row = 0; row < rows; row++) for (let column = 0; column < columns; column++) {
    const at = row * columns + column
    if (was[at] !== is[at]) found.push([column, row])
  }
  return found
}

/** The box that some tiles fill, in px of the page. */
function boxOf(tiles: readonly Tile[]): Box {
  let left = Infinity, top = Infinity, right = 0, bottom = 0
  for (const [column, row] of tiles) {
    left = Math.min(left, column)
    top = Math.min(top, row)
    right = Math.max(right, column + 1)
    bottom = Math.max(bottom, row + 1)
  }
  return { x: left * TILE, y: top * TILE, right: right * TILE, bottom: bottom * TILE }
}

/** Kinds that change all of a box, whether somebody sees where it ends or not. */
const WHOLE = new Set(['wrote', 'shown', 'words', 'letters', 'colour', 'look'])

/** All lengths of a value together. */
const lengths = (value = ''): number => (value.match(/[\d.]+(?=px)/g) ?? []).reduce((sum, n) => sum + Number(n), 0)

/** What is typed, chosen or framed in these is seen, and is none of the words of the page. */
const FIELDS = new Set(['input', 'select', 'textarea', 'iframe'])

/** Where something can be painted that is known to be other: the box, with room for shadows and for letters that reach out of it. */
export function reached(one: One, whole: boolean): Box | undefined {
  const { node, dress: { style, before, after } } = one
  if (!node || !(whole || bounded(one) || FIELDS.has(node.tag) || node.words || before || after)) return undefined
  // A filter blurs by a standard deviation, which is seen three times as far.
  const painted = ['box-shadow', 'text-shadow', 'outline'].reduce((sum, p) => sum + lengths(style[p]), 3 * lengths(style['filter']))
  const beside = Math.max(...[before, after].flatMap(s => [lengths(s?.['width']) + lengths(s?.['x']), lengths(s?.['height']) + lengths(s?.['y'])]))
  const room = 2 + parseFloat(style['font-size'] ?? '0') + painted + beside
  return { x: node.x - room, y: node.y - room, right: node.x + node.w + room, bottom: node.y + node.h + room }
}

/** Kinds that leave everything where it is. */
const FLAT = new Set(['colour', 'look'])

/** An element and the text that it stands in, where what follows it moves with it. */
function along({ boxes: { holder } }: Laid, thing: Thing, side: 'was' | 'is'): One[] {
  const all: One[] = []
  for (let t: Thing | undefined = thing; t; t = holder(t, side)) {
    const one = t[side]
    if (one) all.push(one)
    if (!one?.dress.style['display']?.startsWith('inline')) break
  }
  return all
}

/** It lies elsewhere, also by less than is told. Its letters are painted a little otherwise then. */
function nudged({ was, is }: Thing): boolean {
  const at = (one: One | undefined) => (one?.node ? [one.node.x, one.node.y, one.node.w, one.node.h, one.look.line?.[0], one.look.line?.[2]].join(' ') : undefined)
  const [before, after] = [at(was), at(is)]
  return before !== undefined && after !== undefined && before !== after
}

/** What a counter comes to is drawn and stands in no text, as the number of a page does. Only the styles tell of it. */
const counted: Such = property => /^(content|counter-)/.test(property)
const counts = (one: One | undefined) => [one?.dress.before, one?.dress.after].some(beside => /\bcounters?\(/.test(beside?.['content'] ?? ''))

/** `shared` tells what an element shows from elsewhere. */
export function unexplained(laid: Laid, findings: readonly Finding[], shared: (thing: Thing) => Other | undefined, causes: Causes): Finding[] {
  const { before, after, things, page } = laid
  const tiles = differing(before, after)
  // How the page itself looks shows everywhere, and a picture behind it is stretched with it, as is what it draws beside its words, such
  // as a frame around all that it holds. How it lays that out shows in where it lies.
  const beside = (one: One | undefined) => JSON.stringify([one?.dress.before, one?.dress.after])
  const stretched = page.some(t => (before.long !== after.long && t.is?.dress.style['background-image'] !== undefined) || beside(t.was) !== beside(t.is))
  if (!tiles.length || stretched || findings.some(f => f.thing && page.includes(f.thing) && WHOLE.has(f.kind))) return []

  const told = findings.flatMap(({ thing, kind }) => (thing ? (['was', 'is'] as const).flatMap(side => {
    const all = along(laid, thing, side)
    return (FLAT.has(kind) ? all.slice(0, 1) : all).flatMap(one => reached(one, WHOLE.has(kind)) ?? [])
  }) : []))
  const known = [...told, ...things.filter(nudged).flatMap(({ was, is }) => [was, is].flatMap(one => (one && reached(one, false)) ?? []))]
  const open = tiles.filter(tile => {
    const { x, y, right, bottom } = boxOf([tile])
    return !known.some(b => b.x < right && b.right > x && b.y < bottom && b.bottom > y)
  })
  const counting = things.filter(t => (counts(t.was) || counts(t.is)) && causes.handed(t, counted).size > 0)
  /** The smallest of these elements that lies there, and of two that are as large the one within. */
  const smallest = (some: readonly Thing[], [column, row]: Tile): Thing | undefined => {
    const x = (column + 0.5) * TILE, y = (row + 0.5) * TILE
    let smallest: Thing | undefined, least = Infinity
    for (const t of some) {
      const n = t.is?.node
      if (!n || n.w * n.h > least || Math.abs(x - n.x - n.w / 2) > (n.w + TILE) / 2 || Math.abs(y - n.y - n.h / 2) > (n.h + TILE) / 2) continue
      smallest = t
      least = n.w * n.h
    }
    return smallest
  }
  /** The strokes that a drawing shows from elsewhere can reach out of it, where it does not cut them off. */
  const reaching = things.flatMap(t => { const { is } = t, box = is?.tag === 'svg' && is.dress.style['overflow-x'] === undefined && shared(t) ? reached(is, true) : undefined; return box ? [{ t, box }] : [] })
  return [...Map.groupBy(open, tile => smallest(counting, tile) ?? smallest(things, tile))].map(([thing, all]): Finding => {
    if (thing && counting.includes(thing)) return { key: `${thing.mark} pixels`, kind: 'pixels', thing, hangs: causes.handed(thing, counted), what: { always: 'shows another number now', text: '' } }
    const { x, y, right, bottom } = boxOf(all), beside = reaching.find(({ box: b }) => b.x < right + TILE && b.right > x - TILE && b.y < bottom + TILE && b.bottom > y - TILE)?.t
    return {
      kind: 'pixels', hangs: beside ? [`${beside.mark} look`, `${beside.mark} colour`] : [], ...(thing ? { key: `${thing.mark} pixels`, thing } : { key: 'page pixels', who: 'the page' }),
      what: { always: `looks otherwise${beside ? ` beside ${called(beside)}` : ', though nothing that was read of it is other'}`, text: `within ${sized(right - x, bottom - y)} at x ${x}, y ${y}` },
    }
  })
}

/** Whether the pictures show an element as they did: where it was, and with nothing in it or around it that is another. */
export function asBefore({ before, after, page, homes }: Laid): (thing: Thing) => boolean {
  const all = differing(before, after).map(tile => boxOf([tile]))
  return thing => {
    const { was, is } = thing
    if (page.includes(thing)) return !all.length && before.height === after.height
    // What stands in a home is seen somewhere else.
    if (!was || !is || homes.has(thing)) return false
    if (!was.node || !is.node) return !was.node && !is.node
    const box = reached(is, true)
    return !nudged(thing) && !all.some(b => box && b.x < box.right && b.right > box.x && b.y < box.bottom && b.bottom > box.y)
  }
}

/** When more of a picture than this is another one, the rest of it is nothing to rely on. */
const OTHER = 0.5
/** What a reader can rely on in this frame, by the pictures. */
export function still({ before, after, things }: Laid): string | undefined {
  const tiles = differing(before, after), { x, y, right, bottom } = boxOf(tiles)
  if (before.height === after.height) {
    if (!tiles.length) return 'the whole picture is the same to the pixel'
    const end = Math.min(right, after.width), low = Math.min(bottom, after.height)
    return (end - x) * (low - y) > OTHER * after.width * after.height ? undefined
      : `all is the same to the pixel but for what lies from x ${x} to ${end} and from y ${y} to ${low}`
  }
  if (!tiles.length) return 'all that was there is the same to the pixel'
  if (y < (1 - OTHER) * Math.min(before.height, after.height)) return undefined
  const [next] = things.flatMap(t => (t.is?.node && t.is.node.y + t.is.node.h > y && t.is.node.y >= y - TILE ? [{ t, top: t.is.node.y }] : [])).sort((a, b) => a.top - b.top)
  return `the first ${y}px are the same to the pixel${next ? `, down to ${called(next.t)}` : ''}`
}

/** In how many colours the words of a drawing come. No promise counts them. */
const inksIn = ({ worn: { looks, dresses }, nodes }: Remembered): number =>
  new Set(nodes.flatMap(({ mark, words }) => { const look = looks[mark]; return words && look ? [dresses[look.dress]!.style['color'] ?? ''] : [] })).size
const MANY: Readonly<Record<string, (drawing: Remembered) => number>> = { size: d => d.many.sizes, weight: d => d.many.weights, face: d => d.many.faces, colour: inksIn }

/** In how many sizes, weights, faces and colours the words come, where that is as it was. */
export function asMany(frames: readonly Laid[]): string | undefined {
  const many = Object.entries(MANY).flatMap(([name, count]) => {
    const now = frames.map(f => count(f.after)), most = Math.max(...now)
    return most && frames.every((f, i) => count(f.before) === now[i]) ? [`${between(now, '')} ${name}${most > 1 ? 's' : ''}`] : []
  })
  return many.length ? `words still come in ${listed(many)}` : undefined
}
