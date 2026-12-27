// Guitar Pro originals stay intact. A copy uses their existing expanded
// MIDI performance and keeps the added Studio parts independently editable.
import { model } from '@coderline/alphatab'
import { playImportedScore } from './studio-import.mjs'
import { isBarStart, meterSegments } from './meter-bars.mjs'
import { describePerformance } from './studio-performance.mjs'
import { checkedSheet, emptySheet, keepStaves, standardFrets } from './studio-sheet.mjs'
import { clockForEdit } from './studio-clock.mjs'

// A pickup may finish without a new time signature in MIDI. A new
// signature at that boundary keeps all later bars in their played places.
function copyClock(song, sheet) {
  const meters = meterSegments(song.meters)
  let changed = false
  for (const { tick } of song.bars) {
    if (isBarStart(tick, meters, song.ppq)) continue
    const index = meters.findLastIndex(m => m.tick <= tick)
    meters.splice(index + 1, 0, { ...meters[index], tick })
    changed = true
  }
  if (!changed) return null
  const clock = clockForEdit(song, sheet)
  const originals = new Map(clock.meters.map(m => [m.tick, m]))
  return { ...clock, meters: meters.map(row => originals.get(row.tick) ?? row) }
}

const attack = ({ track, port, channel, tick, pitch }) => [track, port, channel, tick, pitch].join('/')

function fromTab(track, staff, attacks) {
  const { capo, tuning } = staff
  const positions = []
  let frets = Math.max(standardFrets, capo)
  for (const note of track.notes) {
    const finger = attacks.get(attack(note))
    if (!finger) continue
    const string = tuning.length + 1 - finger.string
    // Harmonics, pitch shifts and trills can sound a different key
    // from the one stopped at this fret. Never assign a false fingering.
    if (finger.fret < 0 || tuning[string - 1] + capo + finger.fret !== note.pitch) continue
    positions.push({ id: note.id, string })
    frets = Math.max(frets, capo + finger.fret)
  }
  const bass = staff.bars[0].clef === model.Clef.F4
  const clef = (bass ? 'bass' : 'treble') + (staff.displayTranspositionPitch === -12 ? '8' : '')
  const instrument = { tuning: [...tuning], capo, clef, frets: Math.min(frets, 127 - Math.max(...tuning)) }
  return { id: track.id, instrument, positions }
}

export async function editableGuitarPro({ info, original, midi, sheet, parts }, projection) {
  const attacks = new Map()
  const { score } = await playImportedScore(info.sourceName, original, {
    firstBar: info.firstBar,
    gpEncoding: info.gpEncoding,
    onTabAttack(note, position) { attacks.set(attack(note), position) },
  })
  // Guitar Pro groups the channels of a staff. The MIDI editor addresses
  // each channel separately, so each keeps the sound of its source track.
  const { tracks } = describePerformance({ kind: 'midi' }, midi)
  const byIndex = new Map(projection.tracks.map(track => [track.index, track]))
  const sounds = {}, base = sheet ?? emptySheet, staves = [...base.staves.filter(s => parts.some(p => p.id === s.id))]
  const warnings = [...(info.warnings ?? [])]
  let considered = 0
  for (const track of tracks) {
    const sound = byIndex.get(track.index)?.sound
    if (sound) sounds[track.id] = sound
    const source = score.tracks[track.index]
    if (!source?.staves.some(s => s.isStringed && !s.isPercussion)) continue
    if (source.staves.length !== 1) {
      warnings.push(track.name + ' 트랙의 여러 보표를 한 지판에 옮길 수 없어 음높이로 운지를 계산합니다.')
      continue
    }
    considered += track.notes.length
    staves.push(fromTab(track, source.staves[0], attacks))
  }
  const clock = copyClock({ ...projection, midi }, base)
  const endTick = Math.max(base.endTick, projection.bars.at(-1)?.end ?? 0)
  const notation = checkedSheet({ ...base, clock, endTick, staves }, 'midi', projection.ppq)
  const copied = keepStaves(notation, [...tracks, ...parts])
  const imported = new Set(tracks.map(t => t.id))
  const kept = copied?.staves.reduce((sum, s) => sum + (imported.has(s.id) ? s.positions.length : 0), 0) ?? 0
  if (kept < considered) warnings.push('원래 줄과 음높이가 맞지 않거나 겹치는 음 ' + (considered - kept) + '개는 운지를 다시 계산합니다.')
  const sourceName = info.sourceName.slice(0, info.sourceName.lastIndexOf('.')) + '.mid'
  return { info: { kind: 'midi', sourceName, warnings }, original: Buffer.from(midi.original, 'base64'),
    midi, sounds, parts, sheet: copied }
}
