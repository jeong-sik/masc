import { auditionMidi } from '../studio-audition-midi.mjs'
import { applySourceEdits, performanceMidi, trackSounds, validatePartRoutes } from '../studio-performance.mjs'
import { sourceEditsFor } from './score-draft.mjs'
import { selectionBar } from './proposal-audition.mjs'
import { stepOccupancy } from './note-edits.mjs'
import { plainly } from './note-midi.mjs'

export async function passageMidi(song, draft, range, audible) {
  validatePartRoutes(draft.parts, draft.tracks)
  const source = applySourceEdits(song.kind, song.midi, sourceEditsFor(song, draft))
  const bytes = await performanceMidi({ ...song, sheet: draft.sheet }, source, draft.parts, audible,
    trackSounds(draft.tracks), range.endTick)
  return auditionMidi(bytes, range)
}

// Use a private copy of the current track so the suggestion passes through
// its actual instrument, automation and the meter at the transition.
export async function transitionMidi(song, draft, track, note, audible) {
  const bar = selectionBar(song, note.tick - 1, note.tick)
  if (!bar) throw new Error('연결할 앞 마디를 확인하세요.')
  const space = stepOccupancy(draft, track, { ...note, channel: track.channel, port: note.port ?? 0 })
  if (space.kind === 'port') throw new Error(space.reason)
  if (space.kind !== 'free')
    throw new Error('다음 마디에 같은 음이 있어 이어 들을 수 없습니다.')
  const key = draft.parts.includes(track) ? 'parts' : 'tracks'
  const added = { ...track, notes: [...track.notes, note] }
  const trial = { ...draft, [key]: draft[key].map(t => t === track ? added : t) }
  return passageMidi(song, trial, { startTick: bar.startTick, endTick: note.tick + note.duration },
    [...new Set([...audible, track.id])])
}

export function compositionAudition(bridge, { pause, status, failed }) {
  let player, notice
  function clear() {
    if (notice) status('', notice)
    notice = undefined
  }
  function stop() {
    player?.stop()
    clear()
  }
  function listen(make, text) {
    if (bridge.signal.aborted) return
    pause()
    player ??= bridge.createPlayer({
      began() {}, loading() {}, place() {}, ended: clear,
      failed(error) { stop(); failed(error) },
    })
    notice = text
    status(text)
    player.play(make, plainly, 0)
  }
  return { listen, stop, close() { player?.close() } }
}
