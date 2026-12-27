import { addRational, rationalToNumber, reduceRational, subRational } from '../exact-time.mjs'
import { alignVoices, durations, rest } from './gp-rhythm.mjs'
import { attr, gpPlace, integer, refs } from './gp-tree.mjs'
import { quarterLength } from './musicxml-note.mjs'

const fraction = ([n, d]) => d === 1n ? String(n) : n + '/' + d
const length = beat => quarterLength(beat).map(BigInt)
const within = (n, high) => Number.isInteger(n) && n >= 1 && n <= high
// The GP rhythm palette is ordered from a whole note through a 256th.
const figures = new Map(Object.keys(durations).map((name, i) => [2 ** i, name]))
const perQuarter = BigInt(Math.max(...figures.keys()) / 4)

// Only use ordinary dotted rests that resolve to a whole number of
// 256ths. Every remainder is then writable down to the shortest rest.
const values = Array.from(figures, ([duration, name]) => [0, 1, 2].flatMap(dots => {
  const [n, d] = length({ duration, dots })
  return n * perQuarter % d ? [] : [{ units: Number(n * perQuarter / d), value: { duration: name, dots } }]
})).flat().sort((a, b) => b.units - a.units)

export function ordinaryRests([n, d]) {
  if (n < 0n || n * perQuarter % d) return null
  let left = Number(n * perQuarter / d)
  const result = []
  for (const { value, units } of values) {
    while (left >= units) {
      result.push(value)
      left -= units
    }
  }
  return result
}

// A group of N notes in the time of D has a scale of D/N. Complete
// each ratio on the coarsest common subdivision that fits this bar.
// For example, a triplet eighth and a quintuplet eighth in 1/4
// leave 4/15 of a quarter, filled by 1/6 and 1/10 respectively.
function mixedTuplets(beats, remaining) {
  const groups = new Map()
  for (let i = beats.length - 1; i >= 0; i--) {
    const beat = beats[i]
    if (!beat.hasTuplet || beat.graceType) continue
    const numerator = beat.tupletNumerator, denominator = beat.tupletDenominator
    const [count, size] = reduceRational(BigInt(numerator), BigInt(denominator))
    const key = fraction([count, size])
    const group = groups.get(key) ?? { count, size, numerator, denominator, written: [0n, 1n] }
    group.written = addRational(group.written, length({ duration: beat.duration, dots: beat.dots }))
    groups.set(key, group)
  }
  grid: for (let units = 1n; units <= perQuarter; units *= 2n) {
    let left = remaining
    const rests = []
    for (const { count, size, numerator, denominator, written: [n, d] } of groups.values()) {
      if (units % d) continue grid
      const missing = (count - n * units / d % count) % count
      left = subRational(left, [missing * size, units * count])
      if (left[0] < 0n) continue grid
      for (const value of ordinaryRests([missing, units])) rests.push({ ...value, numerator, denominator })
    }
    const tail = ordinaryRests(left)
    if (tail) return rests.concat(tail)
  }
  return null
}

export function planRests(beats, remaining) {
  if (!beats.length) return [{ duration: 'Whole' }]
  const last = beats.at(-1)
  const group = last.tupletGroup
  if (group && !group.isFull && group.beats.length < last.tupletNumerator && figures.has(last.duration)
      && group.beats.every(b => b.duration === last.duration && b.dots === last.dots)) {
    const numerator = last.tupletNumerator, denominator = last.tupletDenominator
    const count = numerator - group.beats.length
    const [n, d] = length(last)
    const tail = ordinaryRests(subRational(remaining, [BigInt(count) * n, d]))
    if (tail) {
      const value = { duration: figures.get(last.duration), dots: last.dots, numerator, denominator }
      return [...Array(count).fill(value), ...tail]
    }
  }
  return ordinaryRests(remaining) ?? mixedTuplets(beats, remaining)
}

function invalid(reason) {
  return { status: 'invalid', reason, numerator: null, denominator: null, used: null, capacity: null,
    remaining: null, usedText: '—', capacityText: '—', remainingText: '—' }
}

function inspect(score, { track, staff, bar, voice }) {
  const master = score.masterBars[bar], measure = score.tracks[track]?.staves[staff]?.bars[bar]
  if (![track, staff, bar, voice].every(Number.isInteger) || voice < 0 || voice >= 4 || !master || !measure)
    return invalid('트랙과 보표, 마디, 성부를 다시 선택하세요.')
  const { timeSignatureNumerator: numerator, timeSignatureDenominator: denominator } = master
  if (!within(numerator, 255) || !figures.has(denominator)) return invalid('박자표를 확인하세요.')
  const capacity = reduceRational(BigInt(numerator * 4), BigInt(denominator))
  // A -1 voice slot has a synthetic quarter in the reader. An explicit
  // whole rest instead occupies the actual meter, including e.g. 3/4.
  const beats = (measure.voices[voice]?.beats ?? []).filter(b => !b.isEmpty || b.notes.length)
  let used = [0n, 1n]
  for (const beat of beats) {
    if (beat.graceType) continue
    if ((!figures.has(beat.duration) && beat.duration !== -2 && beat.duration !== -4)
        || !within(beat.dots + 1, 4) || beat.hasTuplet
          && (!within(beat.tupletNumerator, 64) || !within(beat.tupletDenominator, 64)))
      return invalid('음표 길이와 잇단음표 비율을 확인하세요.')
    used = addRational(used, length(beat))
  }
  const remaining = subRational(capacity, used)
  const info = { numerator, denominator, used: rationalToNumber(used), capacity: rationalToNumber(capacity),
    remaining: rationalToNumber(remaining), usedText: fraction(used), capacityText: fraction(capacity),
    remainingText: fraction(remaining), reason: '' }
  if (master.isFreeTime) return { ...info, status: 'free', reason: '자유 박자는 그대로 둡니다.' }
  if (measure.simileMark) return { ...info, status: 'simile', reason: '앞 마디 반복 기호는 그대로 둡니다.' }
  if (remaining[0] < 0n)
    return { ...info, status: 'over', reason: '박자표를 ' + fraction([-remaining[0], remaining[1]]) + '박 초과했습니다.' }
  if (master.isAnacrusis) return { ...info, status: 'pickup', reason: '못갖춘마디는 그대로 둡니다.' }
  if (remaining[0] === 0n) return { ...info, status: 'full' }
  const under = { ...info, status: 'under' }
  if (beats.at(-1)?.graceType) return { ...under, reason: '꾸밈음 다음에 본음을 넣으세요.' }
  if (beats.some(b => b.notes.some(note => note.isTieOrigin && note.tieDestination?.beat.voice.bar !== measure)))
    return { ...under, reason: '다음 마디로 이어진 붙임줄 사이에 쉼표를 넣을 수 없습니다.' }
  const rests = planRests(beats, remaining)
  return rests ? { ...under, rests } : { ...under, reason: '남은 박을 정확히 채울 수 없습니다. 점과 잇단음표를 확인하세요.' }
}

export function writtenCapacity(score, pos) {
  const { rests, ...info } = inspect(score, pos)
  return { ...info, fillable: !!rests }
}

export function fillWritten({ track, staff, voice }, first, last) {
  return (tree, score) => {
    const count = score.masterBars.length
    integer(first, 0, count - 1, '시작 마디')
    integer(last, first, count - 1, '끝 마디')
    const changes = []
    for (let bar = first; bar <= last; bar++) {
      const pos = { track, staff, voice, bar }
      const { status, rests, reason } = inspect(score, pos)
      if (status === 'invalid' || status === 'over' || status === 'under' && !rests)
        throw new Error((bar + 1) + '마디 ' + reason, { cause: { ...pos, status } })
      if (rests) changes.push({ pos, rests })
    }
    if (!changes.length) throw new Error('선택한 구간에 쉼표로 채울 마디가 없습니다.')
    let align
    for (const { pos, rests } of changes) {
      const { measure, line, staffSlot } = gpPlace(tree, score, pos, 'voice')
      if (!measure) throw new Error((pos.bar + 1) + '마디의 보표를 찾을 수 없습니다.')
      const target = line ?? tree.create('Voices')
      if (!line) {
        const slots = refs(measure, 'Voices')
        while (slots.length < voice) slots.push('-1')
        slots[voice] = attr(target, 'id')
        tree.setLinks(measure, 'Voices', slots)
        align = staffSlot
      }
      tree.setLinks(target, 'Beats', [...refs(target, 'Beats'), ...rests.map(value => rest(tree, value))])
    }
    if (align !== undefined) alignVoices(tree, align)
    return ({ score: reopened }) => {
      if (reopened.masterBars.length !== count || reopened.tracks.some(t => t.staves.some(s => s.bars.length !== count)))
        throw new Error('다시 연 악보의 마디 수가 달라졌습니다.')
      for (const { pos } of changes) {
        if (inspect(reopened, pos).status !== 'full') throw new Error((pos.bar + 1) + '마디의 박자가 맞지 않습니다.')
      }
    }
  }
}
