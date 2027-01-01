// What Compose calls the places where something can stand, and what tells the row,
// the column or the grid around it how to set it there.
import { call, fine, number } from '../code.ts'
import { alongEnd, endOf, pushedBy } from '../ends.ts'
import { baseOf } from '../rows.ts'
import type { End, Node, Stack } from '../screen.ts'
import { hasLine, isFill } from '../seen.ts'
import { dp, type Links } from './code.ts'
import { partOf, type Place } from './room.ts'

export const ACROSS_ROW = { start: 'Top', center: 'CenterVertically', end: 'Bottom' } as const, ACROSS_COLUMN = { start: 'Start', center: 'CenterHorizontally', end: 'End' } as const
export const ACROSS_FLEX = { start: 'Start', center: 'Center', end: 'End', stretch: 'Stretch', baseline: 'Baseline' } as const
export const ALONG = { start: 'Start', center: 'Center', end: 'End', between: 'SpaceBetween', around: 'SpaceAround', evenly: 'SpaceEvenly' } as const
/** What has no words has no line either, and Compose would set it at the top. */
const LOWER = '{ it.measuredHeight }'
const X = { start: 'Start', center: 'Center', end: 'End' } as const, Y = { start: 'Top', center: 'Center', end: 'Bottom' } as const

export const cornerOf = (x: End, y: End): string => `Alignment.${x === 'center' && y === 'center' ? 'Center' : Y[y] + X[x]}`
/** How the things in a row or a column stand along it, where it has more room than they take. */
export const spaced = ({ is, along, gap }: Pick<Stack, 'is' | 'along' | 'gap'>, hasRoom: boolean): string | undefined => {
  const at = hasRoom ? along : 'start', end = alongEnd(at), to = is === 'row' ? ACROSS_COLUMN[end] : ACROSS_ROW[end], name = is === 'row' ? 'horizontalArrangement' : 'verticalArrangement'
  if (at === 'between') return `${name} = ${gap ? `between(${dp(gap)})` : 'Arrangement.SpaceBetween'}`
  if (at === 'around' || at === 'evenly') return `${name} = Arrangement.${ALONG[at]}`
  return gap ? `${name} = ${call('Arrangement.spacedBy', [dp(gap), end !== 'start' && `Alignment.${to}`])}` : end === 'start' ? undefined : `${name} = Arrangement.${is === 'column' && end === 'end' ? 'Bottom' : ALONG[end]}`
}
/** What tells the row, the column or the grid around it how to set it. */
export const placedBy = (node: Node, { in: way, across, hugs }: Place, isSoft: boolean): Links => {
  const { width, height, self, pushes } = node, at = self ?? across
  if (way === 'row') return [
    ...(isFill(width) ? [`.weight(${number(width.share)}f)`] : isSoft ? ['.weight(1f, fill = false)'] : []),
    ...(at === 'baseline' ? [hasLine(node) ? '.alignByBaseline()' : `.alignBy ${LOWER}`] : self !== undefined && at !== across && at !== 'stretch' ? [`.align(Alignment.${ACROSS_ROW[endOf(at)]})`] : []),
  ]
  if (way === 'column') {
    // What takes all of the width stands nowhere else.
    const x = isFill(width) && node.most.width === undefined ? endOf(across) : pushedBy(pushes.left, pushes.right, endOf(at))
    return [...(isFill(height) && !hugs ? [`.weight(${number(height.share)}f)`] : []), ...(x === endOf(across) ? [] : [`.align(Alignment.${ACROSS_COLUMN[x]})`])]
  }
  if (way === 'flex column') {
    const x = isFill(width) && node.most.width === undefined ? endOf(across) : pushedBy(pushes.left, pushes.right, endOf(at)), from = isFill(height) ? height.from ?? 0 : undefined
    const all = [...(isFill(height) ? [`grow(${number(height.share)}f)`] : []), ...(typeof from === 'number' ? [`basis(${dp(from + node.apart.top + node.apart.bottom)})`] : []), ...(x === endOf(across) ? [] : [`alignSelf(FlexAlignSelf.${ACROSS_FLEX[x]})`])]
    return all.length ? [`.flex { ${all.join('; ')} }`] : []
  }
  if (way !== 'flex') return []
  const base = baseOf(node), beside = node.apart.left + node.apart.right, isStiff = (width.is === 'fixed' && !width.gives) || (node.is === 'words' && node.straight)
  const all = [
    ...(isFill(width) ? [`grow(${number(width.share)}f)`, ...(typeof base === 'number' ? [`basis(${dp(base)})`] : base === 'content' ? [] : [`basis(${fine(base.of)}f)`])] : width.is === 'part' ? [`basis(${width.and || beside ? `(flexBoxMainAxisMaxPx * ${partOf(width)}).toDp() + ${dp((width.and ?? 0) + beside)}` : partOf(width)})`] : width.is === 'fixed' && width.gives ? [`basis(${dp(width.px + beside)})`] : []),
    ...(isStiff ? ['shrink(0f)'] : []),
    // One that has a height of its own is not made higher.
    ...(at === 'baseline' && !hasLine(node) ? [`alignSelf ${LOWER}`] : at !== across ? [`alignSelf(FlexAlignSelf.${ACROSS_FLEX[at]})`] : across === 'stretch' && !isFill(height) ? ['alignSelf(FlexAlignSelf.Start)'] : []),
  ]
  // A picture that is a part of the row is no wider than that, whatever its file has.
  return [...(all.length ? [`.flex { ${all.join('; ')} }`] : []), ...(width.is === 'part' && (node.is === 'picture' || node.is === 'drawing') ? ['.gives()'] : [])]
}
