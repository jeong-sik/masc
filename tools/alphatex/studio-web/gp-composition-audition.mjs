import { importMidiSource, midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { ticksPerQuarter } from '../score-performance.mjs'
import { controllers } from '../score-mix.mjs'
import { auditionMidi } from '../studio-audition-midi.mjs'
import { openGpArchive } from './gp-archive.mjs'
import { beatIn, fromPlayedBeats, performedBeat, selectionKey } from './gp-beat-selection.mjs'
import { writtenMusic } from './gp-composition.mjs'
import { writtenRange } from './gp-composition-range.mjs'
import { noteAt } from './gp-pitches.mjs'
import { playedSelection, selectedBars } from './gp-selection.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { integer } from './gp-tree.mjs'
import { drumChannel } from './harmony.mjs'
import { chordMidi, scaleMidi } from './note-midi.mjs'

// Each lookup retains a whole generator score. Keep just the active part
// of a revision and parse its MIDI only when comparison or a note needs it.
const performances = new WeakMap()
function partOf(archive, pos) {
  const { current } = archive
  const part = integer(pos.track, 0, current.score.tracks.length - 1, '트랙')
  let cached = performances.get(current)
  if (cached?.part !== part) {
    cached = { part, performance: archive.performance({ part }) }
    performances.set(current, cached)
  }
  return cached
}

export function passagePerformance(archive, pos) {
  return partOf(archive, pos).performance
}

export function passagePattern(archive, pos) {
  const cached = partOf(archive, pos)
  return cached.pattern ??= midiSourcePattern(importMidiSource(cached.performance.bytes))
}

function selection({ score }, pos) {
  const staff = selectedStaff(score, pos)
  integer(pos.bar, 0, staff.bars.length - 1, '마디')
  if (pos.anchor !== undefined) integer(pos.anchor, 0, staff.bars.length - 1, '선택 시작 마디')
  return { staff, ...selectedBars(pos) }
}

function sameRevision(current, snapshot) {
  if (!snapshot || snapshot.archiveId !== current.archiveId || snapshot.revision !== current.id)
    throw new Error('악보가 바뀌었습니다. 현재 구간에서 음을 다시 선택하세요.')
}

// A jump can restore an instrument, tempo or mixer value. Use the events
// actually emitted for this part, including when another staff owns them.
function noteSettings(events, part) {
  const tempos = [], programs = [], levels = [], pans = []
  for (const event of events) {
    const tempo = tempoEvent(event)
    if (tempo) tempos.push({ tick: tempo.tick, bpm: tempo.value })
    if (event.kind !== 'channel' || event.track !== part) continue
    const [status, key] = event.bytes
    if ((status & 0xf0) === 0xc0) programs.push(event)
    if ((status & 0xf0) !== 0xb0) continue
    if (key === controllers.volume) levels.push(event)
    if (key === controllers.pan) pans.push(event)
  }
  function soundAt(tick) {
    const at = event => event.tick <= tick
    const program = programs.findLast(at)?.bytes[1], level = levels.findLast(at)?.bytes[2], pan = pans.findLast(at)?.bytes[2]
    if (program === undefined || level === undefined || pan === undefined)
      throw new Error('선택한 트랙의 연주 설정을 확인할 수 없습니다.')
    return { program, level, pan }
  }
  return { ppq: ticksPerQuarter, tempos, soundAt }
}

function noteTime(performance, staff, pos, state, ahead) {
  const { bars } = performance
  const { first, last } = selectedBars(pos)
  const duration = ahead ? state.step : state.entry.duration
  if (ahead && last + 1 === staff.bars.length) {
    const end = bars.at(-1)
    if (end?.index !== last) throw new Error('연주가 마지막 마디까지 이어지지 않습니다.')
    return { tick: end.end, duration }
  }
  const bar = ahead ? last + 1 : pos.bar
  const beats = staff.bars[bar].voices[pos.voice]?.beats
  const beat = ahead ? beats?.find(item => !item.graceType) : beats?.[pos.beat]
  const whole = playedSelection(ahead ? { first: bar, last: bar } : { first, last }, bars)
  const index = bars.findIndex(row => row.index === bar && row.tick >= whole.startTick && row.tick < whole.endTick)
  if (index < 0) throw new Error('연주 순서에서 선택한 박을 찾을 수 없습니다.')
  // An empty voice has no attack yet. The entry tool can also split a
  // whole-bar rest to fit the first note in an irregular meter.
  if (!beat || beat.isEmpty) return { tick: bars[index].end - staff.bars[bar].masterBar.calculateDuration(), duration }
  const { startTick, endTick } = performedBeat(performance, { ...pos, bar, beat: beat.index }, index)
  const length = Math.min(bars[index].end, endTick) - startTick
  return { tick: startTick, duration: beat.isFullBarRest ? Math.min(duration, length) : length }
}

export async function writtenNote(current, pos, { pitch, tick }, state, archive) {
  if (state?.track?.channel === drumChannel) throw new Error('음높이가 있는 트랙을 고르세요.')
  return writtenChord(current, pos, { notes: [{ pitch, velocity: state?.entry?.velocity }], tick }, state, archive)
}

function sampleAt(current, pos, tick, state, archive) {
  sameRevision(current, state)
  const { staff, last } = selection(current, pos)
  const { song, track, range, entry, nextTick } = state
  if (staff.isPercussion !== (track.channel === drumChannel)) throw new Error('악기와 MIDI 채널을 확인하세요.')
  const { bars } = writtenMusic(current)
  const expected = writtenRange(current.score, bars, pos)
  const here = bars[pos.bar].tick + (beatIn(current.score, pos)?.displayStart ?? 0)
  if (archive.current !== current || song.ppq !== ticksPerQuarter || state.selectionKey !== selectionKey(pos)
      || track.id !== 'gp-' + pos.track + '-' + pos.staff
      || entry.tick !== here || nextTick !== bars[last].end || Object.keys(expected).some(key => expected[key] !== range[key]))
    throw new Error('현재 보표와 선택 구간을 다시 확인하세요.')
  if (tick !== here && tick !== nextTick) throw new Error('선택한 박이나 다음 마디의 첫 박을 고르세요.')
  const cached = partOf(archive, pos)
  const time = noteTime(cached.performance, staff, pos, state, tick === nextTick)
  if (!Number.isSafeInteger(time.duration) || time.duration <= 0) throw new Error('미리 들을 음표의 길이를 확인하세요.')
  const played = cached.settings ??= noteSettings(passagePattern(archive, pos).events, pos.track)
  const channel = integer(track.channel, 0, 15, 'MIDI 채널')
  return { played, time, channel, sound: played.soundAt(time.tick) }
}

// Prepare all attacks together before a successful input moves the cursor.
// Velocity affects this preview only. GP keeps the dynamics of the beat.
export function writtenChord(current, pos, { notes, tick }, state, archive) {
  if (!notes.length) throw new Error('미리 들을 음을 고르세요.')
  const attacks = notes.map(({ pitch, velocity }) => ({
    pitch: integer(pitch, 0, 127, 'MIDI 음높이'), velocity: integer(velocity, 1, 127, '셈여림'),
  }))
  const { played, time, channel, sound } = sampleAt(current, pos, tick, state, archive)
  return chordMidi(played, { ...time, channel, notes: attacks }, sound)
}

export function writtenScale(current, pos, pitches, state, archive) {
  if (state.track.channel === drumChannel) throw new Error('음높이가 있는 트랙을 고르세요.')
  const { played, time, channel, sound } = sampleAt(current, pos, state.entry.tick, state, archive)
  return scaleMidi(played, { tick: time.tick, channel, pitches, velocity: state.entry.velocity }, sound)
}

export async function writtenPassage(archive, pos) {
  selection(archive.current, pos)
  const played = passagePerformance(archive, pos)
  return auditionMidi(played.bytes, fromPlayedBeats(played, pos))
}

export async function writtenTransition(current, pos, plan, { engine, zip }) {
  sameRevision(current, plan)
  const { staff, last } = selection(current, pos)
  const { move, pitch, tick } = plan
  if (staff.isPercussion || !move || move.track !== pos.track || move.staff !== pos.staff || move.voice !== pos.voice
      || move.bar !== last + 1 || tick !== writtenMusic(current).bars[last].end || noteAt(current.score, move))
    throw new Error('선택 끝 마디 바로 다음에 넣을 음을 다시 고르세요.')
  const trial = openGpArchive(current.bytes, { engine, zip })
  trial.edit(plan.change)
  const { score } = trial.current
  const candidate = noteAt(score, move)
  if (!candidate || candidate.realValue !== pitch || candidate.isTieDestination
      || candidate.beat.graceType || candidate.beat.displayStart !== 0 || candidate.beat.playbackStart < 0)
    throw new Error('다음 마디 첫 박에서 후보 음을 확인할 수 없습니다.')
  const performance = trial.performance({ part: pos.track })
  const { bars, bytes } = performance
  // The first visit to a repeat end might jump back. Use the first
  // occurrence that actually goes straight into the proposed bar.
  const index = bars.findIndex((bar, i) => i > 0 && bar.index === move.bar && bars[i - 1].index === last)
  const previous = bars[index - 1], next = bars[index]
  if (!previous || previous.end !== next.tick || previous.tick >= previous.end)
    throw new Error('연주 순서에서 두 마디가 이어지지 않습니다. 반복 괄호와 이동 기호를 확인하세요.')
  const startTick = previous.tick
  const { startTick: attack, endTick } = performedBeat(performance, move, index)
  if (attack < next.tick || endTick > next.end) throw new Error('다음 마디 첫 박의 길이를 확인할 수 없습니다.')
  const clip = await auditionMidi(bytes, { startTick, endTick })
  const onset = attack - startTick
  const spread = candidate.beat.brushType || candidate.beat.hasRasgueado
  const played = midiSourcePattern(importMidiSource(clip)).notes
  if (!played.some(n => n.pitch === pitch && (n.start === onset || spread && n.start > onset)))
    throw new Error('연주에서 후보 음이 들리는 위치를 확인할 수 없습니다.')
  return clip
}
