import { exportMidiSourcePattern, importMidiSource, midiSourceInfo } from '../midi-source.mjs'
import { applySourceEdits, describePerformance, performanceMidi, trackSounds } from '../studio-performance.mjs'
import { scoreSong } from './score-bars.mjs'
import { sourceEditsFor } from './score-draft.mjs'

// Session drafts are immutable snapshots. Keep local file reads separate
// from opening a project, so cancel, preview and playback never save a file.
export function currentMidiScore(song, draft) {
  if (!['phrase', 'midi', 'dawproject'].includes(song.kind))
    throw new Error('MIDI 연주를 편집할 수 있는 프로젝트를 선택하세요.')
  const midi = applySourceEdits(song.kind, song.midi, sourceEditsFor(song, draft))
  const { title, ppq, meters, tempos, ticks } = scoreSong(song, draft)
  return { kind: 'midi', title, midi, ppq, meters, tempos, ticks,
    tracks: draft.tracks, parts: draft.parts, sheet: draft.sheet }
}

export function midiScoreFile(bytes, fileName) {
  const source = importMidiSource(bytes)
  const { timing, format, tracks } = midiSourceInfo(source)
  const title = fileName.replace(/\.(mid|midi|rmi|rmid)$/iu, '') || fileName
  const frameClock = timing.kind === 'smpte'
  const patterns = format === 2 ? tracks.map(t => t.name) : []
  return {
    title, frameClock, patterns,
    // A format-2 sequence has an independent tempo map. Never stack its
    // sibling patterns as simultaneous tracks.
    read(pattern) {
      if (patterns.length > 1 && pattern === undefined) throw new Error('채보할 MIDI 패턴을 선택하세요.')
      const midi = frameClock || format === 2
        ? importMidiSource(exportMidiSourcePattern(source, { pattern })) : source
      const song = { title, kind: 'midi', parts: [], midi }
      return { ...song, ...describePerformance(song, midi) }
    },
  }
}

export function playInput(source, plan, destination) {
  const ids = plan.tracks.filter(row => row.destination === destination).map(row => row.id)
  if (!ids.length) throw new Error('먼저 들어 볼 트랙을 선택하세요.')
  return performanceMidi(source, source.midi, source.parts, ids, trackSounds(source.tracks), source.ticks)
}
