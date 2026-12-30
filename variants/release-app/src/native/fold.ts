// Takes out what a page needs and a toolkit does not: a box around one thing
// that shows nothing, and room between things that is the same everywhere.
import { HUGS, isBare, isStack, leadOf, type Node, PLAINLY, type Screen, type Sides, type Stack, turned, withEach, type Words } from './screen.ts'

const add = (a: Sides, b: Sides): Sides => ({ top: a.top + b.top, right: a.right + b.right, bottom: a.bottom + b.bottom, left: a.left + b.left })
const isNone = (all: object): boolean => !Object.keys(all).length
const tenth = (n: number) => Math.round(n * 10) / 10

/** What stands around one thing and gives it nothing but room. */
function onlyIn(node: Node): Node | undefined {
  if (!isStack(node) || node.kids.length !== 1 || node.scrolls || !isBare(node.look) || node.over.length || node.under.length || node.ratio !== undefined || !isNone(node.least) || !isNone(node.most)) return undefined
  const [kid] = node.kids as readonly [Node], meansBoth = !isNone(node.means) && !isNone(kid.means)
  if (meansBoth || !isNone(kid.pushes) || kid.self !== undefined || kid.apart.top < 0 || kid.apart.left < 0) return undefined
  // Both are as wide as there is room, or as what is inside, and as high as that.
  const isWide = node.width.is === 'fill' ? kid.width.is === 'fill' && kid.most.width === undefined : node.width.is === 'hug' && kid.width.is === 'hug'
  return isWide && node.height.is === 'hug' && kid.height.is === 'hug' && (node.is === 'column' ? node.across === 'stretch' || kid.width.is === 'hug' : kid.width.is === 'fill' || node.along === 'start') ? kid : undefined
}
/** It takes the place that the box around it had. */
const unboxed = (node: Node, kid: Node): Node => {
  const { mark = node.mark, called = node.called } = kid, { self, ...rest } = kid
  return { ...rest, ...(mark === undefined ? {} : { mark }), ...(called === undefined ? {} : { called }), width: node.width, apart: add(add(node.apart, node.pad), kid.apart), pushes: node.pushes, ...(node.self === undefined ? {} : { self: node.self }), means: isNone(kid.means) ? node.means : kid.means } as Node
}

/** The same room before every thing but the first is the room between them. */
function evened(node: Stack): Stack {
  const { kids, is, gap } = node, side = is === 'row' ? 'left' : 'top', [, second] = kids
  const more = second?.apart[side] ?? 0
  if (!more || gap + more < 0 || node.wraps !== undefined || kids.slice(1).some(kid => Math.abs(kid.apart[side] - more) > 0.05 || kid.pushes[side])) return node
  return { ...node, gap: tenth(gap + more), kids: kids.map((kid, i) => (i ? { ...kid, apart: { ...kid.apart, [side]: 0 } } : kid)) }
}

/** Letters in a line that has no height stand around the middle of it. No toolkit has such a line, but each has such a box. */
function centred({ runs, align, rows, wide, straight, byWord, mostRows, ...placed }: Words): Stack {
  const letters: Words = { ...PLAINLY, ...(placed.at ? { at: placed.at } : {}), width: placed.width.is === 'hug' ? HUGS : { is: 'fill', share: 1 }, height: HUGS, is: 'words', runs: runs.map(run => ({ ...run, type: { ...run.type, lead: Math.round(run.type.size * 1.2) } })), align, rows, wide, straight, byWord, ...(mostRows === undefined ? {} : { mostRows }) }
  return { ...placed, is: 'column', height: { is: 'fixed', px: placed.pad.top + placed.pad.bottom }, gap: 0, along: 'center', across: 'stretch', scrolls: false, kids: [letters] }
}

function foldedIn(node: Node): Node {
  const inside = withEach(node, foldedIn), kid = onlyIn(inside)
  return kid ? unboxed(inside, kid) : isStack(inside) ? evened(inside) : inside.is === 'words' && !leadOf(inside.runs) ? centred(inside) : inside
}
export const folded = (screen: Screen): Screen => turned(screen, foldedIn)
