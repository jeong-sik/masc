// alphaTab's performance clock is the same one as the sequencer. An
// imported file can use another PPQ. Convert exactly at the boundary.
import { barAt, barSpan, meterSegments } from './meter-bars.mjs'
import { meterBytes } from './midi-source.mjs'
import { ticksPerQuarter as PPQ } from './score-performance.mjs'
import { writtenKeyChanges } from './studio-web/score-numbered.mjs'

const endOf = n => n.tick + n.duration
const whole = PPQ * 4
const denominators = [1, 2, 4, 8, 16, 32, 64, 128, 256]

function writtenTrack(track, at) {
  const choice = track.transcription
  if (choice !== undefined && (!choice || !['auto', 'treble', 'bass', 'tab'].includes(choice.staff) ||
      typeof choice.dotted !== 'boolean' || typeof choice.triplets !== 'boolean' || typeof choice.voices !== 'boolean'))
    throw new Error(track.name + ' 트랙의 보표와 리듬 설정을 확인하세요.')
  const notes = track.notes.map(note => {
    if (!Number.isInteger(note.pitch) || note.pitch < 0 || note.pitch > 127)
      throw new Error(track.name + ' 트랙의 MIDI 음높이는 0부터 127까지의 정수여야 합니다.')
    if (note.duration <= 0) throw new Error(track.name + ' 트랙의 길이가 없는 음을 늘리거나 지우세요.')
    return { ...note, id: note.id ?? Symbol(), tick: at(note.tick, track.name), duration: at(note.duration, track.name) }
  }).sort((a, b) => a.tick - b.tick || b.duration - a.duration || a.pitch - b.pitch)
  return { ...track, notes }
}

export function gpTimeline(song, maxLength) {
  if (!Number.isSafeInteger(song.ppq) || song.ppq <= 0) throw new Error('MIDI의 4분음표당 틱 수를 확인하세요.')
  function at(tick, where) {
    const scaled = tick * PPQ
    if (!Number.isSafeInteger(scaled) || !Number.isInteger(scaled / song.ppq) || tick < 0)
      throw new Error(where + '의 ' + tick + '틱 위치를 GP에 정확히 쓸 수 없습니다. MIDI로 내보내세요.')
    return scaled / song.ppq
  }
  const tracks = [...song.tracks, ...song.parts].map(track => writtenTrack(track, at))
  if (!tracks.length) throw new Error('악보로 내보낼 트랙이 없습니다.')
  const meters = meterSegments(song.meters.map(m => ({ ...m, tick: at(m.tick, '박자표') })))
  for (const meter of meters) {
    if (!denominators.includes(meter.denominator)) throw new Error('GP로 쓸 수 없는 박자입니다. 박자표의 분모를 확인하세요.')
    // Reject impossible MIDI numerators before allocating a rhythm for the entire measure.
    meterBytes(meter)
  }
  const tempos = new Map(song.tempos.map(t => [at(t.tick, '빠르기'), t.bpm]))
  const sections = new Map(song.sheet?.sections.map(s => [at(s.startTick, '구간'), s]))
  let through = Math.max(1, Math.ceil(Math.max(song.ticks, song.sheet?.endTick ?? 0) * PPQ / song.ppq))
  for (const track of tracks) for (const note of track.notes) through = Math.max(through, endOf(note))

  // Gp7Exporter builds the GPIF as a single JS string. Even an empty staff
  // requires these XML elements at each bar, before the beat content.
  const count = barAt(through - 1, meters, PPQ).bar
  const minimumBar = '<Bar><Voices></Voices><Clef></Clef></Bar><Voice><Beats></Beats></Voice><Beat><Rhythm/></Beat>'
  if (!Number.isSafeInteger(through) || !Number.isSafeInteger(maxLength) || count * tracks.length * minimumBar.length > maxLength)
    throw new Error('빈 마디를 포함한 악보가 한 GP 문서에 들어가지 않습니다. 곡을 나눠 주세요.')

  const keys = writtenKeyChanges(song, through * song.ppq / PPQ)
    .map(change => ({ ...change, tick: at(change.tick, '조표') }))
  let keyIndex = 0
  const bars = []
  for (let tick = 0; tick < through;) {
    const { end } = barSpan(tick, meters, PPQ)
    const { numerator, denominator } = meters.findLast(m => m.tick <= tick)
    const pickup = end - tick !== numerator * whole / denominator
    if (pickup && tick !== 0)
      throw new Error((bars.length + 1) + '마디 중간에 박자가 바뀝니다. 박자표를 마디선에 맞추세요.',
        { cause: { kind: 'meter', bar: bars.length + 1, tick: end } })
    if (keys[keyIndex + 1]?.tick === tick) keyIndex++
    const next = keys[keyIndex + 1]
    if (next && next.tick < end)
      throw new Error((bars.length + 1) + '마디 중간에 조표가 바뀝니다. 조표를 마디선에 맞추거나 MIDI로 내보내세요.',
        { cause: { kind: 'signature', bar: bars.length + 1, tick: next.tick } })
    bars.push({ tick, end, numerator, denominator, pickup, key: keys[keyIndex], section: sections.get(tick), tempos: [] })
    tick = end
  }
  let index = 0
  for (const [tick, bpm] of tempos) {
    while (index < bars.length && tick >= bars[index].end) index++
    if (index < bars.length) bars[index].tempos.push({ tick, bpm })
  }
  return { bars, tracks }
}

// Each quarter, dot or triplet must resolve to an integer number of ticks
// in the GP engine. Fractional durations would be truncated per beat.
const allValues = denominators.flatMap(duration => {
  const ticks = whole / duration
  return [
    { ticks, duration },
    { ticks: ticks * 3 / 2, duration, dots: 1 },
    { ticks: ticks * 7 / 4, duration, dots: 2 },
    { ticks: ticks * 2 / 3, duration, tupletNumerator: 3, tupletDenominator: 2 },
  ]
}).filter(value => Number.isInteger(value.ticks)).sort((a, b) => b.ticks - a.ticks)
const gcd = (a, b) => b ? gcd(b, a % b) : a

// Prefer a single value, then the fewest ties. A greedy division can leave
// an unwriteable tail, even when a different pair fits the same passage.
export function gpDurations({ dotted = true, triplets = true } = {}) {
  const values = allValues.filter(value => (dotted || !value.dots) && (triplets || !value.tupletNumerator))
  // With dots disabled, prefer an eighth tied to a sixteenth over two
  // unrelated triplets of the same combined length.
  if (!dotted && triplets) values.sort((a, b) => (a.tupletNumerator ?? 0) - (b.tupletNumerator ?? 0))
  const unit = values.map(value => value.ticks).reduce(gcd)
  const single = new Map(values.map(value => [value.ticks, value]))
  const best = [{ count: 0 }]
  return (ticks, where) => {
    if (single.has(ticks)) return [single.get(ticks)]
    const units = ticks / unit
    if (Number.isInteger(units)) {
      for (let n = best.length; n <= units; n++) {
        let chosen
        for (const value of values) {
          const rest = best[n - value.ticks / unit]
          if (rest && (!chosen || rest.count + 1 < chosen.count)) chosen = { value, count: rest.count + 1 }
        }
        best.push(chosen)
      }
      if (best[units]) {
        const result = []
        for (let n = units; n > 0;) {
          const { value } = best[n]
          result.push(value)
          n -= value.ticks / unit
        }
        return result
      }
    }
    throw new Error(where + '의 음표나 쉼표 길이(' + ticks + '/' + PPQ + '박)를 GP로 정확히 쓸 수 없습니다. 격자를 맞추거나 MIDI로 내보내세요.',
      { cause: { kind: 'duration', ticks, ppq: PPQ } })
  }
}

// With no import choices, only percussion is split. GP locates a tied
// drum hit by its chord index, a fretted note by string and a key by pitch.
// Keys of one pitch need separate voices to keep independent ties.
const gpVoices = 4
// `links` name the note that another one slides or hammers to. GP looks for it in the
// same voice, which therefore stays free for it.
export function voicesFor(track, drums, stringed, links = new Map()) {
  if (!(track.transcription?.voices ?? drums)) return [track.notes]
  const voices = [[]], placed = new Map(), awaited = new Map(), from = new Map(Array.from(links, ([id, { note }]) => [note.id, id]))
  const leavesRoom = (voice, note) => (awaited.get(voice) ?? []).every(next => endOf(note) <= next.tick ||
    note.tick === next.tick && note.duration === next.duration)
  for (const note of track.notes) {
    const fitting = voices.filter(v => {
      const last = v.at(-1)
      if (!last) return true
      // writtenTrack sorts equal spans by pitch, so repeated keys are adjacent.
      const isChord = last.tick === note.tick && last.duration === note.duration && (drums || stringed || last.pitch !== note.pitch)
      return isChord || endOf(last) <= note.tick
    })
    const origin = placed.get(from.get(note.id))
    let voice = fitting.find(v => v === origin) ??
      fitting.find(v => v.at(-1)?.tick === note.tick && leavesRoom(v, note)) ?? fitting.find(v => leavesRoom(v, note))
    if (!voice) {
      if (voices.length === gpVoices)
        throw new Error(track.name + ' 트랙의 ' + note.tick + '틱에서 네 성부를 초과합니다. 트랙을 나눠 주세요.',
          { cause: { kind: 'voices', track: track.id, tick: note.tick } })
      voices.push(voice = [])
    }
    voice.push(note)
    if (!links.size) continue
    placed.set(note.id, voice)
    const waiting = (awaited.get(voice) ?? []).filter(next => next !== note), next = links.get(note.id)?.note
    awaited.set(voice, next ? [...waiting, next] : waiting)
  }
  return voices
}

// Start a fresh beat at each attack, release and bar line. Reusing a note
// in the following interval means a tie, not another attack.
export function beatStream(notes, durations) {
  let next = 0
  const active = new Set()
  return function* (bar, where) {
    for (let tick = bar.tick; tick < bar.end;) {
      for (const note of active) if (endOf(note) === tick) active.delete(note)
      while (next < notes.length && notes[next].tick === tick) active.add(notes[next++])
      let until = Math.min(bar.end, notes[next]?.tick ?? bar.end)
      for (const note of active) until = Math.min(until, endOf(note))
      if (tick === bar.tick && until === bar.end && !active.size && !bar.pickup) {
        yield { tick, value: { duration: 1 }, notes: [] }
        return
      }
      // A lone whole rest means the full meter in GP. In a silent pickup
      // even a dotted or tuplet whole rest would lose its actual length.
      let values = durations(until - tick, where)
      if (!active.size && bar.pickup && values.length === 1 && values[0].duration === 1) {
        const half = { ...values[0], duration: 2, ticks: values[0].ticks / 2 }
        values = [half, half]
      }
      for (const { ticks, ...value } of values) {
        yield { tick, value, notes: [...active] }
        tick += ticks
      }
    }
  }
}
