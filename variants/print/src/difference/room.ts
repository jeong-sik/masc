// Who shares its room with whom: the cells of a table, words that run on in a
// text, and what stands in an element that has no box of its own.
import type { Laid, Thing } from './laid.ts'

const displayed = (t: Thing): string => (t.is ?? t.was)!.dress.style['display'] ?? ''

/** The cells of a table are as wide as their column, so each of them shares its room with those of all rows. */
export function tableOf({ boxes: { holder } }: Laid, cell: Thing): Thing | undefined {
  if (displayed(cell) !== 'table-cell') return undefined
  let table = holder(cell)
  while (table && /^table-/.test(displayed(table))) table = holder(table)
  return table
}
export function cellsOf({ boxes: { inside } }: Laid, table: Thing): Thing[] {
  const cells: Thing[] = [], rows = new Set([table])
  for (const row of rows) for (const c of inside(row)) {
    if (displayed(c) === 'table-cell') cells.push(c)
    else if (/^table-/.test(displayed(c))) rows.add(c)
  }
  return cells
}

/** Words that run on in the text of what holds them are a part of that text. */
export function inText({ boxes: { holder } }: Laid, t: Thing): boolean {
  const inline = (o: Thing) => displayed(o) === 'inline'
  if (!inline(t)) return false
  for (let h = holder(t); h; h = holder(h)) {
    if ((h.is?.node ?? h.was?.node)?.words) return true
    if (!inline(h)) return false
  }
  return false
}

/** An element with those around it that have no box. What is done to one of these is done to all that it holds. */
export function wrapped({ text, boxes }: Laid, t: Thing): Thing[] {
  const all = [t], above = boxes.holder(t)
  for (let h = text.holder(t); h && h !== above; h = text.holder(h)) all.push(h)
  return all
}
