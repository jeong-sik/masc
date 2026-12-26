import { barAt, barSpan, meterSegments } from '../meter-bars.mjs'
import { auditionMidi } from '../studio-audition-midi.mjs'
import { performanceMidi, trackSounds, validatePartRoutes } from '../studio-performance.mjs'
import { plainly } from './note-midi.mjs'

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
  if (!Number.isSafeInteger(first) || !Number.isSafeInteger(last) || first < 1 || last < first) return null
  try {
    const segments = meterSegments(song.meters)
    let bar = 1, startTick
    for (const [i, segment] of segments.entries()) {
      const until = Math.min(horizon, segments[i + 1]?.tick ?? horizon)
      if (until <= segment.tick) break
      const size = song.ppq * 4 * segment.numerator / segment.denominator
      const count = Math.ceil((until - segment.tick) / size)
      if (!Number.isSafeInteger(size) && (count > 1 || !segments[i + 1])) return null
      if (bar <= first && first < bar + count) startTick = segment.tick + (first - bar) * size
      if (last < bar + count) {
        const { end } = barSpan(segment.tick + (last - bar) * size, segments, song.ppq)
        return { startTick, endTick: end, firstBar: first, lastBar: last }
      }
      bar += count
    }
  } catch { return null }
  return null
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
    validatePartRoutes(parts, song.tracks)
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
