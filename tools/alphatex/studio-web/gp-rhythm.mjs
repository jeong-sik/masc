import { attr, child, children, field, gpPlace, integer, one, refs, textOf } from './gp-tree.mjs'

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
function writeRhythm(rhythm, { duration, dots = 0, numerator = 1, denominator = 1 }) {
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

function rest(tree, value) {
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
    const { measure, line, pulse, rhythm, voices, beats } = gpPlace(tree, score, pos,
      op === 'rhythm' ? 'rhythm' : op === 'rest' ? 'beat' : 'voice')
    if (!measure) throw new Error('보표의 마디가 없습니다.')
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
    } else if (op === 'dropVoice' && line) {
      if (voices.length <= 1) throw new Error('마지막 성부는 남겨 두세요.')
      const parts = refs(measure, 'Voices')
      parts[pos.voice] = '-1'
      while (parts.at(-1) === '-1') parts.pop()
      tree.setLinks(measure, 'Voices', parts)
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
function anotherBar(tree, id, blank) {
  if (id === '-1') return id
  const bar = tree.create('Bars', tree.row('Bars', id))
  if (blank) {
    for (const tag of ['SimileMark', 'XProperties']) one(bar, tag)?.remove()
    tree.setLinks(bar, 'Voices', ['-1'])
  } else tree.setLinks(bar, 'Voices', refs(bar, 'Voices').map(voiceId =>
    voiceId === '-1' ? voiceId : attr(tree.create('Voices', tree.row('Voices', voiceId)), 'id')))
  return attr(bar, 'id')
}

// Master and track automations use zero-based measure indices. Sync points
// can store the index inside their value. Do not move an earlier tempo.
function relocateEvents(tree, index, delta) {
  for (const automation of Array.from(tree.doc.getElementsByTagName('Automation'))) {
    const nested = one(one(automation, 'Value'), 'BarIndex')
    const bar = one(automation, 'Bar')
    const original = Number((nested ?? bar)?.textContent)
    if (!Number.isInteger(original) || original < index) continue
    if (delta < 0 && original === index) {
      if (index === 0 && textOf(automation, 'Type') === 'Tempo' && Number(textOf(automation, 'Position')) === 0) {
        const next = children(automation.parentElement, 'Automation').some(item => textOf(item, 'Type') === 'Tempo'
          && Number(textOf(item, 'Bar')) === 1 && Number(textOf(item, 'Position')) === 0)
        if (!next) continue
      }
      automation.remove()
    } else for (const target of [nested, bar]) {
      if (target && Number(target.textContent) === original) target.textContent = String(original + delta)
    }
  }
}

export function editMeasure(index, op) {
  return tree => {
    const current = tree.masters[index]
    if (!current) throw new Error('편집할 마디를 선택하세요.')
    if (op === 'remove') {
      if (tree.masters.length === 1) throw new Error('마지막 한 마디는 지울 수 없습니다.')
      current.remove()
      relocateEvents(tree, index, -1)
      if (index === 0) one(one(tree.root, 'MasterTrack'), 'Anacrusis')?.remove()
    } else if (op === 'insert' || op === 'duplicate') {
      const copy = current.cloneNode(true)
      for (const key of ['Repeat', 'AlternateEndings', 'Directions', 'Section', 'DoubleBar']) one(copy, key)?.remove()
      if (op === 'insert') one(copy, 'Fermatas')?.remove()
      tree.setLinks(copy, 'Bars', refs(copy, 'Bars').map(id => anotherBar(tree, id, op === 'insert')))
      current.after(copy)
      relocateEvents(tree, index + 1, 1)
    } else throw new Error('마디 편집 방법을 선택하세요.')
    return ({ score }) => {
      const length = tree.masters.length + (op === 'remove' ? -1 : 1)
      if (score.masterBars.length !== length || score.tracks.some(t => t.staves.some(s => s.bars.length !== length)))
        throw new Error('다시 연 파일에서 보표마다 마디 수가 다릅니다.')
    }
  }
}
