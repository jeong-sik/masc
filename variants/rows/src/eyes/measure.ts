// Measures a drawing for all that every drawing promises. Nothing is judged:
// every place is handed on with its number.
import { type Check, CHECKS, type Measured, type Measurement, type Notes, type Sight, type Unmeasured } from './checks.ts'
import { measureWords } from './reading.ts'
import { measureThings } from './things.ts'
import type { Share } from '../share.ts'

export function measure(sight: Sight): Measurement {
  const MOST = 4, { facts, frame } = sight, measured: Measured[] = [], unmeasured: Unmeasured[] = []
  const kinds = new Map(CHECKS.map(({ check, kind }) => [check, kind]))
  const meantAt = (check: Check, place: string) => { const said = facts.meant[place]; return said?.kinds.includes(kinds.get(check)!) ? said.why : undefined }
  const missed = (check: Check, lines: number, why: string) => { if (lines > 0) unmeasured.push({ check, lines, why }) }
  const note: Notes = Object.assign((check: Check, value: Share, say: string, place: string | undefined, like: string | undefined = place) => {
    const meant = place === undefined ? undefined : meantAt(check, place)
    measured.push({ check, value, say, ...(like === undefined ? {} : { like }), ...(meant === undefined ? {} : { meant }) })
  }, { meantAt, missed })
  const past = (list: readonly string[]) => (list.length ? ` at ${list.join(', ')}` : '')
  const held = facts.heldOpen, more = held.length > MOST ? ` and ${held.length - MOST} more` : ''
  const remedy = held.length ? `; it fits with min-width: 0 on ${held.slice(0, MOST).join(', ')}${more}` : ''
  note('spill', [facts.spill, 1], `the page runs ${facts.spill}px past the right edge${past(facts.spilling)}${remedy}`, facts.spilling[0])
  if (frame.fixed) { const by = Math.max(0, facts.height - frame.height); note('below', [by, 1], `the drawing runs ${by}px below its frame`, undefined) }
  measureWords(sight, note)
  measureThings(sight, note)
  return { measured, unmeasured }
}
