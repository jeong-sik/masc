import { editableHeads, field, gpPlace, integer, property, refs, setProperty } from './gp-tree.mjs'
import { alignVoices } from './gp-rhythm.mjs'
import { keepTies } from './gp-continuity.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { rowTransfer } from './gp-transfer.mjs'
import { noteMarks } from './gp-marks.mjs'
import { checkVoices } from './gp-voice-assist-check.mjs'

const vacant = '-1'
const voiceCount = 4
const marks = new Map([
  ['letRing', { key: 'isLetRing', item: noteMarks.find(mark => mark.key === 'LetRing') }],
  ['palmMute', { key: 'isPalmMute', item: noteMarks.find(mark => mark.key === 'PalmMuted') }],
])

function selection(score, pos, first, last) {
  const staff = selectedStaff(score, pos)
  integer(pos.voice, 0, voiceCount - 1, '성부 위치')
  integer(first, 0, staff.bars.length - 1, '첫 마디')
  integer(last, first, staff.bars.length - 1, '마지막 마디')
  return staff
}

export function changeVoices(pos, first, last, target, action) {
  return (tree, score) => {
    const staff = selection(score, pos, first, last)
    const source = pos.voice
    integer(target, 0, voiceCount - 1, '대상 성부')
    if (target === source) throw new Error('서로 다른 두 성부를 고르세요.')
    if (!['move', 'copy', 'swap'].includes(action)) throw new Error('성부를 이동하거나 복사하거나 교환하세요.')

    const { staffSlot } = gpPlace(tree, score, { ...pos, bar: first })
    const changes = new Map(), selected = [], exchanged = []
    for (const bar of staff.bars.slice(first, last + 1)) {
      const master = tree.masters[bar.index]
      const measure = tree.at(master, 'Bars', staffSlot)
      if (!measure) throw new Error((bar.index + 1) + '마디에서 보표를 찾을 수 없습니다.')
      const slots = refs(measure, 'Voices')
      const from = slots[source] ?? vacant, to = slots[target] ?? vacant
      // A written rest can carry text and a rhythm. Only an absent link
      // is free. A hole in the source leaves existing music alone.
      if (from === vacant && (action !== 'swap' || to === vacant)) continue
      if (action !== 'swap' && to !== vacant)
        throw new Error((bar.index + 1) + '마디 ' + (target + 1) + '성부에 기보가 있습니다. 두 성부를 교환하세요.')

      const voices = bar.voices.slice()
      selected.push(...(voices[source]?.beats ?? []))
      if (action === 'swap') exchanged.push(...(voices[target]?.beats ?? []))
      voices[target] = bar.voices[source]
      if (action !== 'copy') voices[source] = action === 'swap' ? bar.voices[target] : undefined
      changes.set(bar, { voices, slots, from, to, master, copy: action === 'copy' ? target : undefined })
    }
    if (!changes.size) throw new Error('선택한 구간에 편집할 성부가 없습니다.')
    keepTies(selected)
    keepTies(exchanged)

    const copy = rowTransfer(tree, tree)
    const counts = new Map()
    for (const { master, slots, from, to } of changes.values()) {
      const measure = tree.at(master, 'Bars', staffSlot, true, counts)
      while (slots.length <= Math.max(source, target)) slots.push(vacant)
      slots[target] = action === 'copy' ? copy('Voices', from) : from
      if (action !== 'copy') slots[source] = action === 'swap' ? to : vacant
      tree.setLinks(measure, 'Voices', slots)
    }
    alignVoices(tree, staffSlot)
    return checkVoices(score, { changes })
  }
}

export function changeStrings(pos, first, last, { strings, mark, enabled, allVoices }) {
  return (tree, score) => {
    const staff = selection(score, pos, first, last)
    if (!staff.isStringed || staff.isPercussion) throw new Error('기타나 베이스처럼 줄이 있는 보표를 선택하세요.')
    if (!marks.has(mark) || typeof enabled !== 'boolean' || typeof allVoices !== 'boolean')
      throw new Error('주법과 적용할 성부를 선택하세요.')
    if (!Array.isArray(strings) || !strings.length) throw new Error('주법을 적용할 줄을 고르세요.')
    // The TAB labels count from the highest string, alphaTab from the bass.
    const count = staff.tuning.length
    const selected = new Set(strings.map(n => count + 1 - integer(n, 1, count, '줄 번호')))
    const { item, key } = marks.get(mark)
    const notes = new Set(), positions = []
    for (const bar of staff.bars.slice(first, last + 1)) for (const voice of bar.voices) {
      if (!allVoices && voice.index !== pos.voice) continue
      for (const beat of voice.beats) for (const [index, note] of beat.notes.entries()) {
        if (!note.isStringed || !selected.has(note.string) || note[key] === enabled) continue
        notes.add(note)
        positions.push({ ...pos, bar: bar.index, voice: voice.index, beat: beat.index, note: index })
      }
    }
    if (!positions.length) throw new Error('선택한 줄에서 바꿀 ' + item.label + ' 기호가 없습니다.')
    for (const head of editableHeads(tree, score, positions)) {
      if (!head || !property(head, 'String')) throw new Error('기보 파일에서 음표의 줄을 확인할 수 없습니다.')
      if (item.prop) setProperty(head, item.key, item.prop, enabled ? '' : null)
      else field(head, item.key, enabled ? '' : null)
    }
    return checkVoices(score, { mark: { notes, key, enabled } })
  }
}
