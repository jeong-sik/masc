import { importMidiSource, midiSourcePattern, tempoBytes } from '../midi-source.mjs'
import { ticksPerQuarter } from '../score-performance.mjs'
import { channelValue, cueOffset, mixLanes } from '../score-mix.mjs'
import { auditionMidi } from '../studio-audition-midi.mjs'
import { openGpArchive } from './gp-archive.mjs'
import { writtenMusic } from './gp-composition.mjs'
import { noteAt } from './gp-pitches.mjs'
import { playedSelection, selectedBars } from './gp-selection.mjs'
import { stripSteps } from './gp-track.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { integer } from './gp-tree.mjs'
import { drumChannel } from './harmony.mjs'
import { noteMidi } from './note-midi.mjs'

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

// The GP reader places track automations on the first staff, even
// when the musician is auditioning the second staff of the part.
const automation = { volume: 1, instrument: 2, balance: 3 }
function soundAt(track, bars, tick, mix) {
  let { program, volume, balance } = track.playbackInfo
  for (const bar of bars) {
    if (bar.tick > tick) break
    const voice = track.staves[0].bars[bar.index].voices[0]
    for (const beat of voice?.beats ?? []) {
      if (bar.tick + beat.playbackStart > tick) continue
      for (const change of beat.automations) {
        if (change.type === automation.instrument && bar.tick + cueOffset(beat, change) <= tick) program = change.value
        if (change.type === automation.volume) volume = change.value
        if (change.type === automation.balance) balance = change.value
      }
    }
  }
  const lanes = mixLanes(mix, bars).get(track.index)
  const at = (kind, value) => lanes?.[kind].findLast(point => point.tick <= tick)?.value
    ?? channelValue(integer(value, 0, stripSteps, '채널 설정'))
  return { program: integer(program, 0, 127, 'MIDI 악기'), level: at('volume', volume), pan: at('pan', balance) }
}

export async function writtenNote(current, pos, { pitch, tick }, state) {
  sameRevision(current, state)
  const { staff, first, last } = selection(current, pos)
  const { song, track, range, entry } = state
  if (staff.isPercussion || track.channel === drumChannel) throw new Error('음높이가 있는 트랙을 고르세요.')
  if (song.ppq !== ticksPerQuarter || track.id !== 'gp-' + pos.track + '-' + pos.staff
      || song.bars[first]?.tick !== range.startTick || song.bars[last]?.end !== range.endTick)
    throw new Error('현재 보표와 선택 구간을 다시 확인하세요.')
  integer(pitch, 0, 127, 'MIDI 음높이')
  integer(tick, range.startTick, range.endTick, '기보 위치')
  if (tick !== entry.tick && tick !== range.endTick) throw new Error('선택한 박이나 다음 마디의 첫 박을 고르세요.')
  const duration = tick === range.endTick ? state.step : entry.duration
  if (!Number.isSafeInteger(duration) || duration <= 0) throw new Error('미리 들을 음표의 길이를 확인하세요.')
  for (const tempo of song.tempos) if (tempo.tick < tick + duration) tempoBytes(tempo.bpm)
  const note = { pitch, tick, duration, velocity: integer(entry.velocity, 1, 127, '셈여림'),
    channel: integer(track.channel, 0, 15, 'MIDI 채널') }
  return noteMidi(song, note, soundAt(staff.track, song.bars, tick, current.mix))
}

export async function writtenPassage(archive, pos) {
  const span = selection(archive.current, pos)
  const { bytes, bars } = archive.performance({ part: pos.track })
  return auditionMidi(bytes, playedSelection(span, bars))
}

// Swing changes the duration without modifying beat.playbackDuration.
// The lookup can split one beat into slices at attacks in other voices.
function firstBeatEnd(engine, score, occurrence, beat) {
  if (!beat.voice.bar.masterBar.tripletFeel) return beat.playbackStart + beat.playbackDuration
  const { MidiFile, AlphaSynthMidiFileHandler, MidiFileGenerator } = engine.midi
  const generator = new MidiFileGenerator(score, new engine.Settings(), new AlphaSynthMidiFileHandler(new MidiFile()))
  generator.generate()
  const bar = generator.tickLookup.masterBars[occurrence]
  if (bar?.masterBar !== beat.voice.bar.masterBar) throw new Error('이어 들을 연주 순서를 확인할 수 없습니다.')
  let end = 0
  for (let slice = bar.firstBeat; slice; slice = slice.nextBeat) {
    if (slice.highlightedBeats.some(item => item.beat === beat)) end = slice.end
  }
  return end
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
  const { bars, bytes } = trial.performance({ part: pos.track })
  // The first visit to a repeat end might jump back. Use the first
  // occurrence that actually goes straight into the proposed bar.
  const index = bars.findIndex((bar, i) => i > 0 && bar.index === move.bar && bars[i - 1].index === last)
  const previous = bars[index - 1], next = bars[index]
  if (!previous || previous.end !== next.tick || previous.tick >= previous.end)
    throw new Error('연주 순서에서 두 마디가 이어지지 않습니다. 반복 괄호와 이동 기호를 확인하세요.')
  const startTick = previous.tick
  const endTick = next.tick + firstBeatEnd(engine, score, index, candidate.beat)
  if (!Number.isSafeInteger(endTick) || endTick <= next.tick || endTick > next.end)
    throw new Error('다음 마디 첫 박의 길이를 확인할 수 없습니다.')
  const clip = await auditionMidi(bytes, { startTick, endTick })
  const onset = next.tick - startTick + candidate.beat.playbackStart
  const spread = candidate.beat.brushType || candidate.beat.hasRasgueado
  const played = midiSourcePattern(importMidiSource(clip)).notes
  if (!played.some(n => n.pitch === pitch && (n.start === onset || spread && n.start > onset)))
    throw new Error('연주에서 후보 음이 들리는 위치를 확인할 수 없습니다.')
  return clip
}
