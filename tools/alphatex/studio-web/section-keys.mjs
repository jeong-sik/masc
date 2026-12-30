// The key of a song is kept in its sections, next to their names and chords.
import { withSection } from '../studio-sheet.mjs'

const onlyKey = ({ tonic, scale }) => ({ tonic, scale, chord: null })
const saysOnlyKey = section => section.chord === null && section.label === undefined

// Neighbours that say nothing but the same key are one section.
export function joined(sections) {
  const rows = []
  for (const row of sections) {
    const last = rows.at(-1)
    if (last?.endTick === row.startTick && saysOnlyKey(last) && saysOnlyKey(row) &&
        last.tonic === row.tonic && last.scale === row.scale) rows[rows.length - 1] = { ...last, endTick: row.endTick }
    else rows.push(row)
  }
  return rows
}

// Another key for a range. The names and chords of its sections stay.
export function withKey(sheet, { startTick, endTick }, { tonic, scale }) {
  let next = sheet, at = startTick
  const put = (from, until, section) => {
    if (from < until) next = withSection(next, { startTick: from, endTick: until }, { ...section, tonic, scale })
  }
  for (const section of sheet.sections) {
    const from = Math.max(startTick, section.startTick), until = Math.min(endTick, section.endTick)
    if (from >= until) continue
    put(at, from, { chord: null })
    put(from, until, section)
    at = until
  }
  put(at, endTick, { chord: null })
  return { ...next, sections: joined(next.sections) }
}

// A song that grows past its end goes on in the key it ended in.
export function keyOnward(sections, end, until) {
  const last = sections.at(-1)
  if (!last || last.endTick < end || last.endTick >= until) return sections
  return joined([...sections, { startTick: last.endTick, endTick: until, ...onlyKey(last) }])
}

// Blank bars are in the key of the bar they were put next to.
export function keyOfGap(sections, inherit, startTick, endTick) {
  const beside = sections.find(row => row.startTick <= inherit && inherit < row.endTick)
  return beside ? [{ startTick, endTick, ...onlyKey(beside) }] : []
}
