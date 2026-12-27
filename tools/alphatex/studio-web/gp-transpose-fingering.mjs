import { fretAt, placeFingers } from './score-fingering.mjs'

// alphaTab's HarmonicType.Natural uses the open string and harmonic
// node. Other harmonics add an interval to the stopped pitch.
const naturalHarmonic = 1
const connected = ['tieOrigin', 'tieDestination', 'slideOrigin', 'slideTarget',
  'hammerPullOrigin', 'hammerPullDestination']
export const noteLinks = [...connected, 'slurOrigin', 'slurDestination']

export function problem({ pos }, reason) {
  const where = (pos.bar + 1) + '마디 ' + (pos.voice + 1) + '성부 ' + (pos.beat + 1) + '번째 박'
  throw new Error(where + ' · ' + reason, { cause: pos })
}

// For let-ring the player continues across attacks on other strings, up
// to one measure. A new fingering must not cut this sustain short or
// remove the note that used to stop it.
export function ringingDuration(note) {
  const { beat } = note
  if (!note.isLetRing || note.isDead || note.isPalmMute || note.isStaccato) return beat.playbackDuration
  const limit = beat.voice.bar.masterBar.calculateDuration()
  let length = beat.playbackDuration
  for (let next = beat.nextBeat; next && length < limit; next = next.nextBeat) {
    if (next.isRest || next.hasNoteOnString(note.string)) break
    length = Math.min(limit, next.absolutePlaybackStart + next.playbackDuration - beat.absolutePlaybackStart)
  }
  return length
}

function target(row, staff, instrument, step, keep) {
  const { source } = row
  const degrees = typeof step === 'function' ? step : null
  if (degrees) step = degrees(source.realValue, row.pos)
  if (source.isStringed) {
    const string = staff.tuning.length + 1 - source.string
    if (!instrument || !Number.isInteger(staff.tuning[string - 1]) || !Number.isInteger(source.fret) || source.fret < 0)
      problem(row, '기존 줄과 프렛을 읽을 수 없습니다.')
    row.string = string
    if (keep && source.isLetRing) {
      row.ringing = ringingDuration(source)
      row.end = Math.max(row.end, row.start + row.ringing)
    }
    if (keep === 'frets') {
      if (string > instrument.tuning.length)
        problem(row, string + '번 줄이 없어집니다. 실음 유지를 고르거나 줄을 추가하세요.')
      if (source.fret + instrument.capo > instrument.frets)
        problem(row, string + '번 줄의 운지가 마지막 프렛을 넘습니다.')
      step = instrument.tuning[string - 1] + instrument.capo - source.stringTuning
    }
  } else if (!source.isPiano || keep === 'frets') problem(row, '이 음표에는 유지할 운지가 없습니다.')
  const base = source.realValueWithoutHarmonic + step
  const pitch = source.realValue + step
  const written = base + staff.transpositionPitch
  const trill = source.isTrill ? source.trillValue + (degrees ? degrees(source.trillValue, row.pos) : step) : null
  for (const n of [base, pitch, written, trill]) {
    if (n !== null && (!Number.isInteger(n) || n < 0 || n > 127)) problem(row, 'MIDI 음역을 벗어납니다.')
  }
  return { ...row, step, base, pitch, written, trill, display: source.displayValueWithoutBend + step }
}

function choicesFor(members, instrument, keep, placement) {
  const choices = []
  const pin = placement?.note
  const required = pin && (members.some(row => row.source === pin) ? placement.string : members[0].string)
  const fits = value => value === 0 ? placement.open : value >= placement.low && value <= placement.high
  for (let string = 1; string <= instrument.tuning.length; string++) {
    if (required && string !== required) continue
    const frets = []
    for (const { source, written, trill } of members) {
      const fret = fretAt(instrument, string, written)
      if (fret === null || trill !== null && fretAt(instrument, string, trill) === null) break
      if (placement && !pin && (!fits(fret) || trill !== null && !fits(fretAt(instrument, string, trill)))) break
      if ((keep === 'frets' || keep && source.beat.isBarre) &&
          (string !== members[0].string || fret !== source.fret)) break
      if (source.harmonicType === naturalHarmonic &&
          (fret !== source.fret || source.harmonicValue + instrument.capo > instrument.frets)) break
      frets.push(fret)
    }
    if (frets.length === members.length) choices.push({ string, frets })
  }
  if (placement && !pin) {
    // Slides and hammer-ons need a position that fits the entire chain.
    const reach = xs => xs.reduce((highest, fret) => Math.max(highest, fret), 0)
    return choices.sort((a, b) => reach(a.frets) - reach(b.frets)
      || Number(b.string === members[0].string) - Number(a.string === members[0].string))
  }
  // Retain a playable shape on the same strings. If a chord needs to
  // move, try positions nearest the original hand position next.
  const original = members[0]
  return choices.sort((a, b) => Number(b.string === original.string) - Number(a.string === original.string)
    || Math.abs(a.frets[0] - original.source.fret) - Math.abs(b.frets[0] - original.source.fret))
}

// A brush or rasgueado strikes the occupied strings in order. Swapping
// two pitches between strings would also swap their MIDI start times.
function placeTogether(group, count) {
  const strokes = new Map(), ordered = []
  for (const { members, note } of group) for (const { source } of members) {
    const { beat } = source
    if (source.isTieDestination || !beat.brushType && !beat.hasRasgueado) continue
    if (!strokes.has(beat)) strokes.set(beat, [])
    strokes.get(beat).push(note.id)
  }
  for (const stroke of strokes.values()) {
    stroke.sort((a, b) => a.string - b.string)
    for (let i = 1; i < stroke.length; i++) ordered.push([stroke[i - 1], stroke[i]])
  }
  const pending = [group]
  let conflict
  while (pending.length) {
    const trial = pending.pop(), fingers = new Map()
    placeFingers(trial, count, fingers)
    if (fingers.size !== group.length) {
      if (!conflict) problem(group.find(({ note }) => !fingers.has(note.id)).note.id,
        '동시에 울리는 음을 서로 다른 줄에 놓을 수 없습니다.')
      continue
    }
    const crossing = ordered.find(([a, b]) => fingers.get(a).string >= fingers.get(b).string)
    if (!crossing) return fingers
    const [left, right] = crossing, split = fingers.get(right).string
    if (left === right) problem(left, '한 줄에 스트로크의 두 음이 겹칩니다.')
    conflict = left
    // Every valid pair has either left < split, or right > left >=
    // split. Both branches remove at least one conflicting placement.
    for (const lower of [true, false]) {
      const next = trial.map(span => {
        if (span.note.id === left)
          return { ...span, choices: span.choices.filter(c => lower ? c.string < split : c.string >= split) }
        if (!lower && span.note.id === right)
          return { ...span, choices: span.choices.filter(c => c.string > split) }
        return span
      })
      if (next.every(span => span.choices.length)) pending.push(next)
    }
  }
  problem(conflict, '줄을 바꾸면 스트로크의 연주 순서가 달라집니다.')
}

export function assignments(rows, instrument, keep, placement) {
  const byNote = new Map(rows.map(row => [row.source, row]))
  for (const row of rows) {
    for (const key of noteLinks) {
      const other = row.source[key]
      if (other && !byNote.has(other)) problem(row,
        '붙임줄·이음줄·슬라이드·해머온으로 이어진 음을 모두 선택하세요.')
    }
  }
  if (!instrument) return
  const spans = [], seen = new Set()
  for (const row of rows) {
    if (!row.string || seen.has(row)) continue
    const members = [], pending = [row]
    let start = row.start, end = row.end
    // One physical string has to serve the entire chain. A later chord
    // can force a different choice even for the chain's first note.
    while (pending.length) {
      const item = pending.pop()
      if (seen.has(item)) continue
      seen.add(item)
      members.push(item)
      start = Math.min(start, item.start)
      end = Math.max(end, item.end)
      for (const key of connected) {
        const other = byNote.get(item.source[key])
        if (other && other.string === item.string) pending.push(other)
      }
    }
    const choices = choicesFor(members, instrument, keep, placement)
    if (!choices.length) problem(row, '조율이나 프렛 범위에 맞는 운지를 찾지 못했습니다.')
    spans.push({ note: { id: row, tick: start, duration: end - start }, choices, members })
  }
  const group = []
  function place() {
    if (!group.length) return
    const fingers = placeTogether(group, instrument.tuning.length)
    for (const { note, members } of group) {
      const choice = fingers.get(note.id)
      for (const [i, item] of members.entries()) {
        item.string = choice.string
        item.fret = choice.frets[i]
      }
    }
    group.length = 0
  }
  let until = 0
  for (const span of spans.sort((a, b) => a.note.tick - b.note.tick || a.choices.length - b.choices.length)) {
    if (span.note.tick >= until) place()
    group.push(span)
    until = Math.max(until, span.note.tick + span.note.duration)
  }
  place()
}

export function planPitches(staff, { first, last }, instrument, step, keep, placement) {
  const rows = []
  let earliest = 0
  for (let bar = first; bar <= last; bar++) {
    const voices = staff.bars[bar].voices
    // Use the same written timeline as let-ring. The next bar can start
    // after a gap when this voice leaves the end of a measure unwritten.
    for (const voice of voices) for (const beat of voice.beats) {
      const start = beat.absolutePlaybackStart, end = start + beat.playbackDuration
      earliest = Math.min(earliest, start)
      for (const source of beat.notes) {
        const pos = { track: staff.track.index, staff: staff.index, bar, voice: voice.index,
          beat: beat.index, note: source.index }
        if (!(end > start)) problem({ pos }, '연주 길이가 없는 음표입니다.')
        rows.push(target({ pos, source, start, end }, staff, instrument, step, keep))
      }
    }
  }
  // The fingering solver starts with all strings free at zero. A grace
  // before the first bar shifts all voices by the same amount.
  if (earliest < 0) for (const row of rows) {
    row.start -= earliest
    row.end -= earliest
  }
  if (step && !rows.length) throw new Error('선택한 구간에 이조할 음표가 없습니다.')
  assignments(rows, instrument, keep, placement)
  return rows
}
