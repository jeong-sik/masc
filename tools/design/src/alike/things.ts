// What stands in the first screens of a drawing: blocks of words, boxes and
// pictures, each with its place and its size. What they say, their colours and
// their faces are left out, so that a page in another dress comes to the same.
import { PICTURES } from '../difference/edges.ts'
import type { Placed } from '../eyes/nodes.ts'
import type { Dress } from '../eyes/worn.ts'
import { readFrame } from '../frames.ts'
import type { Remembered } from '../remember.ts'

export type Kind = 'heading' | 'words' | 'box' | 'picture'
export interface Rect { readonly x: number; readonly y: number; readonly w: number; readonly h: number }

export interface Letters {
  /** Of the largest of them, in px. */
  readonly size: number
  /** And the face that their style names. */
  readonly family: string
  readonly centred: boolean
  /** The first of the words, as somebody reads them. */
  readonly says: string
}

export interface Thing {
  readonly kind: Kind
  readonly mark: string
  /** In px of the page. */
  readonly at: Rect
  /** What of it lies in these screens: across in shares of the width, down in screens. */
  readonly seen: Rect
  /** The root of its area there, so that what is a hundred times as large counts for ten. */
  readonly weight: number
  readonly letters?: Letters
}
export interface Words extends Thing { readonly letters: Letters }

export interface Things {
  /** The heaviest first. */
  readonly all: readonly Thing[]
  readonly weight: number
  /** The largest words of the first screen. */
  readonly title: Words | undefined
  readonly width: number
  /** The height of one screen, in px. */
  readonly screen: number
}

const SCREENS = 2
/** Letters so many times as large as those of the text are a heading. */
const HEADING = 1.6
/** What covers so much of a screen is the page itself. */
const PAGE = 0.8
/** Of a page with more things the lightest are left out, since the pairs of two pages grow with the square of their number. */
const MOST = 500

/** What an element wears, by the names of `worn.ts`: its corners are its "radius". */
export function styleOf({ worn: { looks, dresses } }: Remembered, mark: string): Dress['style'] {
  const look = looks[mark]
  return (look && dresses[look.dress]?.style) ?? {}
}
/** Whether somebody sees this line of a box. One that is clear only takes up room. */
export const isSeen = (line: string | undefined): boolean => line !== undefined && !line.endsWith(' transparent')

/** The first screens of a drawing, or all of a poster. */
function screensOf({ frame, long }: Remembered): { readonly width: number; readonly screen: number; readonly deep: number } {
  const { width, height: screen } = readFrame(frame)!
  return { width, screen, deep: Math.min(long, SCREENS * screen) }
}

/** How many letters each element has of its own, for those that have any. */
export const lettersIn = ({ nodes, worn: { looks } }: Remembered): readonly { readonly node: Placed; readonly letters: number }[] =>
  nodes.flatMap(node => { const letters = (looks[node.mark]?.words ?? node.words).length; return letters ? [{ node, letters }] : [] })

/** The size that most letters have, in whole px. */
export function sizeOfText(drawing: Remembered): number | undefined {
  const sizes = new Map<number, number>()
  for (const { node, letters } of lettersIn(drawing)) { const px = Math.round(node.size); sizes.set(px, (sizes.get(px) ?? 0) + letters) }
  const most = Math.max(...sizes.values())
  return sizes.entries().find(([, letters]) => letters === most)?.[0]
}

/** By the mark of the element that holds a block of words, all that have words in it. */
function blocksOf({ nodes, worn: { looks }, lined }: Remembered): ReadonlyMap<string | undefined, readonly Placed[]> {
  const bare = Object.entries(looks).flatMap(([mark, look]) => (look.bare ? [[mark, look.bare.within] as const] : []))
  const within = new Map([...bare, ...nodes.map(n => [n.mark, n.within] as const)])
  const holder = (mark: string): string | undefined => {
    const met = new Set<string>()
    for (let at: string | undefined = mark; at !== undefined && !met.has(at); at = within.get(at)) { if (lined[at]) return at; met.add(at) }
    return undefined
  }
  return Map.groupBy(nodes.filter(n => n.words), n => holder(n.mark))
}

export function thingsIn(drawing: Remembered): Things {
  const { nodes, lined } = drawing, { width, screen, deep } = screensOf(drawing)
  const blocks = blocksOf(drawing), text = sizeOfText(drawing) ?? Infinity, all: Thing[] = []
  const put = (kind: Kind, mark: string, at: Rect, letters?: Letters) => {
    const x = Math.max(0, at.x), y = Math.max(0, at.y)
    const seen = { x: x / width, y: y / screen, w: (Math.min(width, at.x + at.w) - x) / width, h: (Math.min(deep, at.y + at.h) - y) / screen }
    if (seen.w <= 0 || seen.h <= 0 || (!letters && seen.w * seen.h >= PAGE)) return
    all.push({ kind, mark, at, seen, weight: Math.sqrt(seen.w * seen.h), ...(letters ? { letters } : {}) })
  }
  for (const node of nodes) {
    const { mark, tag, x, y, w, h, fill, behind } = node
    const style = styleOf(drawing, mark), isPicture = PICTURES.has(tag), words = lined[mark]
    if (isPicture || behind === 'picture') put('picture', mark, { x, y, w, h })
    else if (style['display'] !== 'inline' && (behind || fill || isSeen(style['border']) || style['box-shadow'])) put('box', mark, { x, y, w, h })
    // Of what is written in a picture nobody knows here where it stands, so it is a part of the picture.
    if (!words || isPicture) continue
    const own = blocks.get(mark) ?? [], first = own[0] ?? node, { size, family } = own.reduce((most, n) => (n.size > most.size ? n : most), first)
    // The lines tell how far the words reach across, and the box how far down.
    put(size >= HEADING * text ? 'heading' : 'words', mark, { x: words.x, y, w: Math.max(1, words.right - words.x), h }, { size, family, centred: /center$/.test(words.align), says: first.reads || first.words })
  }
  const title = all.filter((t): t is Words => t.letters !== undefined && t.at.y < screen).reduce<Words | undefined>((most, t) => (most && most.letters.size >= t.letters.size ? most : t), undefined)
  const heaviest = all.toSorted((a, b) => b.weight - a.weight).slice(0, MOST)
  return { all: heaviest, weight: heaviest.reduce((sum, t) => sum + t.weight, 0), title, width, screen }
}
