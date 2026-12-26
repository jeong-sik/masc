// Measures a drawing for all that every drawing promises. Nothing is judged:
// every place is handed on with its number.
import { type Check, CHECKS, type Measured, type Notes, type Sight } from './checks.ts'
import { measureWords } from './reading.ts'
import { measureThings } from './things.ts'
import type { Share } from '../share.ts'

export function measure(sight: Sight): Measured[] {
  const { facts, frame, blank } = sight, found: Measured[] = []
  const kinds = new Map(CHECKS.map(({ check, kind }) => [check, kind]))
  const meantAt = (check: Check, place: string) => { const said = facts.meant[place]; return said?.kinds.includes(kinds.get(check)!) ? said.why : undefined }
  const note: Notes = Object.assign((check: Check, value: Share, say: string, place: string | undefined, like: string | undefined = place) => {
    const meant = place === undefined ? undefined : meantAt(check, place)
    found.push({ check, value, say, ...(like === undefined ? {} : { like }), ...(meant === undefined ? {} : { meant }) })
  }, { meantAt })
  note('blank', [blank ? 1 : 0, 1], 'nothing is to be seen: the picture has one colour from edge to edge', undefined)
  const past = (list: readonly string[]) => (list.length ? ` at ${list.join(', ')}` : '')
  note('spill', [facts.spill, 1], `the page runs ${facts.spill}px past the right edge${past(facts.spilling)}`, facts.spilling[0])
  if (frame.fixed) { const by = Math.max(0, facts.height - frame.height); note('below', [by, 1], `the drawing runs ${by}px below its frame`, undefined) }
  measureWords(sight, note)
  measureThings(sight, note)
  return found
}
