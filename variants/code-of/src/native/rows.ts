// Things beside each other, and above each other, that give way to each other in
// a browser. A toolkit whose rows ask one after the other has to know of them.
import type { Area } from '../eyes/layout.ts'
import { eitherWay, FILLS, type Free, HUGS, type Inset, type Node, type Part, type Stack, type Words } from './screen.ts'
import { isFill, kidsOf } from './seen.ts'

/** It has words that took more than one line, so its width was not its own to choose. */
export const isBroken = (node: Node): boolean => (node.is === 'words' ? node.rows > 1 && !node.straight : node.width.is !== 'fixed' && kidsOf(node).some(isBroken))
const hasBreak = (node: Words): boolean => !node.straight && /\s/.test(node.runs.map(run => run.text).join('').trim())
/** Whether some of its words can go on in the next line. */
export const canBreak = (node: Node): boolean => (node.is === 'words' ? hasBreak(node) : node.width.is !== 'fixed' && kidsOf(node).some(canBreak))
/** How wide something came out that hangs on something narrower. A browser gives it the room that there is, and never less than its longest word. */
export function spillOf({ from: { left, right }, node: { width, least, at } }: Free, on: Area | undefined): number | undefined {
  if (width.is !== 'hug' || !at || !on) return undefined
  const kept = (far: Inset | undefined): number => (!far ? 0 : 'px' in far ? far.px : far.part * on.w + (far.and ?? 0))
  return at.w > Math.max(on.w - kept(left) - kept(right), least.width ?? 0) + 1 ? at.w : undefined
}

/** The part of a row that something asks for, before that is shared. */
const partOf = ({ width }: Node): Part | undefined => { const asked = isFill(width) ? width.from : width; return typeof asked === 'object' && asked.is === 'part' ? asked : undefined }
const asksAll = (node: Node): boolean => { const part = partOf(node); return part?.of === 1 && !part.and }
/** The things of a row that ask for more than its `room` give way to each other, but for those that are not `isSoft`. */
export function givingWay(nodes: readonly Node[], isSoft: (i: number) => boolean, room: number, gap: number): readonly Node[] {
  const hasParts = nodes.some(partOf), takes = (node: Node): number => { const { width, at } = node, part = partOf(node); return part ? part.of * room + (part.and ?? 0) : width.is === 'fixed' ? width.px : width.is === 'hug' && hasParts ? at?.w ?? 0 : 0 }
  if (nodes.reduce((sum, node) => sum + takes(node) + node.apart.left + node.apart.right, gap * (nodes.length - 1)) <= room) return nodes
  const given = nodes.map((node, i): Node => ((node.width.is === 'fixed' || node.width.is === 'part') && isSoft(i) ? { ...node, width: { ...node.width, gives: true } } : node))
  // What asks for all of the row fills what the others leave, where none of these gives way as well.
  const isRest = given.every((node, i) => (asksAll(node) ? isSoft(i) : node.width.is === 'fixed' ? !node.width.gives : node.width.is === 'hug' && !isBroken(node)))
  return isRest ? given.map((node): Node => (asksAll(node) ? { ...node, width: FILLS } : node)) : given
}

/** Things above each other that share what is left of a height, some of them on top of what they need. In the column of a toolkit they would all be as high as each other. */
export const isHeaped = ({ is, kids }: Stack): boolean => { const all = kids.flatMap(kid => (isFill(kid.height) ? [kid.height.from] : [])); return is === 'column' && all.length > 1 && all.includes('content') }

const NEARLY = 0.5
/** Things above each other share what is left of the least height that holds them. Where they are higher than that together nothing is, and each is as high as what it holds. */
export const unshared = (column: Stack): Stack => {
  const { is, height, least, at, kids } = column
  return is === 'column' && height.is === 'hug' && least.height !== undefined && at !== undefined && at.h > least.height + NEARLY ? { ...column, kids: kids.map(kid => eitherWay(kid, one => (isFill(one.height) ? { ...one, height: HUGS } : one))) } : column
}

/** What it has before the room is shared. */
export const baseOf = ({ width, pad, apart }: Node): 'content' | number | Part => { const from = isFill(width) ? width.from ?? 0 : 0, beside = apart.left + apart.right; return typeof from === 'number' ? Math.max(from, pad.left + pad.right) + beside : from }
/** The row of a toolkit asks one after the other what it takes, and shares what is left. In a browser things give way to each other. */
export function isShared({ kids, wraps, along, gap }: Stack): boolean {
  const grow = kids.flatMap(kid => (isFill(kid.width) ? [{ share: kid.width.share, base: baseOf(kid) }] : [])), [first] = grow, broken = kids.filter(kid => !isFill(kid.width) && isBroken(kid)).length, pushed = kids.some(({ pushes }) => pushes.left || pushes.right)
  const isEven = grow.every(one => typeof one.base === 'number' && one.base === first!.base && (one.share === first!.share || !one.base))
  return wraps !== undefined || (gap > 0 && (along === 'around' || along === 'evenly')) || kids.some(kid => kid.width.is === 'part' || (kid.width.is === 'fixed' && kid.width.gives)) || (grow.length > 1 && !isEven) || broken > 1 || (broken > 0 && (grow.length > 0 || pushed))
}
