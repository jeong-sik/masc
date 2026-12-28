import { attr, child, field, gpPlace, integer, property, refs, setProperty, textOf } from './gp-tree.mjs'
import { drumEdit } from './gp-drum-notation.mjs'
import { writtenInstrument } from './gp-transpose-instrument.mjs'

const spelling = ['C','C#','D','D#','E','F','F#','G','G#','A','A#','B']
const offsets = { '8va': -12, '8vb': 12, '15ma': -24, '15mb': 24 }

export function pitchProperty(head, name, pitch) {
  const value = setProperty(head, name, 'Pitch', '')
  const text = spelling[(pitch % 12 + 12) % 12]
  field(value, 'Step', text[0])
  field(value, 'Accidental', text.slice(1))
  field(value, 'Octave', Math.floor(pitch / 12))
}

export function noteAt(score, pos) {
  return score.tracks[pos.track]?.staves[pos.staff]?.bars[pos.bar]?.voices[pos.voice]?.beats[pos.beat]?.notes[pos.note]
}

export function editPitch(pos, action, input) {
  return editHeads(pos, action, [input])
}

// Detach a shared GPIF beat once for the entire chord. The source score
// still has its original notes until the archive reopens the new bytes.
export function addPitches(pos, inputs) {
  if (!inputs.length) throw new Error('입력할 음을 고르세요.')
  return editHeads(pos, 'add', inputs)
}

function writePosition(target, input, staff, instrument, used) {
  if (!instrument) {
    const value = integer(input.midi + staff.transpositionPitch, 0, 127, '악기 음높이')
    setProperty(target, 'Octave', 'Number', Math.floor(value / 12))
    setProperty(target, 'Tone', 'Step', value % 12)
    return input.midi
  }
  const string = integer(input.string, 1, staff.tuning.length, '줄 번호')
  const fret = integer(input.fret, 0, instrument.frets - instrument.capo, '카포 기준 프렛')
  const fromBass = staff.tuning.length - string
  if (used.has(fromBass)) throw new Error('이 줄에 이미 음표가 있습니다.')
  used.add(fromBass)
  setProperty(target, 'String', 'String', fromBass)
  setProperty(target, 'Fret', 'Fret', fret)
  return staff.tuning[string - 1] + staff.capo + fret - staff.transpositionPitch
}

function editHeads(pos, action, inputs) {
  return (tree, score) => {
    const adding = action === 'add'
    const { pulse, staff, part, notes, head, measure } = gpPlace(tree, score, pos, adding ? 'beat' : 'note')
    if (!pulse || !adding && !head) throw new Error('음표 또는 박을 먼저 고르세요.')
    const ids = refs(pulse, 'Notes')
    const selected = noteAt(score, pos)
    if (!adding && (selected?.isTieDestination || selected?.isTieOrigin))
      throw new Error('붙임줄을 먼저 푼 뒤 이 음표를 바꾸세요.')
    const drums = staff.isPercussion ? drumEdit(part, staff.track, pos, action) : null
    if (action === 'remove') {
      ids.splice(notes[pos.note], 1)
      tree.setLinks(pulse, 'Notes', ids)
      return drums?.check
    }
    if (!adding && action !== 'move') throw new Error('지원하지 않는 음표 편집입니다.')
    const instrument = writtenInstrument(tree, score, pos)
    const used = new Set()
    if (instrument) for (const index of notes) {
      if (!adding && index === notes[pos.note]) continue
      used.add(Number(textOf(property(tree.row('Notes', ids[index]), 'String'), 'String')))
    }
    const checks = inputs.map((input, i) => {
      const target = adding ? tree.create('Notes') : head
      const where = { ...pos, note: adding ? notes.length + i : pos.note }
      let midi, checkDrum
      if (drums) {
        checkDrum = drums.write(target, input, adding ? null : selected)
      } else {
        midi = integer(writePosition(target, input, staff, instrument, used), 0, 127, '음높이')
        const display = midi - staff.displayTranspositionPitch + (offsets[textOf(pulse, 'Ottavia')] ?? 0)
          + (offsets[textOf(measure, 'Ottavia')] ?? 0)
        pitchProperty(target, 'ConcertPitch', midi)
        pitchProperty(target, 'TransposedPitch', display)
        setProperty(target, 'Midi', 'Number', midi)
        if (adding) field(target, 'InstrumentArticulation', 0)
      }
      if (adding) ids.push(attr(target, 'id'))
      return reopened => {
        const note = noteAt(reopened.score, where)
        if (note?.isTieOrigin || note?.isTieDestination)
          throw new Error('이 음표가 기존 붙임줄에 이어집니다. 먼저 붙임줄을 풀어 주세요.')
        if (checkDrum) return checkDrum(note)
        if (!note || note.realValueWithoutHarmonic !== midi) throw new Error('저장 후 음높이가 바뀌어 편집을 중단했습니다.')
        if (instrument && (note.string !== note.beat.voice.bar.staff.tuning.length + 1 - input.string ||
            note.fret !== input.fret))
          throw new Error('다시 연 악보의 줄이나 프렛이 달라 편집을 취소했습니다.')
      }
    })
    if (adding) tree.setLinks(pulse, 'Notes', ids)
    return reopened => {
      for (const check of checks) check(reopened)
      drums?.check(reopened)
    }
  }
}

// An unfretted instrument has no assigned string on either attack.
export const tieMatches = (a, b) => a.realValue === b.realValue && Object.is(a.string, b.string)

// A tie is one operation on two attacks. Ties elsewhere in a longer
// chain live on the other end of each note and must survive this edit.
export function tieForward(pos) {
  return (tree, score) => {
    const current = noteAt(score, pos)
    if (!current) throw new Error('붙임줄을 시작할 음표를 선택하세요.')
    const on = !current.isTieOrigin
    const next = on ? current.beat.nextBeat : current.tieDestination?.beat
    const other = next?.notes.findIndex(note => on
      ? tieMatches(note, current)
      : note === current.tieDestination)
    if (other === undefined || other < 0) throw new Error('바로 다음 박에 같은 높이와 줄의 음표가 필요합니다.')
    const nextPos = { ...pos, bar: next.voice.bar.index, voice: next.voice.index, beat: next.index, note: other }
    if (on && next.notes[other].isTieDestination) throw new Error('다음 음표에 연결된 붙임줄을 먼저 풀어 주세요.')
    for (const [address, side] of [[pos, 'origin'], [nextPos, 'destination']]) {
      const { head } = gpPlace(tree, score, address, 'note')
      const tie = child(head, 'Tie')
      const opposite = side === 'origin' ? 'destination' : 'origin'
      if (!tie.hasAttribute(opposite)) tie.setAttribute(opposite, 'false')
      tie.setAttribute(side, String(on))
      if (!on && attr(tie, opposite) !== 'true') tie.remove()
    }
    return reopened => {
      if (noteAt(reopened.score, pos)?.isTieOrigin !== on || noteAt(reopened.score, nextPos)?.isTieDestination !== on)
        throw new Error('붙임줄이 다른 음표로 연결되어 편집을 중단했습니다.')
    }
  }
}

export function setTrill(pos, pitch) {
  return (tree, score) => {
    const { head } = gpPlace(tree, score, pos, 'note')
    if (!head) throw new Error('트릴을 넣을 음표를 고르세요.')
    if (pitch !== null) integer(pitch, 0, 127, '트릴 음높이')
    field(head, 'Trill', pitch)
  }
}

export function checkHarmonicFret(fret) {
  if (!Number.isFinite(fret) || fret <= 0 || fret > 24) throw new Error('하모닉스 위치는 0보다 크고 24프렛 이내여야 합니다.')
}

export function setHarmonicFret(pos, fret) {
  return (tree, score) => {
    const { head } = gpPlace(tree, score, pos, 'note')
    if (!property(head, 'HarmonicType')) throw new Error('하모닉스 종류를 먼저 정하세요.')
    checkHarmonicFret(fret)
    setProperty(head, 'HarmonicFret', 'HFret', fret)
  }
}
