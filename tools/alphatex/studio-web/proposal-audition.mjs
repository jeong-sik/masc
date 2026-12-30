import { scoreBarIndex } from './score-bar-index.mjs'
import { auditionMidi } from '../studio-audition-midi.mjs'
import { performanceMidi, trackSounds, validatePartRoutes } from '../studio-performance.mjs'
import { plainly } from './note-midi.mjs'

export function selectionBar(song, tick, horizon) {
  return scoreBarIndex(song, horizon)?.byTick(tick)?.measure ?? null
}

function selectedRange(first, last) {
  if (!first?.measure || !last?.measure || first.section !== last.section) return null
  return { startTick: first.measure.startTick, endTick: last.measure.endTick,
    firstBar: first.measure.bar, lastBar: last.measure.bar }
}

export function selectionSpan(song, anchorTick, focusTick, horizon) {
  const timeline = scoreBarIndex(song, horizon)
  if (!timeline) return null
  return selectedRange(timeline.byTick(Math.min(anchorTick, focusTick)), timeline.byTick(Math.max(anchorTick, focusTick)))
}

// Numbered jumps are for songs without repeated GP visits. Missing bars
// cannot be included even when the two endpoints are both addressable.
export function barsSelection(song, first, last, horizon) {
  if (!Number.isSafeInteger(first) || !Number.isSafeInteger(last) || first < 1 || last < first) return null
  try {
    const timeline = scoreBarIndex(song, horizon)
    return timeline ? selectedRange(timeline.byNumber(first), timeline.byNumber(last)) : null
  } catch { return null }
}

// `failed` hears of a sound that broke off after it had begun.
export function proposalAudition(bridge, failed) {
  // The song that was asked for and has not begun yet.
  let waiting = null
  const settle = () => {
    const asked = waiting
    waiting = null
    return asked
  }
  const player = bridge.createPlayer({
    began: () => settle()?.resolve(true),
    failed(error) {
      const asked = settle()
      if (asked) asked.reject(error)
      else failed(error)
    },
    place() {}, ended() {}, loading() {},
  })
  function stop() {
    player.stop()
    settle()?.resolve(false)
  }
  // With the `sound` of its source, a proposal is heard in the place of the source.
  async function play({ song, proposal, proposed, sound, audibleTracks: mix }) {
    stop()
    if (bridge.signal.aborted) return false
    if (song.id !== proposal.project_id || song.revision !== proposal.expected_revision)
      throw new Error('편곡 요청을 만들 때의 저장본을 여세요.')
    // What is heard in the place of its source has the source's channel to itself.
    const staying = tracks => proposed && sound ? tracks.filter(track => track.id !== proposal.part_id) : tracks
    let parts = staying(song.parts)
    // Always include the selected source and keep the song's other audible
    // tracks. The candidate is transient and must be audible even in solo.
    const all = [...song.parts, ...song.tracks], soloed = all.some(track => track.solo)
    const audibleTracks = new Set(mix ?? all.filter(track => !track.muted && (!soloed || track.solo)).map(track => track.id))
    // An audio track of a Cubase project is a source Studio cannot play.
    if (proposal.part_id !== undefined) audibleTracks.add(proposal.part_id)
    if (proposed) {
      const { new_part, channel, notes } = proposal
      const id = crypto.randomUUID()
      if (sound) audibleTracks.delete(proposal.part_id)
      parts = [...parts, { id, name: new_part.name, program: new_part.program, ...sound, channel, notes }]
      audibleTracks.add(id)
    }
    validatePartRoutes(parts, staying(song.tracks))
    const range = { startTick: proposal.start_tick, endTick: proposal.end_tick }
    const midi = async () =>
      auditionMidi(await performanceMidi(song, song.midi, parts, [...audibleTracks], trackSounds(song.tracks)), range)
    const begun = new Promise((resolve, reject) => { waiting = { resolve, reject } })
    player.play(midi, { ...plainly, repeat: { startTick: 0, endTick: range.endTick - range.startTick } }, 0)
    return begun
  }
  bridge.signal.addEventListener('abort', stop, { once: true })
  return { play, stop, close: player.close.bind(player) }
}
