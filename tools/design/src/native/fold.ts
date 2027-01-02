// Takes out what a page needs and a toolkit does not: a box around one thing
// that shows nothing, and room between things that is the same everywhere.
import { tenth } from './areas.ts'
import { eitherWay, HUGS, isBare, isStack, leadOf, type Node, PLAINLY, type Screen, type Sides, type Stack, turned, waysOf, withEach, type Words } from './screen.ts'

export const add = (a: Sides, b: Sides): Sides => ({ top: a.top + b.top, right: a.right + b.right, bottom: a.bottom + b.bottom, left: a.left + b.left })
const isNone = (all: object): boolean => !Object.keys(all).length

const hasNoRoom = ({ top, right, bottom, left }: Sides): boolean => !top && !right && !bottom && !left
/** The place of the part that an element belongs to, by its mark. `e5/e3` is in the part of e5. */
const placeOf = (mark: string): string => mark.slice(0, Math.max(0, mark.lastIndexOf('/')))
/** What it holds was given to the part that it is of. A part belongs to what names it, whatever is left of it. */
function isGiven(kid: Node, { mark = '', use }: Node): boolean {
  const at = use?.at ?? placeOf(mark), its = kid.use?.at ?? kid.mark
  return at !== '' && its !== undefined && !its.startsWith(`${at}/`)
}
/** One of them is of a part and the other is not, and what a part keeps free inside is no room around it. */
const isParted = (node: Node, kid: Node): boolean => isGiven(kid, node) || (kid.use ? node.use !== undefined || !isNone(node.means) : node.use !== undefined && !(hasNoRoom(node.pad) && hasNoRoom(kid.apart)))
/** What stands around one thing and gives it nothing but room. */
function onlyIn(node: Node): Node | undefined {
  if (!isStack(node) || node.kids.length !== 1 || node.scrolls || !isBare(node.look) || node.over.length || node.under.length || node.ratio !== undefined || !isNone(node.least) || !isNone(node.most)) return undefined
  const [kid] = node.kids as readonly [Node], meansBoth = !isNone(node.means) && !isNone(kid.means)
  if (isParted(node, kid)) return undefined
  if (meansBoth || !isNone(kid.pushes) || kid.self !== undefined || kid.apart.top < 0 || kid.apart.left < 0) return undefined
  // Both are as wide as there is room, or as what is inside, and as high as that.
  const isWide = node.width.is === 'fill' ? kid.width.is === 'fill' && kid.most.width === undefined : node.width.is === 'hug' && kid.width.is === 'hug'
  return isWide && node.height.is === 'hug' && kid.height.is === 'hug' && (node.is === 'column' ? node.across === 'stretch' || kid.width.is === 'hug' : kid.width.is === 'fill' || node.along === 'start') && (!kid.instead || onlyIn({ ...node, kids: [kid.instead.node] })) ? kid : undefined
}
/** It takes the place that the box around it had. */
const unboxed = (node: Node, kid: Node): Node => {
  const { mark = node.mark, called = node.called, use = node.use } = kid, { self, ...rest } = kid
  // What goes through the box around it reaches what is inside, and nothing else does.
  const through = node.through === undefined || node.through === 'itself' ? kid.through ?? node.through : node.through
  return { ...rest, ...(mark === undefined ? {} : { mark }), ...(called === undefined ? {} : { called }), ...(use === undefined ? {} : { use }), ...(through === undefined ? {} : { through }), width: node.width, apart: add(add(node.apart, node.pad), kid.apart), pushes: node.pushes, ...(node.self === undefined ? {} : { self: node.self }), ...(node.instead ? { instead: node.instead } : {}), means: isNone(kid.means) ? node.means : kid.means } as Node
}

/** The same room before every thing but the first is the room between them. That of something that a part was given is its own. */
function evened(node: Stack): Stack {
  const { kids, is, gap } = node, side = is === 'row' ? 'left' : 'top', [, second] = kids
  const more = second?.apart[side] ?? 0
  if (!more || gap + more < 0 || node.wraps !== undefined || kids.slice(1).flatMap(waysOf).some(kid => Math.abs(kid.apart[side] - more) > 0.05 || kid.pushes[side] || isGiven(kid, node))) return node
  return { ...node, gap: tenth(gap + more), kids: kids.map((kid, i) => (i ? eitherWay(kid, one => ({ ...one, apart: { ...one.apart, [side]: 0 } })) : kid)) }
}

/** Letters in a line that has no height stand around the middle of it. No toolkit has such a line, but each has such a box. */
function centred({ runs, align, rows, wide, straight, byWord, mostRows, ...placed }: Words): Stack {
  const letters: Words = { ...PLAINLY, ...(placed.at ? { at: placed.at } : {}), width: placed.width.is === 'hug' ? HUGS : { is: 'fill', share: 1 }, height: HUGS, is: 'words', runs: runs.map(run => ({ ...run, type: { ...run.type, lead: Math.round(run.type.size * 1.2) } })), align, rows, wide, straight, byWord, ...(mostRows === undefined ? {} : { mostRows }) }
  return { ...placed, is: 'column', height: { is: 'fixed', px: placed.pad.top + placed.pad.bottom }, gap: 0, along: 'center', across: 'stretch', scrolls: false, kids: [letters] }
}

function foldedIn(node: Node): Node {
  const inside = withEach(node, foldedIn), kid = onlyIn(inside)
  return kid ? eitherWay(kid, one => unboxed(inside, one)) : isStack(inside) ? evened(inside) : inside.is === 'words' && !leadOf(inside.runs) ? centred(inside) : inside
}
export const folded = (screen: Screen): Screen => turned(screen, foldedIn)
