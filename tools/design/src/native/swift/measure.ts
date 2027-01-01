// How much room things take in SwiftUI, as far as that changes how they are
// written.
import { type Across, NARROWEST, type Node, type Part, type Stack, type Words } from '../screen.ts'
import { begins, isFill, isOutlined, kidsOf } from '../seen.ts'

/** Where a view stands. */
export type Way = 'column' | 'row' | 'flex' | 'grid' | 'free'

/** It has words that took more than one line, so its width was not its own to choose. */
const isBroken = (node: Node): boolean => (node.is === 'words' ? node.rows > 1 && !node.straight : kidsOf(node).some(isBroken))
/** A line of it can end somewhere, and the rest go on in the next one. */
const hasBreak = (node: Words): boolean => /\s/.test(node.runs.map(run => run.text).join('').trim())
export const hasWords = (node: Node): boolean => node.is === 'words' || kidsOf(node).some(hasWords)

/** What it has before the room is shared. */
export const baseOf = ({ width, pad }: Node): 'content' | number | Part => { const from = isFill(width) ? width.from ?? 0 : 0; return typeof from === 'number' ? Math.max(from, pad.left + pad.right) : from }
/** An HStack gives the same as a browser where at most one thing gives way to the others, or all that do have the same before that. What stands in a slot can be anything. */
export const isShared = ({ kids, wraps, along }: Stack): boolean => {
  const grow = kids.flatMap(k => (isFill(k.width) ? [{ share: k.width.share, base: baseOf(k) }] : [])), [first] = grow, broken = kids.filter(k => !isFill(k.width) && k.width.is !== 'fixed' && isBroken(k))
  return wraps !== undefined || along === 'around' || kids.some(k => k.is === 'slot' || k.width.is === 'part' || (k.width.is === 'fixed' && k.width.gives)) || (grow.length > 1 && grow.some(g => g.share !== first!.share || typeof g.base !== 'number' || g.base !== first!.base)) || broken.length > 1 || (broken.length > 0 && grow.length > 0)
}

export interface Measures { readonly sticksOut: (node: Node, way: Way) => boolean; readonly isLoose: (node: Node, way: Way, across: Across) => boolean }
/** `width` is that of the screen on which it was seen. */
export function measuring(width: number): Measures {
  const leasts = new Map<Node, number>()
  /** What it holds, and it with its padding, cannot get narrower than this. */
  const leastIn = (node: Node): number => {
    const known = leasts.get(node), way = node.is === 'row' || node.is === 'grid' ? node.is : 'column', beside = (kid: Node) => leastOf(kid, way) + kid.apart.left + kid.apart.right, sum = (all: readonly number[], gap: number) => all.reduce((a, b) => a + b, 0) + gap * Math.max(0, all.length - 1)
    if (known !== undefined) return known
    const inside = node.is === 'words' ? (node.straight || !hasBreak(node) ? node.wide : 0)
      : node.is === 'row' && node.wraps === undefined ? (node.scrolls ? 0 : sum(node.kids.map(beside), node.gap))
      : node.is === 'row' || node.is === 'column' ? Math.max(0, ...node.kids.map(beside))
      : node.is === 'grid' ? sum(node.columns.map((track, i) => (track.is === 'fixed' ? track.px : Math.max(0, ...node.cells.filter(cell => cell.column === i && cell.across === 1).map(cell => beside(cell.node))))), node.gapX) : 0
    leasts.set(node, inside + node.pad.left + node.pad.right)
    return inside + node.pad.left + node.pad.right
  }
  const leastOf = (node: Node, way: Way): number => (node.width.is === 'fixed' ? (node.width.gives ? 0 : node.width.px) : sticksOut(node, way) ? 0 : Math.max(node.least.width ?? 0, node.width.is === 'hug' && !kidsOf(node).length ? node.at?.w ?? 0 : leastIn(node)))
  /** A browser leaves what stands in a column as wide as that, also where what it holds has to stick out, on this frame or on the narrowest phone. SwiftUI would make it, and all around it, wider.
   *  In a row or a grid it gets as wide as what it holds in a browser as well. Where a page keeps it from that, it came out narrower on this frame. */
  const sticksOut = (node: Node, way: Way): boolean => node.look.cuts || (node.width.is === 'fill' && node.at !== undefined && node.at.w * (way === 'column' || way === 'free' ? NARROWEST / width : 1) < leastIn(node) - 1)
  /** In a column whose things begin at one side, or in a cell, it is not seen whether this is as wide as that, so nothing is said of it. */
  const isLoose = (node: Node, way: Way, across: Across): boolean => {
    const { width, least, most, ratio, self } = node, isAtStart = way === 'grid' || (way === 'column' && begins(self ?? across))
    if (!isAtStart || !isFill(width) || least.width !== undefined || most.width !== undefined || ratio !== undefined || isOutlined(node) || sticksOut(node, way)) return false
    // It would end where a part of it does, and the next one that asks would get a part of that.
    if (kidsOf(node).some(kid => kid.width.is === 'part')) return false
    // What is spread over a row makes that as wide as it can get.
    return node.is === 'words' ? node.align === 'start' : node.is === 'column' ? begins(node.across) : node.is === 'row' ? (node.along === 'start' || (node.along === 'between' && node.kids.length > 1)) && !node.scrolls : false
  }
  return { sticksOut, isLoose }
}
