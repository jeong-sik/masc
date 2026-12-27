import { ticksPerQuarter } from '../score-performance.mjs'
import { integer } from './gp-tree.mjs'
import { quarterLength } from './musicxml-note.mjs'

const pitches = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B']
const accidental = { '': 0, '#': 1, b: -1 }
const denominators = [1, 2, 4, 8, 16, 32, 64]
const durations = [...denominators, 128, 256]
const octave = pitches.length

export function stringName(midi, withOctave = false) {
  return pitches[midi % octave] + (withOctave ? Math.floor(midi / octave) - 1 : '')
}

export function pitchOf(label) {
  const parsed = /^([a-gA-G])([#b]?)(-1|\d)?$/u.exec(label)
  if (!parsed) throw new Error('줄 이름을 확인하세요. 예를 들어 E, Bb, F#3처럼 적습니다.')
  const pitch = pitches.indexOf(parsed[1].toUpperCase()) + accidental[parsed[2]]
  const midi = parsed[3] === undefined ? null : integer(pitch + (Number(parsed[3]) + 1) * octave, 0, 127, '개방현')
  return { pitchClass: (pitch + octave) % octave, midi }
}

export function checkTuning(labels, tuning, capo) {
  if (!Array.isArray(tuning) || tuning.length !== labels.length)
    throw new Error('1번 줄부터 개방현을 ' + labels.length + '개 지정하세요.')
  integer(capo, 0, 127, '카포')
  for (const [i, pitch] of tuning.entries()) {
    integer(pitch, 0, 127 - capo, (i + 1) + '번 줄 개방현')
    if (!labels[i]) continue
    const { midi, pitchClass } = pitchOf(labels[i])
    if (pitch % octave !== pitchClass || midi !== null && pitch !== midi)
      throw new Error((i + 1) + '번 줄 ' + labels[i] + '와 선택한 개방현 ' + stringName(pitch, true) + '의 조율이 다릅니다.')
  }
}

export function meter(numerator, denominator) {
  integer(numerator, 1, 255, '박자표 분자')
  if (!denominators.includes(denominator)) throw new Error('박자표 분모는 ' + denominators.join(', ') + ' 중에서 고르세요.')
  return { numerator, denominator }
}

export const tempoBpm = tempo => integer(tempo, 10, 999, '빠르기(BPM)')
export const fullRest = () => ({ full: true, duration: 1, dots: 0 })

export function noteValue(duration, dots = 0, numerator, denominator) {
  if (!durations.includes(duration)) throw new Error('음가는 ' + durations.join(', ') + ' 중에서 고르세요.')
  integer(dots, 0, 2, '음표의 점 개수')
  if (numerator === undefined && denominator === undefined) return { duration, dots }
  return { duration, dots, tupletNumerator: integer(numerator, 1, 64, '잇단음표 수'),
    tupletDenominator: integer(denominator, 1, 64, '기준 음표 수') }
}

// “8*3:2” is a triplet eighth. R denotes one whole measure of silence,
// even when the meter is not 4/4.
export function readValue(token) {
  if (token === 'R') return fullRest()
  const parts = /^(\d+)(\.{0,2})(?:\*(\d+):(\d+))?$/u.exec(token)
  if (!parts) throw new Error('음가 ' + token + '을 읽을 수 없습니다. 4, 8., 8*3:2 또는 R처럼 적으세요.')
  return parts[3] ? noteValue(Number(parts[1]), parts[2].length, Number(parts[3]), Number(parts[4]))
    : noteValue(Number(parts[1]), parts[2].length)
}

export function writeValue(value) {
  if (value.full) return 'R'
  const tuplet = value.tupletNumerator ? '*' + value.tupletNumerator + ':' + value.tupletDenominator : ''
  return value.duration + '.'.repeat(value.dots) + tuplet
}

// This checks exact notation lengths before GP has a chance to round
// a tuplet, replace a short bar, or change a whole rest into a bar rest.
export function verifyBar({ beats, numerator, denominator }, number) {
  const expected = ticksPerQuarter * 4 * numerator / denominator
  let total = 0
  for (const [index, { value, heads, start, length }] of beats.entries()) {
    if (value.full && (beats.length !== 1 || heads.length))
      throw new Error(number + '마디의 R은 빈 마디 한 개에만 쓸 수 있습니다.')
    const [n, d] = quarterLength({ ...value, hasTuplet: value.tupletNumerator !== undefined })
    const ticks = value.full ? expected : n * ticksPerQuarter / d
    if (!Number.isSafeInteger(ticks) || ticks <= 0)
      throw new Error(number + '마디 ' + (index + 1) + '번째 음가를 GP에 정확히 쓸 수 없습니다.')
    if (start !== undefined && (start !== total || length !== ticks))
      throw new Error(number + '마디 ' + (index + 1) + '번째 박의 실제 위치 또는 길이가 기보와 다릅니다.')
    total += ticks
  }
  if (total !== expected) throw new Error(number + '마디가 ' + numerator + '/' + denominator + '박자에 맞지 않습니다. ' +
    total + ' / ' + expected + '틱입니다. 음가나 한 칸의 글자 수를 확인하세요.',
    { cause: { kind: 'duration', bar: number, total, expected } })
}

// GP's text symbols follow a fret or L. A bare x would lose the
// underlying fret and cannot be checked against the original tuning.
const marks = new Map([
  ['x', ['isDead', true]], ['.', ['isStaccato', true]], ['>', ['accentuated', 1]],
  ['M', ['isPalmMute', true]], ['~', ['vibrato', 1]], ['W', ['vibrato', 2]],
])

export function fretTokens(text, string, line, bar) {
  const result = []
  const fail = (at, message) => {
    throw new Error(line + '행 ' + bar + '마디 ' + (at + 1) + '번째 칸의 ' + message,
      { cause: { kind: 'symbol', line, bar, column: at + 1 } })
  }
  const digits = /\d+|L/uy
  let pos = 0
  while (pos < text.length) {
    if (text[pos] === '-') { pos++; continue }
    const start = pos
    digits.lastIndex = start
    const match = digits.exec(text)
    if (!match) fail(pos, '기호 “' + text[pos] + '”를 읽을 수 없습니다. 줄은 -로, 프렛은 숫자로 적으세요.')
    const number = match[0]
    const note = number === 'L' ? { string, isTieDestination: true } : { string, fret: Number(number) }
    if (number.length > 1 && number[0] === '0') fail(pos, '프렛을 구분할 수 없습니다. 숫자 사이에 -를 넣으세요.')
    if (note.fret > 127) fail(pos, '프렛이 MIDI 음역을 벗어납니다.')
    pos += number.length
    while (marks.has(text[pos])) {
      const [field, value] = marks.get(text[pos])
      if (Object.hasOwn(note, field)) fail(pos, '주법 기호가 겹칩니다.')
      note[field] = value
      pos++
    }
    if (pos < text.length && text[pos] !== '-') fail(pos, '기호 “' + text[pos] + '”를 프렛 뒤에서 읽을 수 없습니다.')
    result.push({ start, end: pos, numberEnd: start + number.length, note })
  }
  return result
}

export function writeFret(note) {
  let text = note.isTieDestination ? 'L' : String(note.fret)
  for (const [mark, [field, value]] of marks) if (note[field] === value) text += mark
  return text
}
