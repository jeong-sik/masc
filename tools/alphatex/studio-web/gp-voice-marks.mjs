import { beatMarks, checkPitchCurve, noteMarks, pitchCurve, readMark, setMark, setPitchCurve, stringMark } from './gp-marks.mjs'
import { checkHarmonicFret, setHarmonicFret } from './gp-pitches.mjs'
import { editBatch, integer, property, textOf } from './gp-tree.mjs'

// Clipboard keys are a subset of the editor's existing menus. A new
// inspector control does not automatically become transferable.
const choices = (items, keys) => new Map(items.filter(item => keys.includes(item.key)).map(item => [item.key, item]))
const notes = choices(noteMarks, ['Accent', 'Vibrato', 'Ornament', 'LeftFingering', 'RightFingering', 'ShowStringNumber',
  'HopoOrigin', 'SlideIn', 'SlideOut', 'HarmonicType'])
const harmonic = notes.get('HarmonicType')
const beats = choices(beatMarks, ['PickStroke', 'Slapped', 'Popped', 'VibratoWTremBar', 'Hairpin', 'Fadding', 'Wah'])
notes.set('Bend', { key: 'Bend', label: '벤드', arm: false })
beats.set('Whammy', { key: 'Whammy', label: '트레몰로 암', arm: true })
const stringBeats = new Set(['PickStroke', 'Slapped', 'Popped', 'VibratoWTremBar'])
const pitched = new Set(['LeftFingering', 'RightFingering', 'Vibrato', 'Ornament'])
const staccato = noteMarks.find(item => item.key === 'Staccato')

function read(place, menu) {
  const result = {}
  for (const item of menu.values()) {
    const value = item.arm === undefined ? readMark(place, item) : pitchCurve(place, item.arm, { exact: true })
    if (value) result[item.key] = value
  }
  return result
}

export function noteArticulation(head, note, model) {
  // The GP reader reduces combined accents to a single value. Refuse
  // unknown bits and overlapping accents before that loss reaches a copy.
  const marks = read({ head }, notes)
  const type = marks.HarmonicType
  const contact = property(head, 'HarmonicFret')
  if (type || contact || note.harmonicType) {
    const fret = Number(textOf(contact, 'HFret'))
    if (!type || !Object.hasOwn(harmonic.options, type) || model.HarmonicType[type] !== note.harmonicType ||
        fret !== note.harmonicValue)
      throw new Error('하모닉스 종류와 위치를 원래 악보와 같은 값으로 읽지 못했습니다.')
    marks.HarmonicType = { type, fret, pitch: note.realValue }
  }
  const flag = readMark({ head }, staccato) ? staccato.mask : 0
  if (Number(textOf(head, 'Accent')) !== (Number(marks.Accent ?? 0) | flag))
    throw new Error('겹친 강세나 알 수 없는 주법이 있는 음은 따로 옮길 수 없습니다.')
  const slides = Number(marks.SlideIn ?? 0) | Number(marks.SlideOut ?? 0)
  if (Number(textOf(property(head, 'Slide'), 'Flags')) !== slides ||
      !!marks.SlideIn !== !!note.slideInType || !!marks.SlideOut !== !!note.slideOutType ||
      !!marks.HopoOrigin !== !!note.isHammerPullOrigin || !!marks.Bend !== !!note.hasBend)
    throw new Error('슬라이드나 해머온·풀오프, 벤드를 원래 악보와 같은 값으로 읽지 못했습니다.')
  return marks
}

export function beatArticulation(pulse, beat) {
  const marks = read({ pulse }, beats)
  if (!!marks.Whammy !== !!beat.hasWhammyBar)
    throw new Error('트레몰로 암의 곡선을 원래 악보와 같은 값으로 읽지 못했습니다.')
  return marks
}

function checkHarmonic(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value) || Object.keys(value).length !== 3 ||
      typeof value.type !== 'string' || !Object.hasOwn(harmonic.options, value.type))
    throw new Error('복사한 하모닉스의 종류, 위치와 음높이를 확인하세요.')
  checkHarmonicFret(value.fret)
  integer(value.pitch, 0, 127, '하모닉스 음높이')
}

function check(marks, menu, fretted, drums) {
  if (!marks || typeof marks !== 'object' || Array.isArray(marks))
    throw new Error('복사한 주법 목록을 확인하세요.')
  for (const [key, value] of Object.entries(marks)) {
    const item = menu.get(key)
    if (!item) throw new Error('복사한 악보에 옮길 수 없는 주법이 있습니다.')
    if (item === harmonic) checkHarmonic(value)
    else if (item.arm !== undefined) checkPitchCurve(value, item.arm)
    else if (item.options ? typeof value !== 'string' || !Object.hasOwn(item.options, value) : value !== true)
      throw new Error('복사한 악보에 옮길 수 없는 주법이나 값이 있습니다.')
    if (!fretted && (item.arm !== undefined || stringMark(key) || stringBeats.has(key)))
      throw new Error(item.label + ' 기호는 줄이 있는 악기에만 옮길 수 있습니다.')
    if (drums && pitched.has(key)) throw new Error(item.label + ' 기호는 드럼에 옮길 수 없습니다.')
  }
}

export function checkArticulation(beat, fretted, drums) {
  check(beat.marks, beats, fretted, drums)
  for (const note of beat.notes) check(note.marks, notes, fretted, drums)
}

export function markLabels(data) {
  const labels = new Set()
  for (const bar of data.bars) for (const beat of bar.beats) {
    for (const key of Object.keys(beat.marks)) labels.add(beats.get(key).label)
    for (const note of beat.notes) {
      if (note.palmMute) labels.add('팜 뮤트')
      if (note.staccato) labels.add(staccato.label)
      if (note.ghost) labels.add('고스트 노트')
      for (const key of Object.keys(note.marks)) labels.add(notes.get(key).label)
    }
  }
  return [...labels].join(', ')
}

// Work only on the locally generated GP. The caller compares all decoded
// values before the receiver can prepare the real destination edit.
export function restoreArticulation(archive, data, target) {
  const commands = []
  function collect(pos, marks, menu) {
    for (const [key, value] of Object.entries(marks)) {
      const item = menu.get(key)
      if (item === harmonic) commands.push(setMark(pos, key, value.type), setHarmonicFret(pos, value.fret))
      else if (item.arm !== undefined) commands.push(setPitchCurve(pos, item.arm, value))
      else commands.push(setMark(pos, key, value))
    }
  }
  for (const [bar, measure] of data.bars.entries()) for (const [beat, row] of measure.beats.entries()) {
    checkArticulation(row, target.isStringed, target.isPercussion)
    const pos = { track: 0, staff: 0, voice: 0, bar, beat, note: 0 }
    collect(pos, row.marks, beats)
    for (const [note, head] of row.notes.entries()) collect({ ...pos, note }, head.marks, notes)
  }
  if (!commands.length) return
  archive.edit((tree, score) => {
    const indexed = editBatch(tree)
    for (const write of commands) write(indexed, score)
  })
}
