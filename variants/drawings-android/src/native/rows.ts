// Things beside each other, and above each other, that give way to each other in
// a browser. A toolkit whose rows ask one after the other has to know of them.
import { HUGS, type Node, type Part, type Stack, type Words } from './screen.ts'
import { isFill, kidsOf } from './seen.ts'

/** It has words that took more than one line, so its width was not its own to choose. */
export const isBroken = (node: Node): boolean => (node.is === 'words' ? node.rows > 1 && !node.straight : node.width.is !== 'fixed' && kidsOf(node).some(isBroken))
const hasBreak = (node: Words): boolean => !node.straight && /\s/.test(node.runs.map(run => run.text).join('').trim())
/** Whether some of its words can go on in the next line. */
export const canBreak = (node: Node): boolean => (node.is === 'words' ? hasBreak(node) : node.width.is !== 'fixed' && kidsOf(node).some(canBreak))

/** Things above each other that share what is left of a height, some of them on top of what they need. In the column of a toolkit they would all be as high as each other. */
export const isHeaped = ({ is, kids }: Stack): boolean => { const all = kids.flatMap(kid => (isFill(kid.height) ? [kid.height.from] : [])); return is === 'column' && all.length > 1 && all.includes('content') }

const NEARLY = 0.5
/** Things above each other share what is left of the least height that holds them. Where they are higher than that together nothing is, and each is as high as what it holds. */
export const unshared = (column: Stack): Stack => {
  const { is, height, least, at, kids } = column
  return is === 'column' && height.is === 'hug' && least.height !== undefined && at !== undefined && at.h > least.height + NEARLY ? { ...column, kids: kids.map((kid): Node => (isFill(kid.height) ? { ...kid, height: HUGS } : kid)) } : column
}

/** What it has before the room is shared. */
export const baseOf = ({ width, pad, apart }: Node): 'content' | number | Part => { const from = isFill(width) ? width.from ?? 0 : 0, beside = apart.left + apart.right; return typeof from === 'number' ? Math.max(from, pad.left + pad.right) + beside : from }
/** The row of a toolkit asks one after the other what it takes, and shares what is left. In a browser things give way to each other. */
export function isShared({ kids, wraps, along, gap }: Stack): boolean {
  const grow = kids.flatMap(kid => (isFill(kid.width) ? [{ share: kid.width.share, base: baseOf(kid) }] : [])), [first] = grow, broken = kids.filter(kid => !isFill(kid.width) && isBroken(kid)).length, pushed = kids.some(({ pushes }) => pushes.left || pushes.right)
  const isEven = grow.every(one => typeof one.base === 'number' && one.base === first!.base && (one.share === first!.share || !one.base))
  return wraps !== undefined || (gap > 0 && (along === 'around' || along === 'evenly')) || kids.some(kid => kid.width.is === 'part' || (kid.width.is === 'fixed' && kid.width.gives)) || (grow.length > 1 && !isEven) || broken > 1 || (broken > 0 && (grow.length > 0 || pushed))
}
