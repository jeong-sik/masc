import { keepTies, relocateEvents, writtenBeats } from './gp-continuity.mjs'
import { copyBarSettings } from './gp-harmony-edit.mjs'
import { attr, child, field, gpPlace, integer, one, refs, textOf } from './gp-tree.mjs'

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

// The GP reader chains each voice to the same numbered slot in the
// following measure, including through empty measures. Change the width
// of the staff once, preserving holes and every occupied slot.
export function alignVoices(tree, staffSlot) {
  const rows = tree.masters.map(master => {
    const bar = tree.at(master, 'Bars', staffSlot)
    return { master, slots: refs(bar, 'Voices') }
  })
  const width = rows.reduce((n, row) => Math.max(n, row.slots.findLastIndex(id => id !== '-1') + 1), 1)
  for (const { master, slots } of rows) {
    if (slots.length === width) continue
    const measure = tree.at(master, 'Bars', staffSlot, true)
    if (!measure) throw new Error('이 보표의 마디를 찾을 수 없습니다.')
    while (slots.length < width) slots.push('-1')
    tree.setLinks(measure, 'Voices', slots.slice(0, width))
  }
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

// A bar reference has a single staff. A voice also belongs to one bar.
// Clone both when duplicating a measure, while beats still use copy-on-write.
export function anotherBar(tree, id, blank) {
  if (id === '-1') return id
  const bar = tree.create('Bars', tree.row('Bars', id))
  if (blank) {
    for (const tag of ['SimileMark', 'XProperties']) one(bar, tag)?.remove()
    tree.setLinks(bar, 'Voices', Array(Math.max(1, refs(bar, 'Voices').length)).fill('-1'))
  } else tree.setLinks(bar, 'Voices', refs(bar, 'Voices').map(voiceId =>
    voiceId === '-1' ? voiceId : attr(tree.create('Voices', tree.row('Voices', voiceId)), 'id')))
  return attr(bar, 'id')
}

export function editMeasure(index, op) {
  return (tree, score) => {
    const current = tree.masters[index]
    if (!current) throw new Error('편집할 마디를 선택하세요.')
    if (op === 'remove' || op === 'duplicate') keepTies(writtenBeats(score, index))
    if (op === 'remove') {
      if (tree.masters.length === 1) throw new Error('마지막 한 마디는 지울 수 없습니다.')
      current.remove()
      relocateEvents(tree, index, -1)
      if (index === 0) one(one(tree.root, 'MasterTrack'), 'Anacrusis')?.remove()
    } else if (op === 'insert' || op === 'duplicate') {
      keepTies(writtenBeats(score, 0, index))
      const copy = current.cloneNode(true)
      for (const key of ['Repeat', 'AlternateEndings', 'Directions', 'Section', 'DoubleBar']) one(copy, key)?.remove()
      if (op === 'insert') one(copy, 'Fermatas')?.remove()
      tree.setLinks(copy, 'Bars', refs(copy, 'Bars').map(id => anotherBar(tree, id, op === 'insert')))
      current.after(copy)
      if (op === 'duplicate') copyBarSettings(tree, current, tree, copy)
      relocateEvents(tree, index + 1, 1)
    } else throw new Error('마디 편집 방법을 선택하세요.')
    return ({ score }) => {
      const length = tree.masters.length + (op === 'remove' ? -1 : 1)
      if (score.masterBars.length !== length || score.tracks.some(t => t.staves.some(s => s.bars.length !== length)))
        throw new Error('다시 연 파일에서 보표마다 마디 수가 다릅니다.')
    }
  }
}
