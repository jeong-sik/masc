// The lines of a foundation, as the add-on keeps them. It orders, swaps and
// takes them over without knowing what they say, and gives them back to be
// drawn. Here they are read, and read again.
import { BEGIN, type Facet, foundationOf, isFacet, type Foundation, linesIn, needsOf, readRow, readRows, type Row, type Sort } from '../foundation.ts'
import type { Change, Foundation as Lines, Line } from '../protocol.ts'
import { settle, type Values } from '../values.ts'
import { refuse, Refused } from './refused.ts'

const lineOf = ({ key, sort, text, made, wrong }: Row): Line => ({ key, sort, needs: made ? needsOf(made) : [], text, ...(wrong === undefined ? {} : { wrong }) })

/** A whole foundation. A line that cannot be read keeps its place and says why. */
export function readLines(text: string): Lines {
  const { name, about, rows } = readRows(text) ?? refuse('unreadable', BEGIN)
  return { name, ...(about === undefined ? {} : { about }), lines: rows.map(lineOf) }
}

const headingOf = (sort: Sort | undefined): Facet | undefined => (sort !== undefined && isFacet(sort) ? sort : undefined)

/** What a dropped line is called. A promise is known by what it is about, whatever its bound. */
function droppedKey(text: string): string {
  const [, measure, of] = /^keep\s+([a-z]+)\s*(?:\(([^)]*)\))?/.exec(text) ?? []
  if (measure === undefined) return text
  const names = of?.split(',').map(n => n.trim()).filter(Boolean) ?? []
  return `keep ${measure}${names.length ? `(${names.join(', ')})` : ''}`
}

/** The lines that change a foundation, all of them or none. */
export function readChanges(text: string, known: readonly { readonly key: string; readonly sort: Sort }[]): Change[] {
  const sorts = new Map(known.map(k => [k.key, k.sort])), dropped = new Set<string>(), changes: Change[] = [], wrong: string[] = []
  let facet: Facet | undefined
  for (const { text: said, line } of linesIn(text)) {
    if (isFacet(said)) { facet = said; continue }
    const what = /^drop (.*)$/.exec(said)?.[1]
    // `drop = 8px` decides a name, unless it takes out a line that says "= 8px" and could not be read.
    if (what !== undefined && (!what.startsWith('=') || sorts.has(what))) {
      // A line that could not be read is known by all that it says.
      const key = sorts.has(what) ? what : droppedKey(what)
      changes.push({ drop: key })
      dropped.add(key)
      continue
    }
    // A name that is there already stays under its heading. Dropped and written again, it stands under the one that it is written under.
    const name = said.split('=')[0]!.trim(), before = headingOf(sorts.get(name))
    const row = readRow(said, line, dropped.has(name) ? facet ?? before : before ?? facet)
    if (row.wrong === undefined) changes.push({ set: lineOf(row) }); else wrong.push(`line ${line}, "${said}": ${row.wrong}`)
  }
  if (wrong.length) refuse('unreadable', ...wrong)
  return changes
}

/** The lines as a foundation again, with what its names come to. */
export function settled({ name, about, lines }: Lines, order: readonly string[]): { readonly read: Foundation; readonly values: Values } {
  const why = ({ line, why }: { readonly line: number; readonly why: string }) => `"${lines[line - 1]!.text}": ${why}`
  const read = foundationOf({ name, about, rows: lines.map(({ sort, text }, i) => readRow(text, i + 1, headingOf(sort))) })
  if (!read.ok) return refuse('unreadable', ...read.problems.map(why))
  const left = read.value.definitions.find(d => !order.includes(d.name))
  if (left) refuse('bad_question', `the order leaves out ${left.name}`)
  const values = settle(read.value, order)
  return values.ok ? { read: read.value, values: values.value } : refuse('unsettled', ...values.problems.map(why))
}

/** What the names come to, where each comes to something. A draft with a line that does not is kept, and its page can be changed all the same. */
export function valuesIn(lines: Lines, order: readonly string[]): Values | undefined {
  try { return settled(lines, order).values }
  catch (problem) { if (problem instanceof Refused && (problem.why === 'unreadable' || problem.why === 'unsettled')) return undefined; throw problem }
}
