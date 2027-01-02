// What is read from a screen, and made of it. Its words are in screen-types.ts.
import type { Area, Free, Hex, Look, Node, Placed, Run, Screen, Sides, Size, Stack, Use } from './screen-types.ts'

export type * from './screen-types.ts'

/** How high a line of them is. */
export const leadOf = (runs: readonly Run[]): number => Math.max(0, ...runs.map(run => run.type.lead))

/** As wide as the narrowest phone. */
export const NARROWEST = 320
export const NOWHERE: Sides = { top: 0, right: 0, bottom: 0, left: 0 }
export const HUGS: Size = { is: 'hug' }, FILLS: Size = { is: 'fill', share: 1 }, FILLS_FROM_CONTENT: Size = { is: 'fill', share: 1, from: 'content' }
export const BARE: Look = { ground: [], edges: {}, corners: [0, 0, 0, 0], shades: [], opacity: 1, cuts: false }
export const isBare = ({ ground, edges, corners, shades, opacity, cuts, turn }: Look): boolean =>
  !ground.length && !Object.keys(edges).length && corners.every(r => !r) && !shades.length && opacity === 1 && !cuts && !turn

/** What a node is where nothing was asked of it. */
export const PLAINLY = { least: {}, most: {}, apart: NOWHERE, pushes: {}, look: BARE, pad: NOWHERE, means: {}, over: [], under: [] } as const
export const isStack = (node: Node): node is Stack => node.is === 'row' || node.is === 'column'
type Own<N> = N extends Node ? Omit<N, keyof Placed> : never
/** What a kind of node has beside what all of them have. */
export type Inner = Own<Node>
export const ownOf = (node: Node): Inner => { const { mark, called, at, width, height, least, most, ratio, apart, pushes, self, look, pad, means, over, under, through, use, instead, ...own } = node; return own }
export const EMPTY: Own<Stack> = { is: 'column', gap: 0, along: 'start', across: 'stretch', scrolls: false, kids: [] }

const kidsOf = (node: Node): readonly Node[] => (isStack(node) ? node.kids : node.is === 'grid' ? node.cells.map(cell => cell.node) : [])
export const heldBy = (node: Node): readonly Node[] => [...kidsOf(node), ...node.under.map(one => one.node), ...node.over.map(one => one.node), ...(node.instead ? [node.instead.node] : [])]
/** A node with all that it holds, all that stands on it, and what can stand in its place. */
export const nodesIn = (node: Node): readonly Node[] => [node, ...heldBy(node).flatMap(nodesIn)]
export const nodesOf = ({ body, under, over }: Screen): readonly Node[] => [body, ...[...under, ...over].map(one => one.node)].flatMap(nodesIn)
const freed = (all: readonly Free[], turn: (node: Node) => Node): readonly Free[] => all.map(one => ({ ...one, node: turn(one.node) }))
const given = (use: Use, turn: (node: Node) => Node): Use => (use.gives ? { ...use, gives: Object.fromEntries(Object.entries(use.gives).map(([name, gift]) => [name, gift.is === 'nodes' ? { ...gift, nodes: gift.nodes.map(turn) } : gift])) } : use)
/** The node with each that it holds turned into another. */
export const withEach = (node: Node, turn: (node: Node) => Node): Node => ({
  ...node, over: freed(node.over, turn), under: freed(node.under, turn), ...(node.use ? { use: given(node.use, turn) } : {}), ...(node.instead ? { instead: { ...node.instead, node: turn(node.instead.node) } } : {}),
  ...(node.is === 'row' || node.is === 'column' ? { kids: node.kids.map(turn) } : node.is === 'grid' ? { cells: node.cells.map(cell => ({ ...cell, node: turn(cell.node) })) } : {}),
} as Node)
/** What stands there, and what can stand in its place. */
export const waysOf = (node: Node): readonly Node[] => [node, ...(node.instead ? [node.instead.node] : [])]
/** What is done to a node because of where it stands is done to what can stand in its place as well. */
export const eitherWay = (node: Node, turn: (node: Node) => Node): Node => { const { instead, ...only } = node, made = turn(only as Node); return instead ? { ...made, instead: { ...instead, node: turn(instead.node) } } : made }
export const turned = (screen: Screen, turn: (node: Node) => Node): Screen => ({ ...screen, body: turn(screen.body), over: freed(screen.over, turn), under: freed(screen.under, turn), components: screen.components.map(one => ({ ...one, body: turn(one.body) })) })

const NEARLY = 0.5
const OPAQUE = /^#[\da-f]{6}$/
/** The colour that a page ends in, from one side to the other. */
export function endOf(node: Node, page: Area): Hex | undefined {
  const { at, look: { ground: [top], corners: [, , right, left] } } = node
  if (!at || at.x > page.x + NEARLY || at.x + at.w < page.x + page.w - NEARLY || at.y + at.h < page.y + page.h - NEARLY) return undefined
  for (const kid of kidsOf(node).toReversed()) { const found = endOf(kid, page); if (found) return found }
  return top?.is === 'colour' && OPAQUE.test(top.colour) && !right && !left ? top.colour : undefined
}
