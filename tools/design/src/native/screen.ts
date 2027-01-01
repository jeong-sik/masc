// A screen as a tree that says how it is laid out and not only where things
// came to lie, in words that every toolkit has: rows and columns, what hugs and
// what fills. It is what the code for each of them is written from, and goes out
// as screen.json for whoever writes for one that is not among them.
import type { Hex } from '../colour.ts'
import type { Area } from '../eyes/layout.ts'

/** How much of a side something takes. */
export type Size =
  | { readonly is: 'hug' }
  /** One that `gives` gets narrower where a row has less room than all of them ask for. */
  | { readonly is: 'fixed'; readonly px: number; readonly gives?: true }
  /** All that there is. In a row or a column it is what the others leave, shared by these numbers. `from` is what it has before that, and is never less than what it keeps free inside. */
  | { readonly is: 'fill'; readonly share: number; readonly from?: 'content' | number | Part }
  | Part
/** So much of what holds it, from 0 to 1, and so many px more or less than that. `gives` is as for one that is fixed. */
export interface Part { readonly is: 'part'; readonly of: number; readonly and?: number; readonly gives?: true; /** In a component, the number that says it. */ readonly by?: Share }
/** What somebody gives a component under that name, as a share of `of`. */
export interface Share { readonly takes: string; readonly of: number }
/** Words of a component: its own letters, and what somebody gives it under a name. */
export type Made = readonly (string | { readonly takes: string })[]

export interface Sides { readonly top: number; readonly right: number; readonly bottom: number; readonly left: number }
export type End = 'start' | 'center' | 'end'
export type Across = End | 'stretch' | 'baseline'
export type Along = End | 'between' | 'around' | 'evenly'

export interface Stop { readonly at: number; readonly colour: Hex }
export type Paint =
  | { readonly is: 'colour'; readonly colour: Hex }
  /** `angle` is in degrees as CSS has it: 0 goes up, 90 to the right. A stop is at a share of the way, or of the piece that `every` so many px comes again. */
  | { readonly is: 'linear'; readonly angle: number; readonly stops: readonly Stop[]; readonly every?: number }
  /** From a point as far as the farthest corner, as wide for its height as the box unless it is a circle. */
  | { readonly is: 'radial'; readonly x: number; readonly y: number; readonly stops: readonly Stop[]; readonly circle?: true }
  | { readonly is: 'picture'; readonly picture: string; readonly fit: Fit }
  /** The same piece again to the side, below, or both, one of them so far from the corner. A picture without a size is as large as its `file`. */
  | { readonly is: 'tiles'; readonly of: Paint; readonly size?: { readonly width: Size; readonly height: Size }; readonly file?: { readonly w: number; readonly h: number }; readonly x: number; readonly y: number; readonly across: boolean; readonly down: boolean }
export type Fit = 'cover' | 'contain' | 'fill' | 'none'

export interface Edge { readonly width: number; readonly colour: Hex; readonly dashed: boolean }
export interface Edges { readonly top?: Edge; readonly right?: Edge; readonly bottom?: Edge; readonly left?: Edge }
/** From the top left on, as a clock goes. */
export type Corners = readonly [number, number, number, number]
/** `blur` as CSS has it, which is twice the standard deviation. */
export interface Shade { readonly x: number; readonly y: number; readonly blur: number; readonly spread: number; readonly colour: Hex; readonly inside: boolean }
/** What is done to something once it is laid out. `x` and `y` of `about` are shares of its box. */
export interface Turn { readonly degrees: number; readonly scale: number; readonly x: number; readonly y: number; readonly about: { readonly x: number; readonly y: number } }

export interface Look {
  /** The first one lies on top. */
  readonly ground: readonly Paint[]
  readonly edges: Edges
  readonly corners: Corners
  readonly shades: readonly Shade[]
  readonly opacity: number
  /** What is inside it ends at its edge. */
  readonly cuts: boolean
  readonly turn?: Turn
}

/** How words are set. `size`, `lead` and `tracking` are in px. */
export interface Type {
  readonly families: readonly string[]
  readonly size: number
  readonly weight: number
  /** How wide its letters are drawn, for one of the usual width. */
  readonly stretch: number
  readonly italic: boolean
  readonly lead: number
  readonly tracking: number
  readonly ink: Hex
  /** A line under them or through them, in their own colour where it has no `ink`. */
  readonly lined: { readonly is: 'under' | 'through'; readonly ink?: Hex } | undefined
  /** Every digit is as wide as the others. */
  readonly even: boolean
  /** The size that its letters are drawn for, where the font draws them in another way for each and this is not the one that most words have. */
  readonly drawnFor?: number
}
export interface Run {
  readonly text: string
  readonly type: Type
  /** Where it leads. */
  readonly to?: string
  readonly ground?: Hex
  /** So many px above the line of the others, or below it. */
  readonly raised?: number
  /** In a component, what it is made of. `text` is what stood there at one of its places. */
  readonly made?: Made
  /** In a component, the other fonts that some of what it is given is in, in the order in which they are asked for a letter. */
  readonly also?: readonly Type[]
  /** Every letter that a component is given there at any of its places. They go once the fonts are known. */
  readonly letters?: string
}

/** How high a line of them is. */
export const leadOf = (runs: readonly Run[]): number => Math.max(0, ...runs.map(run => run.type.lead))

/** What something is, for whoever does not see it. */
export interface Means {
  readonly heading?: number
  readonly button?: true
  readonly link?: string
  readonly label?: string
  /** The label says all that it holds, so nothing of that is told by itself. */
  readonly whole?: true
  /** How far something is, from 0 to 1. */
  readonly done?: number
  /** It only decorates. */
  readonly silent?: true
  /** It is there to press or to fill in, and nobody can do that now. */
  readonly disabled?: true
  /** In a component, what `label` is made of, what says `done`, and what a tap does. */
  readonly made?: Made
  readonly by?: Share
  readonly does?: string
}

export interface Bounds { readonly width?: number; readonly height?: number }
export interface Placed {
  /** The mark of the element that it was. None for one that the tree needs and the page has not. */
  readonly mark?: string
  /** What its author called it, for a name in code. */
  readonly called?: string
  /** Where it lay on this frame, without what turns it. */
  readonly at?: Area
  readonly width: Size
  readonly height: Size
  readonly least: Bounds
  readonly most: Bounds
  /** Its width for one of height, where one of them follows from the other. */
  readonly ratio?: number
  /** What it keeps free around itself, and at which of its sides it takes all that is left. */
  readonly apart: Sides
  readonly pushes: { readonly top?: true; readonly right?: true; readonly bottom?: true; readonly left?: true }
  /** Across the row or column that it stands in, where it differs from its siblings. */
  readonly self?: Across
  readonly look: Look
  /** What it keeps free inside, with the width of its edges. */
  readonly pad: Sides
  readonly means: Means
  /** What stands on it, and what stands behind what it holds, out of the row or the column. */
  readonly over: readonly Free[]
  readonly under: readonly Free[]
  /** Whoever touches it touches what lies behind it. So it is with `all` that it holds too, or only with it `itself`. What takes the touch in one of these says `nothing`. */
  readonly through?: 'all' | 'itself' | 'nothing'
  /** The part of the design that stands here. */
  readonly use?: Use
}
/** A part of the design at one of its places. `at` is the mark of the element that names it. Where it `is` a component, that draws the same with what it `gives`. */
export interface Use { readonly part: string; readonly at: string; readonly is?: string; readonly gives?: Readonly<Record<string, Gift>> }
/** What a place gives a component. In another component, `made` and `by` say what of it that one was given itself. */
export type Gift =
  | { readonly is: 'words'; readonly text: string; readonly made?: Made }
  | { readonly is: 'number'; readonly number: number; readonly by?: Share }
  /** What is in a field to begin with, and what that is called there. `among` is as a field has it. In another component, `keeps` is the name under which that one has it. */
  | { readonly is: 'state'; readonly text: string; readonly on: boolean; readonly called?: string; readonly among?: string; readonly keeps?: string }
  | { readonly is: 'nodes'; readonly nodes: readonly Node[] }
  /** Only in another component: what that one is given for a tap. */
  | { readonly is: 'action'; readonly does: string }
/** Something that stands at the edges of what it lies on. `held` stays on the screen while the page moves. What `opens` is only there while what it lies on is open, and then it lies over all that comes after that. */
export interface Free { readonly from: { readonly top?: Inset; readonly right?: Inset; readonly bottom?: Inset; readonly left?: Inset }; readonly held: boolean; readonly opens?: true; readonly node: Node }
/** So far in px, or in parts of that side of what it lies on `and` so many px more. */
export type Inset = { readonly px: number } | { readonly part: number; readonly and?: number }

export type Track = Size
/** How high a row is. One that hugs is as high as what stands in it. Those that fill share the height of the grid, and where that hugs they are as high for their shares as the one that needs most. None but a fixed one is lower than `least`. */
export type Row = Size & { readonly least?: number }
export interface Cell { readonly column: number; readonly row: number; readonly across: number; readonly down: number; readonly x: Across; readonly y: Across; readonly node: Node }

export type Stack = Placed & {
  readonly is: 'row' | 'column'; readonly gap: number; readonly along: Along; readonly across: Across
  /** What finds no room goes on in the next line, so far below. */
  readonly wraps?: number
  /** It is as wide as what holds it, and what it holds goes on to the side, where somebody drags it in. */
  readonly scrolls: boolean
  /** Its first thing opens and closes the others, and what `opens` of those that stand on it. All of them lie as they do once it is open. */
  readonly folds?: 'open' | 'closed'
  readonly kids: readonly Node[]
}
/** `came` is how wide each column was on this frame. Without `rows` all of them hug. A grid that is higher than they are together gives them what is left, as far as none has a share of it. */
export type Grid = Placed & { readonly is: 'grid'; readonly columns: readonly Track[]; readonly came: readonly number[]; readonly rows?: readonly Row[]; readonly gapX: number; readonly gapY: number; readonly cells: readonly Cell[] }
export type Words = Placed & {
  readonly is: 'words'; readonly runs: readonly Run[]; readonly align: End; readonly rows: number
  /** How wide the lines came out on this frame. */
  readonly wide: number
  /** It stays in one line, however long that gets. */
  readonly straight: boolean
  /** Its lines are about as long as each other: as short as they can be without one more. */
  readonly balanced?: true
  readonly mostRows?: number
  /** A line ends only between words, also in Korean. */
  readonly byWord: boolean
  /** Where they stand in a box that is higher than they are, unless that is its top. */
  readonly down?: Exclude<End, 'start'>
}
export type Picture = Placed & { readonly is: 'picture'; readonly picture: string | undefined; readonly fit: Fit }
export type Drawing = Placed & { readonly is: 'drawing'; readonly svg: string }
/** `choice` is a list that opens where somebody touches it, and closes once they chose. */
export type FieldKind = 'text' | 'long text' | 'password' | 'choice' | 'check' | 'one of' | 'range' | 'other'
/** Something that a list offers. `made` is what that is made of in a component. */
export interface Offer { readonly text: string; readonly made?: Made }
export type Field = Placed & { readonly is: 'field'; readonly kind: FieldKind; readonly type: Type; readonly value: string; readonly hint: string; readonly hintInk: Hex; readonly on: boolean; /** Of all fields that have the same here one is on at a time, and `value` is what this one is called among them. */ readonly among?: string; /** What a slider goes from and to. */ readonly ends?: readonly [from: number, to: number]; /** The colour of what is ticked, or drawn out so far, where it is not the one that a browser has for that. */ readonly accent?: Hex; /** In a component, the name under which whoever uses it keeps what is in it, and what `hint` is made of. */ readonly keeps?: string; readonly made?: Made; /** What a list offers, in its order. */ readonly offers?: readonly Offer[]; /** The other fonts that some of what a list says is in, and in a component every letter of that at any of its places, both as in a run. */ readonly also?: readonly Type[]; readonly letters?: string }
/** Where a component shows what stands in it at each of its places. */
export type Slot = Placed & { readonly is: 'slot'; readonly takes: string }
export type Node = Stack | Grid | Words | Picture | Drawing | Field | Slot

/** What whoever uses a component gives it. */
export type Taken =
  /** What it says where nobody gives it. `main` is what stands in it without a name. */
  | { readonly name: string; readonly is: 'words'; readonly otherwise?: string; readonly main?: true }
  | { readonly name: string; readonly is: 'nodes'; readonly main?: true }
  /** `whole` where none of its places gives a fraction. */
  | { readonly name: string; readonly is: 'number'; readonly whole: boolean; readonly otherwise?: number }
  | { readonly name: string; readonly is: 'state'; readonly of: FieldKind }
  | { readonly name: string; readonly is: 'action' }
/** A part of the design as one view with what changes from place to place taken out of it. */
export interface Component {
  readonly name: string
  readonly part: string
  /** What its author says of it. */
  readonly about: readonly string[]
  readonly takes: readonly Taken[]
  readonly body: Node
  /** The sides that it fills at some of its places, where it is only as large as what it holds at the others. */
  readonly fills: readonly ('width' | 'height')[]
}

export interface Screen {
  readonly frame: { readonly width: number; readonly height: number; readonly dark: boolean }
  readonly lang: string
  /** What shows where the page has nothing. */
  readonly ground: Hex
  /** The colour that the page ends in, where that is another. A phone has room below the end. */
  readonly ends?: Hex
  readonly body: Node
  /** What stands at the edges of the screen itself. */
  readonly over: readonly Free[]
  readonly under: readonly Free[]
  readonly components: readonly Component[]
}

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
export const ownOf = (node: Node): Inner => { const { mark, called, at, width, height, least, most, ratio, apart, pushes, self, look, pad, means, over, under, through, use, ...own } = node; return own }
export const EMPTY: Own<Stack> = { is: 'column', gap: 0, along: 'start', across: 'stretch', scrolls: false, kids: [] }

const kidsOf = (node: Node): readonly Node[] => (isStack(node) ? node.kids : node.is === 'grid' ? node.cells.map(cell => cell.node) : [])
export const heldBy = (node: Node): readonly Node[] => [...kidsOf(node), ...node.under.map(one => one.node), ...node.over.map(one => one.node)]
/** A node with all that it holds, and all that stands on it. */
export const nodesIn = (node: Node): readonly Node[] => [node, ...heldBy(node).flatMap(nodesIn)]
export const nodesOf = ({ body, under, over }: Screen): readonly Node[] => [body, ...[...under, ...over].map(one => one.node)].flatMap(nodesIn)
const freed = (all: readonly Free[], turn: (node: Node) => Node): readonly Free[] => all.map(one => ({ ...one, node: turn(one.node) }))
const given = (use: Use, turn: (node: Node) => Node): Use => (use.gives ? { ...use, gives: Object.fromEntries(Object.entries(use.gives).map(([name, gift]) => [name, gift.is === 'nodes' ? { ...gift, nodes: gift.nodes.map(turn) } : gift])) } : use)
/** The node with each that it holds turned into another. */
export const withEach = (node: Node, turn: (node: Node) => Node): Node => ({
  ...node, over: freed(node.over, turn), under: freed(node.under, turn), ...(node.use ? { use: given(node.use, turn) } : {}),
  ...(node.is === 'row' || node.is === 'column' ? { kids: node.kids.map(turn) } : node.is === 'grid' ? { cells: node.cells.map(cell => ({ ...cell, node: turn(cell.node) })) } : {}),
} as Node)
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
