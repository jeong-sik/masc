// What Compose calls the places where something can stand, and what tells the row,
// the column or the grid around it how to set it there.
import { fine, number } from '../code.ts'
import type { Across, End, Node, Stack } from '../screen.ts'
import { hasLine, isFill } from '../seen.ts'
import { dp, type Links } from './code.ts'
import { baseOf, partOf, type Place } from './room.ts'

export const ACROSS_ROW = { start: 'Top', center: 'CenterVertically', end: 'Bottom' } as const, ACROSS_COLUMN = { start: 'Start', center: 'CenterHorizontally', end: 'End' } as const
export const ACROSS_FLEX = { start: 'Start', center: 'Center', end: 'End', stretch: 'Stretch', baseline: 'Baseline' } as const
/** What has no words has no line either, and Compose would set it at the top. */
const LOWER = '{ it.measuredHeight }'
const X = { start: 'Start', center: 'Center', end: 'End' } as const, Y = { start: 'Top', center: 'Center', end: 'Bottom' } as const

export const endOf = (at: Across): End => (at === 'center' || at === 'end' ? at : 'start')
export const alongEnd = (along: Stack['along']): End => (along === 'center' || along === 'end' ? along : 'start')
export const cornerOf = (x: End, y: End): string => `Alignment.${x === 'center' && y === 'center' ? 'Center' : Y[y] + X[x]}`
/** Where something stands across, with what its margins take. */
export const pushedBy = (low: boolean | undefined, high: boolean | undefined, usual: End): End => (low && high ? 'center' : low ? 'end' : high ? 'start' : usual)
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
