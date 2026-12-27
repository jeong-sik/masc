import { inspectShape } from './chord-shapes.mjs'
import { integer } from './gp-tree.mjs'
import { writtenInstrument } from './gp-transpose-instrument.mjs'

// GPIF stores a zero-based baseFret. alphaTab draws five fret intervals,
// plus an open-string row. The editor displays the first numbered fret.
export const fretRows = 5
export const fingerNames = new Map([
  ['', '미지정'], ['Index', '1 검지'], ['Middle', '2 중지'], ['Ring', '3 약지'], ['Pinky', '4 소지'], ['Thumb', '엄지'],
])
const hand = ['Index', 'Middle', 'Ring', 'Pinky']
const highPitch = 127

export function diagramInstrument(tree, score, pos) {
  const source = writtenInstrument(tree, score, pos)
  if (!source) return null
  const transpose = score.tracks[pos.track].staves[pos.staff].transpositionPitch
  const tuning = source.tuning.map(open => open - transpose)
  for (const open of tuning) integer(open + source.capo, 0, highPitch, '개방현 실음')
  return { ...source, tuning }
}

export function notesFor(instrument, strings) {
  if (!instrument || strings.length !== instrument.tuning.length)
    throw new Error('도표와 보표의 줄 수가 다릅니다. 이 악기의 운지를 다시 고르세요.')
  const notes = []
  for (const [index, fret] of strings.entries()) {
    const string = index + 1
    integer(fret, -1, instrument.frets - instrument.capo, string + '번 줄 프렛')
    if (fret < 0) continue
    const pitch = instrument.tuning[index] + instrument.capo + fret
    integer(pitch, 0, highPitch, string + '번 줄 실음')
    notes.push({ string, fret, pitch })
  }
  return notes
}

export function beatPositions(instrument, beat) {
  const strings = instrument.tuning.map(() => -1)
  for (const note of beat.notes) {
    if (note.isDead) continue
    const index = instrument.tuning.length - note.string
    if (!note.isStringed || strings[index] !== -1 || note.fret < 0)
      throw new Error('한 줄에 프렛 하나씩 적힌 박을 고르세요.')
    strings[index] = note.fret
  }
  const notes = notesFor(instrument, strings)
  if (!notes.length) throw new Error('이 박에는 읽을 수 있는 운지가 없습니다.')
  return notes
}

export function positionsOf(instrument, notes) {
  if (!notes.length) return []
  const strings = instrument.tuning.map(() => -1)
  for (const { string, fret } of notes) strings[string - 1] = fret
  return strings
}

export function suggestedFingers(shape, length) {
  const values = Array(length).fill('')
  if (shape.groups.length <= hand.length) {
    shape.groups.forEach((group, i) => {
      for (const string of group.strings) values[string - 1] = hand[i]
    })
  }
  return values
}

export function fingerGroups(strings, fingers) {
  if (!Array.isArray(fingers) || fingers.length !== strings.length)
    throw new Error('각 줄에 쓸 손가락을 확인하세요.')
  const groups = new Map()
  for (const [i, finger] of fingers.entries()) {
    if (!fingerNames.has(finger)) throw new Error('목록에 있는 손가락을 고르세요.')
    if (!finger) continue
    const fret = strings[i]
    if (fret < 1) throw new Error('누르는 줄에만 손가락을 지정하세요.')
    if (!groups.has(finger)) groups.set(finger, { finger, fret, strings: [] })
    const group = groups.get(finger)
    if (fret !== group.fret) throw new Error('한 손가락으로 서로 다른 프렛을 누를 수 없습니다.')
    group.strings.push(i + 1)
  }
  for (const group of groups.values()) {
    const span = strings.slice(group.strings[0] - 1, group.strings.at(-1))
    if (span.some(fret => fret >= 0 && fret < group.fret))
      throw new Error('바레 사이에 개방현이나 더 낮은 프렛이 있습니다.')
  }
  return [...groups.values()]
}

export const startFret = shape => shape.high > fretRows ? shape.low : 1

export function checkWindow(instrument, shape, first) {
  integer(first, 1, Math.max(1, instrument.frets - instrument.capo), '첫 프렛')
  if (shape.low && (shape.low < first || shape.high >= first + fretRows))
    throw new Error('누른 프렛이 모두 도표의 다섯 칸 안에 오도록 첫 프렛이나 운지를 바꾸세요.')
}

export function checkedDiagram(tree, score, pos, value) {
  const { name, strings = [] } = value
  if (typeof name !== 'string' || !name.trim() || /\p{Cc}/u.test(name))
    throw new Error('한 줄로 코드 이름을 적어 주세요.')
  if (!Array.isArray(strings)) throw new Error('줄별 프렛을 확인하세요.')
  const hasShape = strings.length > 0
  const { showName = true, showDiagram = hasShape, showFingering = hasShape } = value
  if (![showName, showDiagram, showFingering].every(flag => typeof flag === 'boolean') ||
      !showName && !showDiagram || !hasShape && (showDiagram || showFingering))
    throw new Error('이름이나 운지 도표가 보이도록 표시 설정을 확인하세요.')
  const chord = { name: name.trim(), strings, showName, showDiagram, showFingering }
  if (!hasShape) {
    const { firstFret = 1, fingers = [] } = value
    if (firstFret !== 1 || !Array.isArray(fingers) || fingers.length)
      throw new Error('운지가 없는 코드에는 프렛과 손가락을 지정할 수 없습니다.')
    return { ...chord, firstFret, fingers }
  }
  const instrument = diagramInstrument(tree, score, pos)
  const shape = inspectShape(notesFor(instrument, strings))
  if (!shape.notes.length) throw new Error('프렛을 누르거나 이름만 저장하세요.')
  const { firstFret = startFret(shape), fingers = suggestedFingers(shape, strings.length) } = value
  checkWindow(instrument, shape, firstFret)
  fingerGroups(strings, fingers)
  return { ...chord, firstFret, fingers }
}
