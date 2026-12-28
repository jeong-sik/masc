import { defaultNoteSound, isNeutralSound, noteSound, soundExclusion } from '../score-expression.mjs'
import { beatIn, beatSpan, beforeBeat, isBeatRange } from './gp-beat-selection.mjs'
import { address } from './gp-notation-beats.mjs'
import { selectedBars } from './gp-selection.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { attr, editableHeads, gpPlace, integer } from './gp-tree.mjs'
import { checkVoices } from './gp-voice-assist-check.mjs'
import { expressionRows } from './gp-expression.mjs'

const fields = Object.keys(defaultNoteSound)
const same = (a, b) => fields.every(key => a[key] === b?.[key])

function *beats(score, pos, scope) {
  const staff = selectedStaff(score, pos)
  integer(pos.voice, 0, 3, '성부')
  integer(pos.bar, 0, staff.bars.length - 1, '마디')
  if (scope === 'note' || scope === 'chord') {
    const beat = beatIn(score, pos)
    if (beat) yield beat
    return
  }
  integer(pos.anchor ?? pos.bar, 0, staff.bars.length - 1, '선택 시작 마디')
  const { first, last } = selectedBars(pos)
  if (scope === 'bars') {
    for (const bar of staff.bars.slice(first, last + 1))
      for (const voice of bar.voices) yield* voice.beats
    return
  }
  if (scope !== 'beats' || !isBeatRange(pos) || pos.anchor === undefined)
    throw new Error('발음을 바꿀 박 구간을 선택하세요.')
  const { start, end } = beatSpan(pos)
  if (!beatIn(score, start) || !beatIn(score, end)) throw new Error('선택한 구간의 양 끝 박을 확인하세요.')
  for (const bar of staff.bars.slice(first, last + 1)) {
    for (const beat of bar.voices[pos.voice]?.beats ?? []) {
      const point = address(beat)
      if (!beforeBeat(point, start) && !beforeBeat(end, point)) yield beat
    }
  }
}

function headId(head) {
  const id = attr(head, 'id')
  if (!id) throw new Error('발음을 바꿀 음표를 악보에서 찾을 수 없습니다.')
  return id
}

// Capture the settings at each written occurrence before GPIF shared
// references are split. A field with mixed values is left out of the patch.
export function performanceSelection({ tree, score, pos, engine }, scope) {
  const rows = [], skipped = new Map()
  const skip = label => skipped.set(label, (skipped.get(label) ?? 0) + 1)
  for (const beat of beats(score, pos, scope)) {
    if (beat.isEmpty) continue
    if (beat.voice.bar.simileMark) { skip('반복 기호가 있는 박'); continue }
    if (!beat.notes.length) { skip('쉼표'); continue }
    const notes = scope === 'note' ? [beat.notes[pos.note]] : beat.notes
    for (const note of notes) {
      if (!note) continue
      const excluded = soundExclusion(engine, note)
      if (excluded) { skip(excluded); continue }
      const position = { ...address(beat), note: note.index }
      const previous = tree.noteSound.size ? tree.noteSound.get(headId(gpPlace(tree, score, position).head)) : undefined
      rows.push({ position, sound: previous ?? defaultNoteSound })
    }
  }
  const common = {}
  for (const key of fields) {
    if (rows.length && rows.every(({ sound }) => sound[key] === rows[0].sound[key]))
      common[key] = rows[0].sound[key]
  }
  const modified = rows.filter(({ sound }) => !isNeutralSound(sound)).length
  return { count: rows.length, common, modified, skipped, change: patch => writeSounds(score, rows, patch) }
}

function writeSounds(score, rows, patch) {
  return (draft, before) => {
    if (before !== score) throw new Error('악보가 바뀌었습니다. 발음을 바꿀 음을 다시 선택하세요.')
    const edits = []
    for (const { position, sound } of rows) {
      const value = noteSound({ ...sound, ...patch })
      if (!same(value, sound)) edits.push({ position, value })
    }
    if (!edits.length) throw new Error('발음을 바꿀 음과 값을 선택하세요.')
    const heads = editableHeads(draft, score, edits.map(edit => edit.position))
    for (const [index, head] of heads.entries()) {
      const id = headId(head), { value } = edits[index]
      if (isNeutralSound(value)) draft.noteSound.delete(id)
      else draft.noteSound.set(id, value)
    }
    // A removed bar can leave disconnected GPIF rows. Check each written
    // occurrence, including the ones still sharing a row after this edit.
    const expected = expressionRows(draft).notes
    return next => {
      checkVoices(score, {})(next)
      const actual = next.expression.notes
      if (expected.length !== actual.length ||
          expected.some((row, index) => Object.keys(row).some(key => actual[index][key] !== row[key])))
        throw new Error('다시 연 악보에서 음표의 발음이 달라져 편집을 취소했습니다.')
    }
  }
}
