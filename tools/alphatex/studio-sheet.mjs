// Things a MIDI pitch cannot tell us: the physical string chosen for it,
// stretches of empty bars and the harmony the writer wants to hear there.
import { checkedClock, scoreTick } from './studio-clock.mjs'
import { checkedHarmony } from './studio-web/harmony.mjs'

export const emptySheet = Object.freeze({ endTick: 0, sections: [], staves: [], clock: null })
export const tunings = {
  Guitar: [64, 59, 55, 50, 45, 40],
  'Drop D': [64, 59, 55, 50, 45, 38],
  DADGAD: [62, 57, 55, 50, 45, 38],
  '7현 기타': [64, 59, 55, 50, 45, 40, 35],
  '8현 기타': [64, 59, 55, 50, 45, 40, 35, 30],
  Bass: [43, 38, 33, 28],
  '5현 베이스': [43, 38, 33, 28, 23],
  Ukulele: [69, 64, 60, 67],
}
export const clefs = ['treble8', 'bass8', 'treble', 'bass']
export const standardFrets = 24
export const staffFor = (sheet, track) => sheet?.staves.find(staff => staff.id === track.id)

export function instrumentFor(sheet, track) {
  const staff = staffFor(sheet, track)
  if (staff) return staff.instrument
  const program = track.sound?.program ?? track.program
  const bass = program >= 32 && program < 40, guitar = program >= 24 && program < 32
  return { tuning: bass ? tunings.Bass : tunings.Guitar, capo: 0, frets: standardFrets,
    clef: bass ? 'bass8' : guitar ? 'treble8' : 'treble' }
}
export const stringsFor = (sheet, track) =>
  new Map(staffFor(sheet, track)?.positions.map(({ id, string }) => [id, string]))

// How a note goes on to the next one of its string without a pick. A hammer that
// goes down the neck is a pull-off.
export const joinKinds = ['slide', 'hammer']
const joinsIn = staff => new Map(staff?.positions.flatMap(({ id, join }) => join ? [[id, join]] : []))
export const joinsFor = (sheet, track) => joinsIn(staffFor(sheet, track))
export const joinedStaves = sheet => sheet?.staves?.filter(staff => joinsIn(staff).size) ?? []

export function checkedInstrument({ tuning, capo, frets, clef }) {
  if (!Array.isArray(tuning) || !tuning.length || !tuning.every(p => Number.isInteger(p) && p >= 0 && p <= 127))
    throw new Error('1번 줄부터 개방현의 MIDI 음높이(0–127)를 입력하세요.')
  if (!Number.isInteger(frets) || frets < 1 || !Number.isInteger(capo) || capo < 0 || capo > frets ||
      tuning.some(p => p + frets > 127)) throw new Error('카포와 프렛 수가 지판 또는 MIDI 음역을 벗어납니다.')
  if (!clefs.includes(clef)) throw new Error('음자리표를 선택하세요.')
  return { tuning, capo, frets, clef }
}

export function playable({ tuning, capo, frets }, string, pitch) {
  const open = tuning[string - 1]
  return Number.isInteger(string) && open !== undefined && pitch >= open + capo && pitch <= open + frets
}

// An edit can remove a note or transpose it out of reach. A collision
// between two otherwise valid choices needs a decision by the musician.
// Only a projection from a different editor can lack that information.
function positionsFor(track, instrument, positions, mode) {
  const notes = new Map(track.notes.map(note => [note.id, note]))
  const chosen = new Map(), occupied = new Map()
  for (const { id, string, join } of positions) {
    if (join !== undefined && !joinKinds.includes(join)) throw new Error('음을 잇는 주법은 슬라이드와 해머온·풀오프 가운데 하나입니다.')
    const note = notes.get(id)
    if (chosen.has(id) || typeof id !== 'string' || !id) throw new Error('음표마다 연주할 줄을 하나만 고르세요.')
    if (!note || !playable(instrument, string, note.pitch)) {
      if (mode !== 'write') continue
      throw new Error('음표와 선택한 줄의 음역이 맞지 않습니다.')
    }
    chosen.set(id, { id, string, ...(join && { join }) })
    if (!occupied.has(string)) occupied.set(string, [])
    occupied.get(string).push(note)
  }
  for (const [string, group] of occupied) {
    let until = 0
    for (const note of group.sort((a, b) => a.tick - b.tick)) {
      if (note.tick < until) {
        if (mode !== 'carry') throw new Error(string + '번 줄에서 다른 음이 울리고 있습니다. 줄이나 길이를 바꾸세요.')
        chosen.delete(note.id)
      } else until = note.tick + note.duration
    }
  }
  return [...chosen.values()]
}

export function withStaff(sheet, track, instrument, strings, joins = joinsFor(sheet, track)) {
  const positions = positionsFor(track, instrument, Array.from(strings, ([id, string]) => ({ id, string, join: joins.get(id) })), 'write')
  return { ...sheet, staves: [...sheet.staves.filter(s => s.id !== track.id), { id: track.id, instrument, positions }] }
}

export function checkedSections(sections) {
  if (!Array.isArray(sections)) throw new Error('구간 목록이 필요합니다.')
  return sections.map((row, i) => {
    const startTick = scoreTick(row.startTick), endTick = scoreTick(row.endTick)
    if (startTick >= endTick || (i && sections[i - 1].endTick > startTick))
      throw new Error('음계를 지정하는 구간이 겹치거나 비어 있습니다.')
    return { startTick, endTick, ...checkedHarmony(row) }
  })
}

// Replace only [startTick,endTick), keeping both ends of a larger section.
export function withSection(sheet, { startTick, endTick }, choice) {
  const sections = sheet.sections.flatMap(row => {
    if (row.endTick <= startTick || row.startTick >= endTick) return [row]
    return [...row.startTick < startTick ? [{ ...row, endTick: startTick }] : [],
      ...row.endTick > endTick ? [{ ...row, startTick: endTick }] : []]
  })
  if (choice) sections.push({ startTick, endTick, ...checkedHarmony(choice) })
  return { ...sheet, sections: checkedSections(sections.sort((a, b) => a.startTick - b.startTick)) }
}

// A Keeper or terminal edit can remove a note or part. Only choices still
// attached to a playable note survive it. Explicit writes are checked strictly.
export function keepStaves(sheet, tracks, mode = 'carry') {
  if (!sheet?.staves.length) return sheet
  const byId = new Map(tracks.map(t => [t.id, t])), seen = new Set()
  const staves = sheet.staves.flatMap(({ id, instrument, positions }) => {
    if (seen.has(id)) throw new Error('트랙에 두 개의 튜닝을 지정했습니다.')
    seen.add(id)
    const track = byId.get(id)
    if (!track && mode !== 'write') return []
    if (!track || track.channel === 9 || !Array.isArray(positions)) throw new Error('악보의 현악기 트랙을 선택하세요.')
    return [{ id, instrument: checkedInstrument(instrument), positions: positionsFor(track, instrument, positions, mode) }]
  })
  return { ...sheet, staves }
}

export function checkedSheet(sheet, kind, ppq) {
  if (sheet === undefined || sheet === null) return null
  if (!Array.isArray(sheet.staves)) throw new Error('악보의 트랙 설정이 필요합니다.')
  const endTick = scoreTick(sheet.endTick), sections = checkedSections(sheet.sections)
  const clock = checkedClock(sheet.clock, ppq)
  if (clock && !['midi', 'phrase', 'dawproject'].includes(kind)) throw new Error('편집용 MIDI 사본에서 마디를 바꾸세요.')
  if (!endTick && !sections.length && !sheet.staves.length && !clock) return null
  return { endTick, sections, staves: sheet.staves, clock }
}

// The reply has been through JSON and a different constructor. Member
// order is not part of a revision's musical content.
export function sameScoreValue(a, b) {
  if (a === b) return true
  if (!a || !b || typeof a !== 'object' || typeof b !== 'object' || Array.isArray(a) !== Array.isArray(b)) return false
  const keys = Object.keys(a)
  return keys.length === Object.keys(b).length && keys.every(k => Object.hasOwn(b, k) && sameScoreValue(a[k], b[k]))
}
export const sameSheet = (a, b) => sameScoreValue(a ?? emptySheet, b ?? emptySheet)
export const storedSheet = sheet => sheet ? { sheet } : {}
