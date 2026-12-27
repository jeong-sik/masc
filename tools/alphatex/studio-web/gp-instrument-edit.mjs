import { writtenCapacity } from './gp-capacity.mjs'
import { entrySlot, followingRest } from './gp-entry-edit.mjs'
import { addPitches } from './gp-pitches.mjs'
import { editBeat } from './gp-rhythm.mjs'
import { selectedStaff, writtenInstrument } from './gp-transpose-instrument.mjs'
import { integer } from './gp-tree.mjs'
import { pitch as headFields } from './gp-voice-assist-check.mjs'
import { fretAt, placeFingers } from './score-fingering.mjs'

const highest = 127
const endOf = beat => beat.absoluteDisplayStart + beat.displayDuration

function pitchOf(note) {
  if (!note.isPercussion) return note.realValue
  const kit = note.beat.voice.bar.staff.track.percussionArticulations
  const key = kit[note.percussionArticulation]?.outputMidiNumber
  if (!Number.isInteger(key)) throw new Error('이 박의 타악기를 트랙 소리 목록에서 확인할 수 없습니다.')
  return key
}

// In GP, let ring continues through other attacks until a rest, another
// note on that string or one measure of sustain. Compare in written time.
function ringing(note, tick) {
  if (!note.isLetRing) return false
  const beat = note.beat
  if (beat.absoluteDisplayStart + beat.voice.bar.masterBar.calculateDuration() <= tick) return false
  for (let next = beat.nextBeat; next; next = next.nextBeat) {
    if (next.isRest || note.isStringed && next.hasNoteOnString(note.string)) break
    if (endOf(next) > tick) return true
  }
  return false
}

// A tie may span intervening beats. The string of a slide or hammer-on
// must also stay clear, otherwise the new note would become its target.
function occupied(staff, slot) {
  const start = slot.bar.masterBar.start + (slot.beat?.displayStart ?? 0)
  const end = start + slot.duration
  const pitches = new Set(), strings = new Set()
  for (const bar of staff.bars) {
    if (bar.index > slot.bar.index) break
    for (const voice of bar.voices) for (const beat of voice.beats) {
      if (beat.graceType || beat.absoluteDisplayStart >= end) continue
      const here = endOf(beat) > start
      if (here && beat.deadSlapped) throw new Error('모든 줄을 치는 슬랩과 겹칩니다. 다른 박을 고르세요.')
      for (const note of beat.notes) {
        const held = here || note.tieDestination?.beat.absoluteDisplayStart >= start || ringing(note, start)
        if (held && !note.isDead) pitches.add(pitchOf(note))
        if (note.isStringed && (held || note.slideTarget?.beat.absoluteDisplayStart >= start ||
          note.hammerPullDestination?.beat.absoluteDisplayStart >= start))
          strings.add(staff.tuning.length + 1 - note.string)
      }
    }
  }
  return { start, pitches, strings }
}

function chordInputs(current, pos, staff, slot, notes) {
  const instrument = writtenInstrument(current.tree, current.score, pos)
  const { start, pitches, strings } = occupied(staff, slot)
  const entries = [], fingers = new Map(), free = []
  for (const note of notes) {
    const pitch = integer(note?.pitch, 0, highest, 'MIDI 음높이')
    integer(note.velocity, 1, highest, 'MIDI 세기')
    if (pitches.has(pitch)) throw new Error('이 박에 같은 높이의 음이 겹칩니다. 다른 음을 고르세요.')
    pitches.add(pitch)
    const { string } = note
    if (!instrument && string !== undefined) throw new Error('이 악기는 줄을 지정할 수 없습니다.')
    if (staff.isPercussion) {
      const articulation = staff.track.percussionArticulations.findIndex(hit => hit.outputMidiNumber === pitch)
      if (articulation < 0) throw new Error('이 트랙에는 MIDI ' + pitch + '에 해당하는 타악기가 없습니다.')
      entries.push({ pitch, articulation })
      continue
    }
    const written = integer(pitch + staff.transpositionPitch, 0, highest, '악기 음높이')
    entries.push({ pitch, midi: pitch })
    if (!instrument) continue
    if (string === undefined) {
      free.push({ pitch, written })
      continue
    }
    integer(string, 1, instrument.tuning.length, '줄 번호')
    if (strings.has(string)) throw new Error(string + '번 줄에서 다른 음이 울립니다. 다른 줄을 고르세요.')
    const fret = fretAt(instrument, string, written)
    if (fret === null) throw new Error(string + '번 줄에서 낼 수 없는 음입니다. 조율과 카포, 프렛을 확인하세요.')
    fingers.set(pitch, { string, fret })
    strings.add(string)
  }
  if (!instrument) return entries
  // Resolve fixed strings first, even if they arrived last from the device.
  const group = free.map(({ pitch, written }) => {
    const choices = instrument.tuning.flatMap((_, i) => {
      const string = i + 1, fret = fretAt(instrument, string, written)
      return fret === null || strings.has(string) ? [] : [{ string, fret }]
    }).sort((a, b) => a.fret - b.fret)
    return { note: { id: pitch, tick: start, duration: slot.duration }, choices }
  })
  if (free.length <= instrument.tuning.length - strings.size && group.every(row => row.choices.length))
    placeFingers(group, instrument.tuning.length, fingers)
  if (fingers.size !== notes.length)
    throw new Error('이 화음의 모든 음을 서로 다른 줄에 놓을 수 없습니다. 운지와 다른 성부를 확인하세요.')
  return entries.map(entry => ({ ...entry, ...fingers.get(entry.pitch) }))
}

function advance(current, pos, slot, meter) {
  const { bar, beat } = pos
  if (slot.hasTail) return { bar, beat: beat + 1 }
  const next = slot.bar.voices[pos.voice]?.beats.find(b => b.index > beat && !b.graceType)
  if (next) return { bar, beat: next.index }
  const following = slot.bar.staff.bars[bar + 1]
  if (following) return { bar: bar + 1, beat: following.voices[pos.voice]?.beats.find(b => !b.graceType)?.index ?? 0 }
  const rest = followingRest(current, pos, slot, meter)
  return rest && { bar, beat: beat + 1, insert: editBeat(pos, 'insert', rest) }
}

// The incoming velocities belong to audition. All heads inherit the
// written beat's dynamics, duration and timing in the same archive edit.
export function putInstrumentChord(current, position, notes) {
  if (!Array.isArray(notes) || !notes.length) throw new Error('입력할 음을 고르세요.')
  const { track, staff, bar, voice, beat } = position
  const pos = { track, staff, bar, voice, beat }
  const { score } = current
  const stave = selectedStaff(score, pos)
  integer(bar, 0, score.masterBars.length - 1, '마디')
  integer(voice, 0, 3, '성부')
  const beats = stave.bars[bar].voices[voice]?.beats ?? []
  integer(beat, 0, Math.max(0, beats.length - 1), '박')
  const meter = writtenCapacity(score, pos)
  if (['invalid', 'over', 'simile'].includes(meter.status)) throw new Error(meter.reason)
  const slot = entrySlot(current, pos)
  if (slot.bar.simileMark) throw new Error('앞 마디 반복 기호를 먼저 해제하세요.')
  if (slot.beat?.graceType || !(slot.duration > 0)) throw new Error('꾸밈음 대신 길이가 있는 본음을 고르세요.')
  const inputs = chordInputs(current, pos, stave, slot, notes)
  const write = addPitches(pos, inputs)
  const pickup = slot.bar.masterBar.isAnacrusis ? slot.bar.masterBar.calculateDuration() : 0
  const count = slot.beat?.notes.length ?? 0
  const next = advance(current, pos, slot, meter)
  const move = next ? { ...pos, bar: next.bar, beat: next.beat, note: 0 } : { ...pos, note: count }
  if (inputs[0].string !== undefined) move.inputString = inputs[0].string
  return {
    move, atEnd: !next,
    change(tree, original) {
      if (original !== score) throw new Error('악보가 바뀌었습니다. 입력할 박을 다시 고르세요.')
      for (const prepare of slot.prepare) prepare(tree, original)
      const check = write(tree, original)
      next?.insert?.(tree, original)
      return reopened => {
        check(reopened)
        const saved = selectedStaff(reopened.score, pos).bars[bar].voices[voice].beats
        const chord = saved[beat]
        if (chord.isRest || chord.notes.length !== count + inputs.length ||
            chord.displayStart !== (slot.beat?.displayStart ?? 0) || chord.displayDuration !== slot.duration ||
            !slot.inserted && chord.dynamics !== slot.beat.dynamics)
          throw new Error('다시 연 악보의 박이나 셈여림이 달라 화음 입력을 취소했습니다.')
        if (slot.beat?.notes.some((head, i) => headFields.some(key => head[key] !== chord.notes[i][key])))
          throw new Error('기존 음표나 주법이 달라 화음 입력을 취소했습니다.')
        if (inputs.some(({ pitch }, i) => pitchOf(chord.notes[count + i]) !== pitch))
          throw new Error('다시 연 악보의 실음이 달라 화음 입력을 취소했습니다.')
        if ((next?.insert || slot.hasTail) && !saved[beat + 1]?.isRest)
          throw new Error('다음 박에 쉼표를 만들지 못해 화음 입력을 취소했습니다.')
        const after = writtenCapacity(reopened.score, pos)
        if (reopened.score.masterBars.length !== score.masterBars.length || ['invalid', 'over'].includes(after.status) ||
            slot.beat?.isFullBarRest && after.used !== after.capacity ||
            pickup > 0 && reopened.score.masterBars[bar].calculateDuration() !== pickup)
          throw new Error('다시 연 악보의 마디 길이를 확인할 수 없어 화음 입력을 취소했습니다.')
      }
    },
  }
}
