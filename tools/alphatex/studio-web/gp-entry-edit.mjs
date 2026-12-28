import { ordinaryRests, writtenCapacity } from './gp-capacity.mjs'
import { editPitch } from './gp-pitches.mjs'
import { durations, editBeat, editMeasure, rhythmicValue } from './gp-rhythm.mjs'
import { gpPlace, integer } from './gp-tree.mjs'
import { writtenInstrument } from './gp-transpose-instrument.mjs'
import { quarterLength } from './musicxml-note.mjs'
import { ticksPerQuarter } from '../score-performance.mjs'

const figures = Object.keys(durations)
const dots = [0, 1, 2, 3]
const atBeat = beat => ({ bar: beat.voice.bar.index, voice: beat.voice.index, beat: beat.index })

// GP numbers from the bass string. The cursor numbers from the top of the TAB.
export function onString(beat, string) {
  if (!beat?.notes.length) return 0
  const fromBass = beat.voice.bar.staff.tuning.length + 1 - string
  return beat.notes.findIndex(note => note.string === fromBass)
}

function length(value) {
  const [n, d] = quarterLength({ duration: 2 ** figures.indexOf(value.duration), dots: value.dots,
    hasTuplet: value.numerator !== value.denominator, tupletNumerator: value.numerator,
    tupletDenominator: value.denominator })
  return n / d
}
const ticks = value => Math.floor(length(value) * ticksPerQuarter)

function rhythmAt({ tree, score }, pos) {
  const { rhythm, bar } = gpPlace(tree, score, pos)
  const previous = bar.voices[pos.voice]?.beats[pos.beat]?.previousBeat
  const source = !rhythm && previous ? gpPlace(tree, score, { ...pos, ...atBeat(previous) }).rhythm : rhythm
  const value = rhythmicValue(source)
  if (!figures.includes(value.duration)) throw new Error('음표 도구에서 지원하는 음가를 먼저 고르세요.')
  return value
}

// Reuse the written rhythm while there is room. At the end of a short
// measure choose the longest fitting figure with the same tuplet ratio.
function fit(value, room) {
  if (length(value) <= room) return value
  let best, bestLength = 0
  for (const duration of figures) for (const count of dots) {
    const candidate = { ...value, duration, dots: count }
    const span = length(candidate)
    if (span <= room && span > bestLength) {
      bestLength = span
      best = candidate
    }
  }
  if (!best) throw new Error('남은 박에 들어갈 음표가 없습니다. 마디의 박자를 확인하세요.')
  return best
}

function emptyValue(current, pos) {
  const meter = writtenCapacity(current.score, pos)
  if (meter.status === 'invalid') throw new Error(meter.reason)
  const value = rhythmAt(current, pos)
  return meter.status === 'free' ? value : fit(value, meter.capacity)
}

function writable(bar) {
  if (bar.simileMark) throw new Error('앞 마디 반복 기호를 먼저 해제하세요.')
}

// The duration used to reserve a string must be that of the note we will
// write. A synthetic beat, a complete rest and the first beat of a new bar
// can all have a different span from the quarter shown by the reader.
export function entrySlot(current, pos) {
  const { tree, score } = current
  const append = pos.bar === score.masterBars.length
  if (append) {
    const previous = score.tracks[pos.track].staves[pos.staff].bars.at(-1).voices[pos.voice]?.beats.at(-1)
    const from = { ...pos, bar: pos.bar - 1, beat: previous?.index ?? 0 }
    const value = emptyValue(current, from)
    return { append, inserted: value, duration: ticks(value), prepare: [editBeat(pos, 'insert', value)] }
  }
  const { bar, pulse } = gpPlace(tree, score, pos)
  const beat = bar.voices[pos.voice]?.beats[pos.beat]
  const prepare = []
  let duration = beat?.displayDuration, inserted, hasTail = false
  if (!pulse) {
    inserted = emptyValue(current, pos)
    // A new voice in a pickup must not push back the first downbeat.
    if (bar.masterBar.isAnacrusis) {
      const pickup = bar.masterBar.calculateDuration()
      if (pickup > 0) inserted = fit(inserted, pickup / ticksPerQuarter)
    }
    duration = ticks(inserted)
    prepare.push(editBeat(pos, 'insert', inserted))
  } else if (beat.isFullBarRest) {
    const meter = writtenCapacity(score, pos)
    if (meter.status === 'invalid') throw new Error(meter.reason)
    const value = rhythmAt(current, pos)
    // A single whole rest spans the meter. In 5/8 the note fills a half
    // and the remaining eighth stays silent. All inserts follow the head.
    if (length(value) !== meter.capacity) {
      const parts = ordinaryRests([BigInt(meter.numerator * 4), BigInt(meter.denominator)])
      if (!parts?.length) throw new Error('온마디 쉼표를 나눌 음가를 먼저 정하세요.')
      const [first, ...tail] = parts
      duration = ticks(first)
      hasTail = tail.length > 0
      prepare.push(editBeat(pos, 'rhythm', first))
      for (const part of tail.reverse()) prepare.push(editBeat(pos, 'insert', part))
    }
  }
  return { bar, beat, duration, prepare, inserted, hasTail }
}

// A missing voice consumes its first figure in this same transaction.
// Subtract that figure before fitting the following rest to the meter.
function followingRest(current, pos, slot, meter) {
  if (slot.beat?.isFullBarRest || !slot.append && meter.status !== 'under' && meter.status !== 'free') return null
  const rhythm = slot.inserted ?? rhythmAt(current, pos)
  if (meter.status === 'free') return rhythm
  const room = (slot.append ? meter.capacity : meter.remaining) - (slot.inserted ? length(rhythm) : 0)
  return room > 0 ? fit(rhythm, room) : null
}

// The device panel and the fretboard both step in written order. Newly
// appended bars inherit the preceding time signature but have no used beats.
export function followingEntry(current, pos, slot, meter) {
  const { bar, beat } = pos
  if (slot.hasTail) return { bar, beat: beat + 1 }
  if (!slot.append) {
    const next = slot.bar.voices[pos.voice]?.beats.find(b => b.index > beat && !b.graceType)
    if (next) return { bar, beat: next.index }
    const following = slot.bar.staff.bars[bar + 1]
    if (following) return { bar: bar + 1, beat: following.voices[pos.voice]?.beats.find(b => !b.graceType)?.index ?? 0 }
  }
  const rest = followingRest(current, pos, slot, meter)
  return rest && { bar, beat: beat + 1, insert: editBeat(pos, 'insert', rest) }
}

// The reader supplies a synthetic beat for an absent voice. Materialize its
// rhythm and the note on the same XML draft, so neither can survive alone.
export function putPitch(current, pos, input, { replace = false, advance = false } = {}) {
  const slot = entrySlot(current, pos)
  const { bar, beat, prepare, append } = slot
  if (!append) writable(bar)
  const { string, fret } = input
  const index = string === undefined ? -1 : onString(beat, string)
  const note = beat?.notes[index]
  if (note && !replace) throw new Error('이 줄에 이미 음표가 있습니다.')
  if (note && note.fret === fret) return null
  const where = { ...pos, note: note ? index : (beat?.notes.length ?? 0) }
  const write = editPitch(where, note ? 'move' : 'add', input)
  let next
  if (advance) {
    const meter = writtenCapacity(current.score, append ? { ...pos, bar: pos.bar - 1 } : pos)
    if (meter.status === 'invalid' || !append && meter.status === 'over') throw new Error(meter.reason)
    next = followingEntry(current, pos, slot, meter)
  }
  return {
    move: { note: where.note },
    next: next ? { bar: next.bar, beat: next.beat, anchor: next.bar, note: 0 } : null,
    change(draft, original) {
      const verifyMeasure = append ? editMeasure(pos.bar - 1, 'insert')(draft, original) : null
      for (const step of prepare) step(draft, original)
      const verifyPitch = write(draft, original)
      next?.insert?.(draft, original)
      return reopened => {
        verifyMeasure?.(reopened)
        verifyPitch(reopened)
        if (next?.insert || slot.hasTail) {
          const after = reopened.score.tracks[pos.track].staves[pos.staff].bars[pos.bar].voices[pos.voice].beats
          if (!after[pos.beat + 1]?.isRest || ['invalid', 'over'].includes(writtenCapacity(reopened.score, pos).status))
            throw new Error('다음 박의 쉼표와 마디 길이를 확인할 수 없어 입력을 취소했습니다.')
        }
        if (beat?.isFullBarRest) {
          const meter = writtenCapacity(reopened.score, pos)
          if (meter.status === 'invalid' || meter.used !== meter.capacity)
            throw new Error('온마디 쉼표를 바꾸면서 마디 길이가 달라져 편집을 취소했습니다.')
        }
      }
    },
  }
}

export function putFret(current, pos, string, fret) {
  const instrument = writtenInstrument(current.tree, current.score, pos)
  if (!instrument) throw new Error('프렛을 입력하려면 줄이 있는 악기를 고르세요.')
  integer(fret, 0, instrument.frets - instrument.capo, '카포 기준 프렛')
  integer(pos.bar, 0, current.score.masterBars.length - 1, '마디')
  return putPitch(current, pos, { string, fret }, { replace: true })
}

function insert(current, pos, automatic) {
  const { tree, score } = current
  const { bar, pulse } = gpPlace(tree, score, pos)
  const meter = writtenCapacity(score, pos)
  if (automatic && ['full', 'pickup', 'simile'].includes(meter.status))
    return { change: editMeasure(pos.bar, 'insert'), move: { bar: pos.bar + 1, beat: 0, note: 0 } }
  writable(bar)
  if (automatic && ['over', 'invalid'].includes(meter.status)) throw new Error(meter.reason)
  const rhythm = pulse ? rhythmAt(current, pos) : emptyValue(current, pos)
  const value = automatic && meter.status === 'under' ? fit(rhythm, meter.remaining) : rhythm
  return { change: editBeat(pos, 'insert', value), move: { beat: pulse ? pos.beat + 1 : 0, note: 0 } }
}

export function entryStep(current, pos, string, key, repeat) {
  const { staff, bar, pulse } = gpPlace(current.tree, current.score, pos)
  const beats = bar.voices[pos.voice]?.beats ?? []
  const beat = beats[pos.beat]
  switch (key) {
    case 'ArrowUp':
    case 'ArrowDown': {
      const line = string + (key === 'ArrowUp' ? -1 : 1)
      if (line < 1 || line > staff.tuning.length) return null
      return { string: line, move: { note: onString(beat, line) } }
    }
    case 'ArrowLeft':
    case 'ArrowRight': {
      const other = key === 'ArrowLeft' ? beat?.previousBeat : beat?.nextBeat
      if (other) return { move: { ...atBeat(other), note: onString(other, string) } }
      if (key === 'ArrowLeft' || repeat) return null
      if (pos.bar !== staff.bars.length - 1) throw new Error('다음 마디의 성부를 확인하세요.')
      return insert(current, pos, true)
    }
    case 'Insert': return insert(current, pos, false)
  }
  writable(bar)
  switch (key) {
    case 'r':
      if (!pulse) return insert(current, pos, false)
      if (!beat.notes.length) return null
      return { change: editBeat(pos, 'rest'), move: { note: 0 } }
    case 'Delete':
    case 'Backspace': {
      const note = string === null ? pos.note : onString(beat, string)
      if (!beat?.notes[note]) return null
      const next = beat.notes.length > 1 && string !== null ? -1 : 0
      return { change: editPitch({ ...pos, note }, 'remove'), move: { note: next } }
    }
    case 'removeBeat': {
      const target = Math.min(pos.beat, beats.length - 2)
      const after = beats[target === pos.beat ? target + 1 : target]
      const note = string === null ? 0 : onString(after, string)
      return { change: editBeat(pos, 'remove'), move: { beat: target, note } }
    }
    case '+':
    case '-':
    case '.': {
      const value = pulse ? rhythmAt(current, pos) : emptyValue(current, pos)
      if (key === '.') value.dots = value.dots ? 0 : 1
      else {
        const next = figures.indexOf(value.duration) + (key === '+' ? 1 : -1)
        if (!figures[next]) throw new Error('이 방향으로 음가를 더 바꿀 수 없습니다.')
        value.duration = figures[next]
      }
      return { change: editBeat(pos, pulse ? 'rhythm' : 'insert', value), move: {} }
    }
    default: throw new Error('입력할 박과 음표를 다시 고르세요.')
  }
}
