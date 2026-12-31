// What is around something, in as few widgets as say it. A Container can do all
// of that, and stands only where one of them alone is not enough.
import type { End, Sides } from '../screen.ts'
import { type Dart, has, isMade, made } from './code.ts'
import { insets, isApart } from './room.ts'

const DOWN = { start: 'top', center: 'center', end: 'bottom' } as const, ALONG = { start: 'Left', center: 'Center', end: 'Right' } as const
export const sideAt = (x: End, y: End): string => `Alignment.${x === 'center' && y === 'center' ? 'center' : DOWN[y] + ALONG[x]}`
/** Something at a side of all the room there is. `hugs` says where that room ends with the thing itself. */
export function alignedAt(x: End, y: End, child: Dart, hugs: { readonly wide?: boolean; readonly high?: boolean } = {}): Dart {
  const all = { widthFactor: hugs.wide && '1', heightFactor: hugs.high && '1', child }
  return x === 'center' && y === 'center' ? made('Center', all) : made('Align', { alignment: sideAt(x, y), ...all })
}

export interface Box {
  readonly width?: Dart | undefined
  readonly height?: Dart | undefined
  readonly limits?: Dart | undefined
  readonly padding?: Dart | undefined
  /** Where in it that stands which it holds. */
  readonly at?: readonly [x: End, y: End] | undefined
  /** What is beyond its edge is cut off, which has these corners. */
  readonly cuts?: boolean | undefined
  readonly corners?: Dart | undefined
  readonly behind?: Dart | undefined
  readonly above?: Dart | undefined
  readonly child?: Dart | undefined
}
/** The colour of something that has nothing else behind it. */
const colourIn = (behind: Dart | undefined): Dart | undefined => (isMade(behind, 'BoxDecoration') && behind.given.length === 1 && has(behind, 'color') ? behind.given[0]![1] : undefined)
const NOTHING = made('SizedBox.shrink', {})
export function boxed({ width, height, limits, padding, at, cuts, corners, behind, above, child }: Box): Dart {
  const some = Object.entries({ width, height, limits, padding, at, cuts: cuts || undefined, behind, above }).flatMap(([name, value]) => (value === undefined ? [] : [name])), isOnly = (...names: readonly string[]) => some.every(name => names.includes(name)), colour = colourIn(behind)
  if (!some.length) return child ?? NOTHING
  if (isOnly('width', 'height')) return made('SizedBox', { width, height, child })
  if (isOnly('padding')) return made('Padding', { padding, child })
  if (isOnly('at')) return alignedAt(at![0], at![1], child ?? NOTHING)
  if (isOnly('limits')) return made('ConstrainedBox', { constraints: limits, child })
  // A box around nothing takes all the room that it can get, unless it says how large it is.
  const held = child ?? (width !== undefined && height !== undefined ? undefined : NOTHING)
  if (isOnly('cuts')) return corners ? made('ClipRRect', { borderRadius: corners, child: held }) : made('ClipRect', { child: held })
  if (isOnly('behind') && colour) return made('ColoredBox', { color: colour, child: held })
  // The room that lines take is kept free by a Container alone.
  if (isOnly('behind') && isMade(behind, 'BoxDecoration') && !has(behind, 'border')) return made('DecoratedBox', { decoration: behind, child: held })
  return made('Container', {
    width, height, constraints: limits, padding, alignment: at && sideAt(at[0], at[1]), clipBehavior: cuts && 'Clip.antiAlias',
    ...(colour && !cuts ? { color: colour } : { decoration: behind ?? (cuts && made('BoxDecoration', { borderRadius: corners })) }), foregroundDecoration: above, child: held,
  })
}

/** Something with room around it, which a Container has by itself. */
export function apartBy(sides: Sides, one: Dart): Dart {
  if (!isApart(sides)) return one
  const isIn = Object.values(sides).some(n => n < 0)
  if (!isIn && isMade(one, 'Container')) return { ...one, given: [['margin', insets(sides)], ...one.given] }
  return made(isIn ? 'Closer' : 'Padding', { padding: insets(sides), child: one })
}
/** What it keeps free inside without the room that its lines take by themselves. A line around something that takes no room keeps nothing free. */
export const without = (pad: Sides, kept: Sides): Sides => ({ top: Math.max(0, pad.top - kept.top), right: Math.max(0, pad.right - kept.right), bottom: Math.max(0, pad.bottom - kept.bottom), left: Math.max(0, pad.left - kept.left) })
