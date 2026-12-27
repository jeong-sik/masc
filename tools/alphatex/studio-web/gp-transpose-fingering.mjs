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

function target(row, staff, instrument, step, keep) {
  const { source } = row
  if (source.isStringed) {
    const string = staff.tuning.length + 1 - source.string
    if (!instrument || !Number.isInteger(instrument.tuning[string - 1]) || source.fret < 0)
      problem(row, '기존 줄과 프렛을 읽을 수 없습니다.')
    row.string = string
    if (keep === 'frets') {
      step = instrument.tuning[string - 1] + instrument.capo - source.stringTuning
    }
  } else if (!source.isPiano || keep === 'frets') problem(row, '이 음표에는 유지할 운지가 없습니다.')
  const base = source.realValueWithoutHarmonic + step
  const pitch = source.realValue + step
  const written = base + staff.transpositionPitch
  const trill = source.isTrill ? source.trillValue + step : null
  for (const n of [base, pitch, written, trill]) {
    if (n !== null && (!Number.isInteger(n) || n < 0 || n > 127)) problem(row, 'MIDI 음역을 벗어납니다.')
  }
  return { ...row, step, base, pitch, written, trill, display: source.displayValueWithoutBend + step }
}

function choicesFor(members, instrument, keep) {
  const choices = []
  for (let string = 1; string <= instrument.tuning.length; string++) {
    const frets = []
    for (const { source, written, trill } of members) {
      const fret = fretAt(instrument, string, written)
      if (fret === null || trill !== null && fretAt(instrument, string, trill) === null) break
      if (keep === 'frets' && string !== members[0].string) break
      if (source.harmonicType === naturalHarmonic &&
          (fret !== source.fret || source.harmonicValue + instrument.capo > instrument.frets)) break
      frets.push(fret)
    }
    if (frets.length === members.length) choices.push({ string, frets })
  }
  // Retain a playable shape on the same strings. If a chord needs to
  // move, try positions nearest the original hand position next.
  const original = members[0]
  return choices.sort((a, b) => Number(b.string === original.string) - Number(a.string === original.string)
    || Math.abs(a.frets[0] - original.source.fret) - Math.abs(b.frets[0] - original.source.fret))
}

function assignments(rows, instrument, keep) {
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
    const choices = choicesFor(members, instrument, keep)
    if (!choices.length) problem(row, '조율이나 프렛 범위에 맞는 운지를 찾지 못했습니다.')
    spans.push({ note: { id: row, tick: start, duration: end - start }, choices, members })
  }
  const fingers = new Map(), group = []
  function place() {
    if (!group.length) return
    placeFingers(group, instrument.tuning.length, fingers)
    for (const { note, members } of group) {
      const choice = fingers.get(note.id)
      if (!choice) problem(note.id, '동시에 울리는 음을 서로 다른 줄에 놓을 수 없습니다.')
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

export function planPitches(staff, { first, last }, instrument, step, keep) {
  const rows = []
  let offset = 0
  for (let bar = first; bar <= last; bar++) {
    const voices = staff.bars[bar].voices
    // Playback starts can be negative for grace notes. Keep all voices
    // aligned inside this written bar without expanding any repeats.
    let left = 0, right = 0
    for (const voice of voices) for (const beat of voice.beats) {
      left = Math.min(left, beat.playbackStart)
      right = Math.max(right, beat.playbackStart + beat.playbackDuration)
    }
    for (const voice of voices) for (const beat of voice.beats) {
      const start = offset + beat.playbackStart - left, end = start + beat.playbackDuration
      for (const source of beat.notes) {
        const pos = { track: staff.track.index, staff: staff.index, bar, voice: voice.index,
          beat: beat.index, note: source.index }
        if (!(end > start)) problem({ pos }, '연주 길이가 없는 음표입니다.')
        rows.push(target({ pos, source, start, end }, staff, instrument, step, keep))
      }
    }
    offset += right - left
  }
  if (step && !rows.length) throw new Error('선택한 구간에 이조할 음표가 없습니다.')
  assignments(rows, instrument, keep)
  return rows
}
