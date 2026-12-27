// In which order a browser paints what lies on a page. A slide is one list of
// shapes, and each lies above those before it. The order is that of CSS 2,
// appendix E: https://www.w3.org/TR/CSS2/zindex.html. What stands in a flex or a
// grid container is painted like a box in a line, in the order of `order`.
import type { Laid, Tree } from './read.ts'

/**
 * `ground` is all that a box has by itself behind what is in it, and `page` that
 * of the whole page. The box that lends it to the page has only the rest, such as
 * a border. `content` is what an element shows that has no boxes in it, such as
 * a picture. `words` go together where they share their lines. A `whole` is
 * painted with all that is in it.
 */
export type Painted =
  | { readonly what: 'page' | 'ground' | 'content' | 'outline' | 'whole'; readonly of: Laid }
  | { readonly what: 'words'; readonly of: Laid; readonly runs: readonly Laid[] }

const REPLACED = new Set(['img', 'svg', 'canvas', 'video', 'audio', 'iframe', 'object', 'embed', 'input', 'select', 'textarea', 'meter', 'progress', '#picture'])
const KEPT = new Set(['defs', 'symbol', 'clippath', 'mask', 'pattern', 'marker'])

/** A line that ends by hand is laid out as words. */
const isWords = ({ name }: Laid) => name === '#text' || name === 'br' || name === 'wbr'
/** What has no style of its own tells that of the box it stands in. */
const isBare = (one: Laid) => isWords(one) || one.name === '#picture'
const isArranging = (one: Laid | undefined): boolean => one !== undefined && /flex|grid/.test(one.style('display'))
const isHeld = (one: Laid) => isArranging(one.parent)
const isPlaced = (one: Laid) => !isBare(one) && one.style('position') !== 'static'
const floats = (one: Laid) => !isBare(one) && !isHeld(one) && one.style('float') !== 'none'
const isInline = (one: Laid) => one.name === '#picture' || (!isHeld(one) && /^(inline|ruby)/.test(one.style('display')))
/** Painted in one go when its turn comes, as if it were a page of its own. */
const isOne = (one: Laid) => isHeld(one) || one.name === '::marker' || one.style('display') === 'ruby-text' || (isInline(one) && (!/^(inline|ruby)$/.test(one.style('display')) || REPLACED.has(one.name)))
const isSeen = (one: Laid) => one.style('visibility') === 'visible'
/** What a drawing keeps for others, or does not show. */
const isKept = (one: Laid) => KEPT.has(one.name) || one.style('opacity') === '0'
/** Only what is placed, or stands in a flex or grid container, goes up or down. */
const heightOf = (one: Laid) => (isPlaced(one) || isHeld(one) ? Number.parseInt(one.style('z-index')) || 0 : 0)
const orderOf = (one: Laid) => (isWords(one) ? 0 : Number.parseInt(one.style('order')) || 0)
const insideOf = (one: Laid): readonly Laid[] => (REPLACED.has(one.name) ? [] : isArranging(one) ? one.inside.toSorted((a, b) => orderOf(a) - orderOf(b)) : one.inside)

/**
 * All that is painted, from the lowest. `whole` says of what is painted
 * together that it is not to be taken apart. The functions call each other as
 * deep as the page goes, and a browser nests no more than 512 elements
 * (kMaximumHTMLParserDOMTreeDepth).
 */
export function painted({ root, behind }: Tree, whole: (one: Laid) => boolean = () => false): readonly Painted[] {
  const all: Painted[] = behind ? [{ what: 'page', of: behind }] : []
  /** Painted apart from the box that it stands in. Some words of a line that are half clear, or a place for something else, are not: they would tear a hole into their line, and look the same in it. */
  const isLayer = (one: Laid) => (one.context || isPlaced(one)) && !(one.style('display') === 'inline' && !REPLACED.has(one.name) && /^(static|relative)$/.test(one.style('position')) && !heightOf(one) && !whole(one))
  const flow = (of: Laid) => insideOf(of).filter(one => isWords(one) || !isLayer(one))
  const ground = (of: Laid) => { if (!isBare(of) && isSeen(of)) all.push({ what: 'ground', of }) }
  const outline = (of: Laid) => { if (!isBare(of) && isSeen(of) && of.style('outline-style') !== 'none') all.push({ what: 'outline', of }) }
  const wordsIn = (of: Laid): readonly Laid[] => (isKept(of) ? [] : of.inside.flatMap(one => (isWords(one) ? [one] : wordsIn(one))))
  const drawings = (of: Laid): readonly Laid[] => (isKept(of) ? [] : of.inside.flatMap(one => (one.name === 'text' ? [one] : drawings(one))))
  const words = (of: Laid, runs: readonly Laid[]) => { const seen = runs.filter(isSeen); if (seen.some(({ pieces }) => pieces.some(p => p.words.trim()))) all.push({ what: 'words', of, runs: seen }) }
  const content = (of: Laid) => {
    if (!REPLACED.has(of.name) || !isSeen(of)) return
    all.push({ what: 'content', of })
    if (of.name === 'svg') for (const one of drawings(of)) words(one, wordsIn(one))
  }

  /** The grounds of the blocks in a box, and then what floats in it. */
  const grounds = (of: Laid) => { for (const one of flow(of)) if (!isWords(one) && !floats(one) && !isOne(one)) { if (!isInline(one)) ground(one); grounds(one) } }
  const floating = (of: Laid) => { for (const one of flow(of)) { if (isWords(one)) continue; if (floats(one)) inOne(one); else if (!isOne(one)) floating(one) } }
  /** Words, and what stands among them. That lies below the words of its lines, so that these can be read. */
  const front = (of: Laid) => {
    let runs: Laid[] = []
    const end = () => { words(of, runs); runs = [] }
    const along = (list: readonly Laid[]) => {
      for (const one of list) {
        if (isWords(one)) runs.push(one)
        else if (floats(one)) continue
        else if (isOne(one)) { if (isHeld(one)) end(); inOne(one) }
        else if (isInline(one)) { if (one.style('opacity') !== '0') { ground(one); along(flow(one)) } }
        else { end(); content(one); front(one) }
      }
    }
    along(flow(of))
    end()
  }
  const outlines = (of: Laid) => { for (const one of flow(of)) if (!isWords(one) && !floats(one) && !isOne(one)) { outline(one); outlines(one) } }
  const inFront = (of: Laid) => { grounds(of); floating(of); front(of); outlines(of); outline(of) }
  const inOne = (of: Laid) => { ground(of); content(of); inFront(of) }

  /** The layers of a context. One that is no context itself has its own go among them. */
  const layersIn = (of: Laid): readonly Laid[] => insideOf(of).flatMap(one => (isWords(one) ? [] : [...(isLayer(one) ? [one] : []), ...(isLayer(one) && one.context ? [] : layersIn(one))]))
  const layer = (of: Laid) => {
    if (of.style('opacity') === '0') return
    if (whole(of)) { all.push({ what: 'whole', of }); return }
    const layers = of.context ? layersIn(of).toSorted((a, b) => heightOf(a) - heightOf(b)) : []
    ground(of)
    for (const below of layers) if (heightOf(below) < 0) layer(below)
    content(of)
    inFront(of)
    for (const above of layers) if (heightOf(above) >= 0) layer(above)
  }
  layer(root)
  return all
}
