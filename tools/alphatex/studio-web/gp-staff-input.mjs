import { writeNotation } from './gp-export-notation.mjs'

// GP requires a string and fret even on a piano. A hidden TAB or a piano
// sound alone tells us nothing about how the part was originally entered.
export const inputPath = 'Content/MascStudioPitched.json'
const octave = 12, voices = 4
const encoder = new TextEncoder(), decoder = new TextDecoder('utf-8', { fatal: true })
const invalid = () => { throw new Error('악보에서 음높이로 입력할 보표를 확인할 수 없습니다.') }

export function pitchedStaves(score) {
  const rows = []
  for (const [track, part] of score.tracks.entries())
    for (const [staff, row] of part.staves.entries())
      if (!row.isPercussion && !row.isStringed) rows.push([track, staff])
  return rows
}

export function exportableScore(engine, score) {
  for (const track of score.tracks) for (const staff of track.staves) for (const bar of staff.bars) {
    if (bar.voices.slice(voices).some(voice => voice.beats.some(beat => !beat.isEmpty)))
      throw new Error((track.index + 1) + '번 트랙 ' + (bar.index + 1) + '마디에 GP의 네 성부를 넘는 내용이 있습니다.')
  }
  return new engine.exporter.Gp7Exporter().export(score)
}

export function encodedInput(rows) {
  return encoder.encode(JSON.stringify(rows))
}

export function studioGp(engine, zip, score, xml = globalThis) {
  const bytes = exportableScore(engine, score)
  const rows = pitchedStaves(score)
  const decimals = score.masterBars.some(bar => bar.tempoAutomations.some(a => !Number.isInteger(a.value)))
  if (!rows.length && !decimals) return bytes
  // These bytes came from the exporter above, never from a user-supplied ZIP.
  const entries = zip.unzipSync(bytes)
  const path = 'Content/score.gpif'
  entries[path] = writeNotation(entries[path], score, rows, xml)
  if (rows.length) entries[inputPath] = [encodedInput(rows), { level: 0 }]
  return zip.zipSync(entries)
}

export function readStudioScore(engine, zip, bytes, settings) {
  const score = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, settings)
  restorePitched(engine, score, staffInput(zip, bytes, score))
  return score
}

// Read only our own entry. A valid table has at most one address per staff.
export function staffInput(zip, bytes, score) {
  if (bytes[0] !== 0x50 || bytes[1] !== 0x4b) return
  const count = score.tracks.reduce((sum, track) => sum + track.staves.length, 0)
  const pairSize = JSON.stringify([score.tracks.length, count]).length + 1
  let seen = false, gp = false
  const files = zip.unzipSync(bytes, { filter(file) {
    if (file.name === 'Content/score.gpif') gp = true
    if (file.name !== inputPath) return false
    if (seen || file.originalSize > count * pairSize + 1) invalid()
    seen = true
    return true
  } })
  if (gp) return files[inputPath]
}

export function restorePitched(engine, score, encoded) {
  if (!encoded) return []
  const rows = JSON.parse(decoder.decode(encoded))
  if (!Array.isArray(rows) || rows.length === 0) invalid()
  const seen = new Set()
  for (const pair of rows) {
    if (!Array.isArray(pair) || pair.length !== 2 || !pair.every(Number.isSafeInteger)) invalid()
    const staff = score.tracks[pair[0]]?.staves[pair[1]]
    if (!staff || staff.isPercussion || seen.has(staff) || staff.capo !== 0) invalid()
    seen.add(staff)
    for (const bar of staff.bars) for (const voice of bar.voices) for (const beat of voice.beats) {
      for (const note of beat.notes) {
        if (!note.isStringed || note.isPercussion) invalid()
        const heard = note.realValue
        const value = note.realValueWithoutHarmonic + staff.transpositionPitch
        if (!Number.isInteger(value) || value < 0 || value > 127) invalid()
        note.string = note.fret = NaN
        note.octave = Math.floor(value / octave)
        note.tone = value % octave
        if (!note.isPiano || note.realValue !== heard) invalid()
      }
      beat.noteStringLookup.clear()
    }
    staff.stringTuning = new engine.model.Tuning('', [], false)
  }
  return rows
}
