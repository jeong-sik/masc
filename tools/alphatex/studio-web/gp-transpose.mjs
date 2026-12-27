import { noteAt, pitchProperty } from './gp-pitches.mjs'
import { selectedBars } from './gp-selection.mjs'
import { editableHeads, field, integer, setProperty } from './gp-tree.mjs'
import { changedInstrument, sameTuning, selectedStaff, tuningLabel, writeInstrument, writtenInstrument } from './gp-transpose-instrument.mjs'
import { noteLinks, planPitches, problem, ringingDuration } from './gp-transpose-fingering.mjs'
import { captureSettings, checkInstrument, checkShapes } from './gp-transpose-guards.mjs'

// AlphaTab SimileMark. A one-bar mark depends on the preceding bar.
// Both halves of a two-bar repeat also have to stay on the same side.
const repeated = { 1: [-1], 2: [-2, 1], 3: [-2, -1] }
export function transpositionRange(staff, pos) {
  integer(pos.bar, 0, staff.bars.length - 1, '마디')
  if (pos.anchor !== undefined) integer(pos.anchor, 0, staff.bars.length - 1, '선택 시작 마디')
  const { first, last } = selectedBars(pos)
  const inside = index => index >= first && index <= last
  for (const { index, simileMark } of staff.bars) {
    if (!simileMark) continue
    const offsets = repeated[simileMark]
    if (!offsets || offsets.some(n => inside(index) !== inside(index + n)))
      throw new Error((index + 1) + '마디의 반복 기호와 원래 연주할 마디를 함께 선택하세요.')
  }
  return { first, last }
}

function writeHead(head, row, count) {
  if (!head) problem(row, '기보 파일의 음표를 찾지 못했습니다.')
  if (row.source.isStringed) {
    setProperty(head, 'String', 'String', count - row.string)
    setProperty(head, 'Fret', 'Fret', row.fret)
  } else {
    setProperty(head, 'Octave', 'Number', Math.floor(row.written / 12))
    setProperty(head, 'Tone', 'Step', row.written % 12)
  }
  // A fingering-only change preserves the original enharmonic spelling.
  if (row.step !== 0) {
    pitchProperty(head, 'ConcertPitch', row.base)
    pitchProperty(head, 'TransposedPitch', row.display)
    setProperty(head, 'Midi', 'Number', row.pitch)
    if (row.trill !== null) field(head, 'Trill', row.trill)
  }
}

function checkScore(score, next, staff, instrument, rows, count) {
  for (const track of score.tracks) for (const original of track.staves) {
    const actual = next.tracks[track.index].staves[original.index]
    const expected = original === staff && instrument ? instrument : original
    if (!actual || actual.bars.length !== original.bars.length || actual.capo !== expected.capo
        || actual.transpositionPitch !== original.transpositionPitch
        || actual.displayTranspositionPitch !== original.displayTranspositionPitch
        || !sameTuning(actual.tuning, expected.tuning))
      throw new Error('다시 연 파일의 보표나 조율이 달라 편집을 취소했습니다.')
  }
  const notes = new Map(rows.map(({ source, pos }) => [source, noteAt(next, pos)]))
  for (const row of rows) {
    const old = row.source, note = notes.get(old)
    if (!note || note.realValue !== row.pitch || note.realValueWithoutHarmonic !== row.base
        || note.displayValueWithoutBend !== row.display || (note.isTrill ? note.trillValue : null) !== row.trill
        || note.beat.playbackStart !== old.beat.playbackStart || note.beat.playbackDuration !== old.beat.playbackDuration
        || note.beat.notes.length !== old.beat.notes.length || note.isStringed !== old.isStringed
        || old.isStringed && (note.string !== count + 1 - row.string || note.fret !== row.fret))
      problem(row, '다시 연 음의 위치, 길이, 음높이 또는 운지가 달라 편집을 취소했습니다.')
    if (row.ringing !== undefined && ringingDuration(note) !== row.ringing)
      problem(row, '줄을 옮기면 음을 더 울리는 길이가 달라집니다.')
    for (const key of noteLinks) {
      if ((notes.get(old[key]) ?? null) !== (note[key] ?? null))
        problem(row, '이어지는 음표가 달라 편집을 취소했습니다.')
    }
  }
  return notes
}

function plan(tree, score, pos, step, settings, placement) {
  const staff = selectedStaff(score, pos)
  if (staff.isPercussion) throw new Error('타악기 보표에서는 이조나 조율을 바꿀 수 없습니다.')
  const current = writtenInstrument(tree, score, pos)
  if (settings && current) current.label = tuningLabel(tree, score, pos)
  const instrument = settings ? changedInstrument(current, settings) : current
  const count = instrument?.tuning.length ?? 0
  const selected = { track: staff.track.index, staff: staff.index }
  if (settings) checkShapes(tree, score, selected, staff, current, instrument)
  const span = settings ? { first: 0, last: staff.bars.length - 1 } : transpositionRange(staff, pos)
  const samePositions = settings && instrument.capo === current.capo && instrument.frets === current.frets &&
    sameTuning(instrument.tuning, current.tuning)
  const rows = samePositions ? [] : planPitches(staff, span, instrument, step, settings?.keep, placement)
  const moved = ({ source, string, fret }) => source.isStringed
    && (source.string !== staff.tuning.length + 1 - string || source.fret !== fret)
  const edits = rows.filter(row => row.step !== 0 || moved(row))
  // GPIF counts from the bass string. Adding a lower string changes
  // stored indices even when every visible fingering stays the same.
  const writes = count === staff.tuning.length ? edits : rows.filter(row => row.step !== 0 ||
    row.source.isStringed && (row.source.string !== count + 1 - row.string || row.source.fret !== row.fret))
  if (placement && !edits.length) throw new Error('이 구간에서 바꿀 운지가 없습니다.')
  const first = edits[0]
  return {
    pitches: edits.filter(row => row.step !== 0).length, positions: edits.filter(moved).length,
    sample: first && { bar: first.pos.bar, before: first.source.realValue, after: first.pitch,
      string: first.string, fret: first.fret },
    change(draft, original) {
      // A preview names particular attacks on one revision of the score.
      if (original !== score) throw new Error('악보가 바뀌었습니다. 이조나 조율을 다시 확인하세요.')
      const before = settings && captureSettings(draft, score)
      const heads = editableHeads(draft, score, writes.map(row => row.pos))
      for (const [i, row] of writes.entries()) writeHead(heads[i], row, count)
      if (settings) writeInstrument(draft, staff, selected, current, instrument)
      return next => {
        const notes = checkScore(score, next.score, staff, instrument, rows, count)
        if (before) checkInstrument(before, score, staff, current, instrument, next, notes)
      }
    },
  }
}

export function planTransposition(tree, score, pos, semitones) {
  if (typeof semitones === 'function') return plan(tree, score, pos, semitones)
  integer(semitones, -127, 127, '반음 수')
  if (!semitones) throw new Error('0이 아닌 반음 수를 입력하세요.')
  return plan(tree, score, pos, semitones)
}

export function planTuning(tree, score, pos, settings) {
  if (!settings) throw new Error('바꿀 조율과 카포를 선택하세요.')
  return plan(tree, score, pos, 0, settings)
}

export function planFingering(tree, score, pos, { low, high, open }) {
  const instrument = writtenInstrument(tree, score, pos)
  if (!instrument) throw new Error('줄과 프렛이 있는 보표를 선택하세요.')
  const lastFret = instrument.frets - instrument.capo
  integer(low, 1, lastFret, '시작 프렛')
  integer(high, low, lastFret, '마지막 프렛')
  if (typeof open !== 'boolean') throw new Error('개방현 사용 여부를 선택하세요.')
  return plan(tree, score, pos, 0, null, { low, high, open })
}

export function moveToString(pos, string) {
  return (tree, score) => {
    const staff = selectedStaff(score, pos), note = noteAt(score, pos)
    if (!note?.isStringed) throw new Error('줄을 옮길 음표를 선택하세요.')
    integer(string, 1, staff.tuning.length, '옮길 줄')
    return plan(tree, score, pos, 0, null, { note, string }).change(tree, score)
  }
}

export const transposeWritten = (pos, semitones) =>
  (tree, score) => planTransposition(tree, score, pos, semitones).change(tree, score)

export const retuneStaff = (pos, settings) =>
  (tree, score) => planTuning(tree, score, pos, settings).change(tree, score)
