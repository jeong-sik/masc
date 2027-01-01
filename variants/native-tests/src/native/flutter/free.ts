// Where something stands that is in no row and no column.
import type { Area } from '../../eyes/layout.ts'
import { fine } from '../code.ts'
import { pushedBy } from '../ends.ts'
import { canBreak } from '../rows.ts'
import { type End, FILLS, type Free, type Node, NOWHERE, type Sides } from '../screen.ts'
import { isFill } from '../seen.ts'
import { alignedAt } from './boxes.ts'
import { type Dart, made, px } from './code.ts'
import { fills, heldTo, partOf, type Place, type Said } from './room.ts'

const SIDES = ['left', 'top', 'right', 'bottom'] as const
type Edges = Partial<Record<(typeof SIDES)[number], number>>

/** Where it came to lie, or how large it says it is. */
export const areaOf = ({ at, width, height }: Node): Area | undefined => at ?? (width.is === 'fixed' && height.is === 'fixed' ? { x: 0, y: 0, w: width.px, h: height.px } : undefined)

/** `viewOf` writes the thing itself, and `nameOf` says what the code calls something that a component takes. `lines` are those around the box that it stands in. */
export function freely(viewOf: (node: Node, place: Place) => Dart, nameOf: (name: string) => string): (one: Free, lines?: Sides) => Dart {
  /** Where a part of a side says it. */
  const pinned = ({ from, opens, node }: Free, at: Edges, x: End, y: End): Dart => {
    const { width, height, least, most } = node, given: Record<string, Dart> = {}, shares: Record<string, Dart> = {}
    for (const side of SIDES) {
      const one = from[side], part = one && 'part' in one ? one.part : 0
      if (part) shares[side] = fine(part)
      if (one && (at[side] || !part)) given[side] = px(at[side] ?? 0)
    }
    for (const name of ['width', 'height'] as const) {
      const size = node[name]
      // Between two sides it is that by itself.
      if (size.is === 'fill' && !(name === 'width' ? from.left && from.right : from.top && from.bottom)) shares[name] = '1'
      if (size.is === 'part') { shares[name] = partOf(size, nameOf); if (size.and) given[name] = px(size.and) }
      if (size.is === 'fixed') given[name] = px(heldTo(node, name, size.px))
    }
    const own = (limits: Node['least']): Node['least'] => ({ ...(width.is !== 'fixed' && limits.width !== undefined ? { width: limits.width } : {}), ...(height.is !== 'fixed' && limits.height !== undefined ? { height: limits.height } : {}) })
    const area = areaOf(node), whole = { ...node, ...(area ? { at: area } : {}), pushes: {}, width: width.is === 'hug' ? width : FILLS, height: height.is === 'hug' ? height : FILLS, least: own(least), most: own(most) } as Node
    // Something that has a limit takes no more than that of the room it is given.
    const isLimited = (['width', 'height'] as const).some(name => node[name].is !== 'hug' && whole.most[name] !== undefined), view = viewOf(whole, { in: 'free', across: 'start', wide: width.is === 'hug' || isLimited ? 'at most' : 'exactly', high: height.is === 'hug' ? 'nothing' : isLimited ? 'at most' : 'exactly' })
    const child = made('Pinned', { ...given, parts: Object.keys(shares).length > 0 && made('Parts', shares), child: isLimited ? alignedAt(x, y, view) : view })
    return opens ? child : made('Positioned.fill', { child })
  }
  return (one, lines = NOWHERE) => {
    const { from, node } = one, { width, height, pushes } = node, x = pushedBy(pushes.left, pushes.right, from.left ? 'start' : 'end'), y = pushedBy(pushes.top, pushes.bottom, from.top ? 'start' : 'end')
    const at = Object.fromEntries(SIDES.flatMap(side => { const its = from[side]; return its ? [[side, 'px' in its ? its.px - lines[side] : its.and ?? 0]] : [] })) as Edges
    if (one.opens || width.is === 'part' || height.is === 'part' || SIDES.some(side => { const its = from[side]; return its && 'part' in its })) return pinned(one, at, x, y)
    // What is as wide as all of it goes on beyond one end as far as it begins after the other. Words that can go on in the next line end where the box does.
    const isBound = width.is === 'hug' && canBreak(node), both = (low: number | undefined, high: number | undefined, size: Node['width'], bound: boolean) => (isFill(size) ? [low ?? -(high ?? 0), high ?? -(low ?? 0)] : bound ? [low ?? 0, high ?? 0] : [low, high])
    const [left, right] = both(at.left, at.right, width, isBound), [top, bottom] = both(at.top, at.bottom, height, false), isAcross = left !== undefined && right !== undefined, isDown = top !== undefined && bottom !== undefined
    const isAside = (isAcross && !fills(node, 'width')) || (isDown && !fills(node, 'height')), end = (is: boolean): Said => (!is ? 'nothing' : isAside ? 'at most' : 'exactly')
    const view = viewOf({ ...node, pushes: {} }, { in: 'free', across: 'start', wide: end(isAcross), high: end(isDown) }), child = isAside ? alignedAt(x, y, view) : view, sides = { left, top, right, bottom }
    return Object.values(sides).every(its => its === 0) ? made('Positioned.fill', { child }) : made('Positioned', { ...Object.fromEntries(Object.entries(sides).map(([side, its]) => [side, its !== undefined && px(its)])), child })
  }
}
