import { barAt, barSpan, meterSegments } from '../meter-bars.mjs'
import { auditionMidi } from '../studio-audition-midi.mjs'
import { performanceMidi, trackSounds, validatePartRoutes } from '../studio-performance.mjs'

export function selectionBar(song, tick, horizon) {
  if (!Number.isSafeInteger(horizon) || horizon < 1 || !Number.isFinite(tick))
    return null
  const at = Math.max(0, Math.min(horizon - 1, Math.floor(tick)))
  // Guitar Pro's playback sequence includes pickups and repeated score bars.
  const occurrence = song.bars?.findLast(bar => bar.tick <= at && at < bar.end)
  if (occurrence)
    return { startTick: occurrence.tick, endTick: occurrence.end, bar: occurrence.index + 1 }
  const segments = meterSegments(song.meters)
  // A legal SMF time signature can put a bar line between addressable ticks.
  // In that case the existing song still plays, but this range cannot be sent.
  try {
    const { start, end } = barSpan(at, segments, song.ppq)
    return { startTick: start, endTick: end, bar: barAt(at, segments, song.ppq).bar }
  } catch { return null }
}

export function selectionSpan(song, anchorTick, focusTick, horizon) {
  const first = selectionBar(song, Math.min(anchorTick, focusTick), horizon)
  const last = selectionBar(song, Math.max(anchorTick, focusTick), horizon)
  if (!first || !last) return null
  return { startTick: first.startTick, endTick: last.endTick, firstBar: first.bar, lastBar: last.bar }
}

// Bars [first, last], counted from 1 under the song's time signatures, as a
// selection; null past the song's end or across a bar line between ticks.
// For songs without Guitar Pro score bars.
export function barsSelection(song, first, last, horizon) {
  if (!Number.isInteger(first) || !Number.isInteger(last) || first < 1 || last < first) return null
  try {
    const segments = meterSegments(song.meters)
    for (let tick = 0, bar = 1, startTick = 0; tick < horizon; bar++) {
      const { end } = barSpan(tick, segments, song.ppq)
      if (bar === first) startTick = tick
      if (bar === last) return { startTick, endTick: end, firstBar: first, lastBar: last }
      tick = end
    }
  } catch { return null }
  return null
}

export function proposalAudition(bridge) {
  let current = null
  function stop() {
    const previous = current
    current = null
    if (!previous) return
    try { previous.synth.stop() } finally { previous.synth.destroy() }
  }
  async function play({ song, proposal, proposed, audibleTracks: mix }) {
    stop()
    if (bridge.signal.aborted) return false
    if (song.id !== proposal.project_id || song.revision !== proposal.expected_revision)
      throw new Error('편곡 요청을 만들 때의 저장본을 여세요.')
    let parts = song.parts
    // Always include the selected source and keep the song's other audible
    // tracks. The candidate is transient and must be audible even in solo.
    const all = [...parts, ...song.tracks], soloed = all.some(track => track.solo)
    const audibleTracks = new Set(mix ?? all.filter(track => !track.muted && (!soloed || track.solo)).map(track => track.id))
    // An audio track of a Cubase project is a source Studio cannot play.
    if (proposal.part_id !== undefined) audibleTracks.add(proposal.part_id)
    if (proposed) {
      const { new_part, channel, notes } = proposal
      const id = crypto.randomUUID()
      parts = [...parts, { id, name: new_part.name, program: new_part.program, channel, notes }]
      audibleTracks.add(id)
    }
    const auditionRange = { startTick: proposal.start_tick, endTick: proposal.end_tick }
    const playback = { synth: bridge.createSynth() }
    const { synth } = playback
    current = playback
    try {
      validatePartRoutes(parts, song.tracks)
      const [font, midi] = await Promise.all([bridge.loadSoundFont(),
        performanceMidi(song, song.midi, parts, [...audibleTracks], trackSounds(song.tracks)).then(bytes => auditionMidi(bytes, auditionRange))])
      if (current !== playback || bridge.signal.aborted) return false
      synth.loadSoundFont(font, false)
      synth.loadMidiFile(bridge.readSmf(midi))
      synth.playbackRange = { startTick: 0, endTick: auditionRange.endTick - auditionRange.startTick }
      synth.isLooping = true
      if (!synth.play()) throw new Error('선택한 구간을 재생할 수 없습니다.')
      return true
    } catch (error) {
      if (current !== playback) return false
      stop()
      throw error
    }
  }
  bridge.signal.addEventListener('abort', stop, { once: true })
  return { play, stop }
}
