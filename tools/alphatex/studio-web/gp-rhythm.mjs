import { keepTies } from './gp-continuity.mjs'
import { alignVoices, anotherBar, editMeasure } from './gp-range.mjs'
import { attr, child, field, gpPlace, integer, one, refs, textOf } from './gp-tree.mjs'

export { alignVoices, anotherBar, editMeasure }

export const durations = { Whole: '온음표', Half: '2분', Quarter: '4분', Eighth: '8분',
  '16th': '16분', '32nd': '32분', '64th': '64분', '128th': '128분', '256th': '256분' }
export function rhythmicValue(rhythm) {
  const tuplet = one(rhythm, 'PrimaryTuplet')
  return {
    duration: textOf(rhythm, 'NoteValue') || 'Quarter',
    dots: Number(attr(one(rhythm, 'AugmentationDot'), 'count')),
    numerator: Number(attr(tuplet, 'num') || 1),
    denominator: Number(attr(tuplet, 'den') || 1),
  }
}
export function writeRhythm(rhythm, { duration, dots = 0, numerator = 1, denominator = 1 }) {
  if (!Object.hasOwn(durations, duration)) throw new Error('음표 길이를 선택하세요.')
  integer(dots, 0, 3, '점 개수')
  integer(numerator, 1, 64, '잇단음표 개수')
  integer(denominator, 1, 64, '기준 음표 개수')
  if (numerator === denominator) one(rhythm, 'PrimaryTuplet')?.remove()
  else {
    const tuplet = child(rhythm, 'PrimaryTuplet')
    tuplet.setAttribute('num', String(numerator))
    tuplet.setAttribute('den', String(denominator))
  }
  if (dots) child(rhythm, 'AugmentationDot').setAttribute('count', String(dots))
  else one(rhythm, 'AugmentationDot')?.remove()
  field(rhythm, 'NoteValue', duration)
}

export function rest(tree, value) {
  const beat = tree.create('Beats'), rhythm = tree.create('Rhythms')
  writeRhythm(rhythm, value)
  field(beat, 'Dynamic', 'MF')
  tree.setLinks(beat, 'Rhythms', [attr(rhythm, 'id')])
  return attr(beat, 'id')
}

export function freeVoice({ voices, line }, pos) {
  if (!line) return pos.voice
  return [0, 1, 2, 3].find(slot => !voices.includes(slot))
}

export function editBeat(pos, op, value) {
  return (tree, score) => {
    const { measure, line, pulse, rhythm, voices, beats, staffSlot, staff, bar } = gpPlace(tree, score, pos,
      op === 'rhythm' ? 'rhythm' : op === 'rest' ? 'beat' : 'voice')
    if (!measure) throw new Error('보표의 마디가 없습니다.')
    // An appended GPIF measure has no counterpart in the original score
    // until the archive reopens the complete bar-and-note edit.
    const voiceBeats = bar?.voices[pos.voice]?.beats ?? []
    if (op === 'dropVoice') keepTies(voiceBeats)
    if (['rest', 'duplicate', 'remove'].includes(op) && voiceBeats[pos.beat]) keepTies([voiceBeats[pos.beat]])
    // The reader can resolve a tie across intervening rests. Check the
    // complete prefix of this voice, including earlier measures. A tie
    // ending on the selected beat is wholly on the left and remains valid.
    if (op === 'insert' || op === 'duplicate') {
      const prefix = staff.bars.slice(0, pos.bar).flatMap(b => b.voices[pos.voice]?.beats ?? [])
      keepTies(prefix.concat(voiceBeats.slice(0, voiceBeats[pos.beat] ? pos.beat + 1 : voiceBeats.length)))
    }
    if (op === 'voice' || !line && op === 'insert') {
      if (voices.length >= 4) throw new Error('한 마디에는 성부를 네 개까지 넣을 수 있습니다.')
      const parts = refs(measure, 'Voices')
      const voice = tree.create('Voices')
      tree.setLinks(voice, 'Beats', [rest(tree, value)])
      const slot = freeVoice({ voices, line }, pos)
      integer(slot, 0, 3, '성부 위치')
      while (parts.length < slot) parts.push('-1')
      parts[slot] = attr(voice, 'id')
      tree.setLinks(measure, 'Voices', parts)
      alignVoices(tree, staffSlot)
    } else if (op === 'dropVoice' && line) {
      if (voices.length <= 1) throw new Error('마지막 성부는 남겨 두세요.')
      const parts = refs(measure, 'Voices')
      parts[pos.voice] = '-1'
      while (parts.at(-1) === '-1') parts.pop()
      tree.setLinks(measure, 'Voices', parts)
      alignVoices(tree, staffSlot)
    } else if (op === 'rhythm' && rhythm) writeRhythm(rhythm, value)
    else if (op === 'rest' && pulse) tree.setLinks(pulse, 'Notes', [])
    else if (line && ['insert', 'duplicate', 'remove'].includes(op)) {
      const ids = refs(line, 'Beats'), i = beats[pos.beat]
      if (i === undefined && op !== 'insert') throw new Error('편집할 박을 선택하세요.')
      if (op === 'remove') {
        if (beats.length <= 1) throw new Error('마지막 박은 쉼표로 바꾸세요.')
        ids.splice(i, 1)
      } else ids.splice(i === undefined ? ids.length : i + 1, 0, op === 'insert' ? rest(tree, value) : ids[i])
      tree.setLinks(line, 'Beats', ids)
    } else throw new Error('편집할 박을 선택하세요.')
  }
}
