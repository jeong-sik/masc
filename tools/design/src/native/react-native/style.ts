// What a node wears and how it takes its room, as styles of React Native. They
// are close to those of CSS, but a view there is a column, does not get smaller
// by itself, and has no grid.
import type { Hex } from '../../colour.ts'
import { number } from '../code.ts'
import { spelledOut } from '../grounds.ts'
import type { Across, Along, Edge, Look, Node, Paint, Part, Sides, Size, Stop, Words } from '../screen.ts'
import { Live, type Style, type Value } from './code.ts'

export type Ink = (colour: Hex) => Value
/** What a view stands in, and by what that sets it across. `hugs` is a column that is only as high as what it holds. The outer view of a component is on its `own`: nobody knows what that stands in. */
export interface Place { readonly in: 'row' | 'column' | 'free' | 'own'; readonly across: Across; readonly hugs: boolean }

const ENDS: Readonly<Record<string, string>> = { start: 'flex-start', end: 'flex-end', between: 'space-between', around: 'space-around', evenly: 'space-evenly' }
export const said = (word: Across | Along): string => ENDS[word] ?? word
const shareOf = ({ of, by }: Part): Value => (by ? new Live(`share(${by.takes}, ${number(by.of)})`) : `${Math.round(of * 10000) / 100}%`)
/** A line of Chinese, Japanese or Korean ends between any two letters, where its author does not keep the words whole. */
const ANYWHERE = /[\u2e80-\u9fff\uac00-\ud7a3]./u
const isOneWord = ({ runs, byWord }: Words): boolean => { const text = runs.map(run => run.text).join('').trim(); return !/[\s-]/.test(text) && (byWord || !ANYWHERE.test(text)) }
/** What stands in a slot can be anything. */
const isStill = (node: Node): boolean => node.is === 'words' ? node.straight || isOneWord(node) : node.is === 'row' || node.is === 'column' ? node.kids.every(isStill) : node.is !== 'slot'

export function roomOf(node: Node, place: Place): Style {
  const { width, height, least, most, ratio, self, apart, pushes } = node, sits = self ?? place.across, isRow = place.in === 'row', isAlone = place.in === 'free' || place.in === 'own'
  // Where the room beside it is free. A column does not make a view as wide as itself that has an auto margin.
  const aside = place.in === 'column' && (pushes.left || pushes.right) ? pushes.left && pushes.right ? 'center' : pushes.left ? 'flex-end' : 'flex-start' : undefined
  // Yoga leaves out the room above and below what is stretched when it makes its height of its ratio.
  const isRoomLost = place.in === 'column' && ratio !== undefined && (apart.top !== 0 || apart.bottom !== 0) && !apart.left && !apart.right
  const one = (side: 'width' | 'height', size: Size): Style => {
    const along = !isAlone && isRow === (side === 'width')
    switch (size.is) {
      case 'fixed': return { [side]: size.px, ...(size.gives ? { flexShrink: 1 } : {}) }
      case 'part': return { [side]: shareOf(size), ...(size.gives ? { flexShrink: 1 } : {}) }
      // What holds words that go on in the next line gives way to the others.
      case 'hug': return along ? (isRow && !isStill(node) ? { flexShrink: 1 } : {}) : !isAlone && sits === 'stretch' ? { alignSelf: 'flex-start' } : {}
      case 'fill': {
        if (!along && (aside || isRoomLost) && side === 'width') return { width: '100%' }
        if (!along) return isAlone || sits === 'stretch' ? {} : { alignSelf: 'stretch' }
        const from = size.from === undefined ? 0 : size.from === 'content' ? 'auto' : typeof size.from === 'number' ? size.from : shareOf(size.from)
        return place.hugs && !isRow ? { flexGrow: size.share } : from === 0 ? { flex: size.share } : { flexGrow: size.share, flexShrink: 1, flexBasis: from }
      }
    }
  }
  const room: Style = { ...one('width', width), ...one('height', height), ...(aside ? { alignSelf: aside } : {}) }, ends = self === undefined || 'alignSelf' in room ? {} : { alignSelf: said(self) }
  const margin = (side: 'Top' | 'Right' | 'Bottom' | 'Left'): Style => { const key = side.toLowerCase() as keyof Sides; return pushes[key] ? (aside && (key === 'left' || key === 'right') ? {} : { [`margin${side}`]: 'auto' }) : apart[key] ? { [`margin${side}`]: apart[key] } : {} }
  return {
    ...room, ...ends, ...(least.width === undefined ? {} : { minWidth: least.width }), ...(least.height === undefined ? {} : { minHeight: least.height }), ...(most.width === undefined ? {} : { maxWidth: most.width }), ...(most.height === undefined ? {} : { maxHeight: most.height }),
    ...(ratio === undefined ? {} : { aspectRatio: ratio }), ...margin('Top'), ...margin('Right'), ...margin('Bottom'), ...margin('Left'),
  }
}

/** A border has room of its own there, so what a node keeps free inside is told without it. */
export function padded({ pad, look: { edges } }: Pick<Node, 'pad' | 'look'>): Style {
  const [top, right, bottom, left] = (['top', 'right', 'bottom', 'left'] as const).map(side => Math.max(0, pad[side] - (edges[side]?.width ?? 0))) as [number, number, number, number]
  if (top === bottom && left === right) return top === left ? (top ? { padding: top } : {}) : { ...(left ? { paddingHorizontal: left } : {}), ...(top ? { paddingVertical: top } : {}) }
  return { ...(left === right ? (left ? { paddingHorizontal: left } : {}) : { ...(left ? { paddingLeft: left } : {}), ...(right ? { paddingRight: right } : {}) }), ...(top === bottom ? (top ? { paddingVertical: top } : {}) : { ...(top ? { paddingTop: top } : {}), ...(bottom ? { paddingBottom: bottom } : {}) }) }
}

const percent = (n: number) => `${Math.round(n * 1000) / 10}%`
/** Whether it has the same line all around. */
export const isEven = (edges: Look['edges']): boolean => { const all = Object.values(edges), first = all[0]; return all.length === 4 && all.every(({ width, colour, dashed }) => width === first!.width && colour === first!.colour && dashed === first!.dashed) }
const rampOf = (stops: readonly Stop[]): string => spelledOut(stops).map(({ colour, at }) => `${colour} ${percent(at)}`).join(', ')
/** None for what is a view of its own there: a picture, and a gradient that comes again. */
export const gradientOf = (paint: Paint): string | undefined =>
  (paint.is === 'linear' && paint.every === undefined ? `linear-gradient(${Math.round(paint.angle * 100) / 100}deg, ${rampOf(paint.stops)})`
    : paint.is === 'radial' ? `radial-gradient(${paint.circle ? 'circle' : 'ellipse'} farthest-corner at ${percent(paint.x)} ${percent(paint.y)}, ${rampOf(paint.stops)})` : undefined)

export function wornBy({ ground, edges, corners, shades, opacity, cuts, turn }: Look, ink: Ink): Style {
  const [a, b, c, d] = corners, sides = Object.entries(edges) as readonly (readonly [string, Edge])[], first = sides[0]?.[1], colour = ground.findLast(one => one.is === 'colour'), images = ground.flatMap(one => gradientOf(one) ?? [])
  const same = isEven(edges), cap = (side: string) => side[0]!.toUpperCase() + side.slice(1)
  return {
    ...(colour?.is === 'colour' ? { backgroundColor: ink(colour.colour) } : {}), ...(images.length ? { backgroundImage: images.join(', ') } : {}),
    ...(same ? { borderWidth: first!.width, borderColor: ink(first!.colour) } : Object.fromEntries(sides.flatMap(([side, e]) => [[`border${cap(side)}Width`, e.width], [`border${cap(side)}Color`, ink(e.colour)]]))), ...(sides.some(([, e]) => e.dashed) ? { borderStyle: 'dashed' } : {}),
    ...(a || b || c || d ? (a === b && b === c && c === d ? { borderRadius: a } : { ...(a ? { borderTopLeftRadius: a } : {}), ...(b ? { borderTopRightRadius: b } : {}), ...(c ? { borderBottomRightRadius: c } : {}), ...(d ? { borderBottomLeftRadius: d } : {}) }) : {}),
    ...(shades.length ? { boxShadow: shades.map(s => `${s.inside ? 'inset ' : ''}${s.x}px ${s.y}px ${s.blur}px ${s.spread}px ${s.colour}`).join(', ') } : {}), ...(opacity < 1 ? { opacity } : {}), ...(cuts ? { overflow: 'hidden' } : {}),
    ...(turn ? {
      transform: [...(turn.x ? [{ translateX: turn.x }] : []), ...(turn.y ? [{ translateY: turn.y }] : []), ...(turn.degrees ? [{ rotate: `${turn.degrees}deg` }] : []), ...(turn.scale === 1 ? [] : [{ scale: turn.scale }])],
      ...(turn.about.x === 0.5 && turn.about.y === 0.5 ? {} : { transformOrigin: `${percent(turn.about.x)} ${percent(turn.about.y)}` }),
    } : {}),
  }
}
