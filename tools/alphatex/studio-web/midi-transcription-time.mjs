import { barSpan, isBarStart, meterSegments } from '../meter-bars.mjs'
import { midiSourceFromEvents, meterBytes, tempoBytes } from '../midi-source.mjs'
import { ticksPerQuarter as ppq } from '../score-performance.mjs'
import { scoredPerformance, scoreTick } from '../studio-clock.mjs'
import { checkedSections } from '../studio-sheet.mjs'
import { rhythmTicks } from './piano-roll.mjs'
import { writtenKeyChanges } from './score-numbered.mjs'

const defaultTempo = 120, keySignature = 0x59, channels = 16

function scaled(tick, sourcePpq) {
  return scoreTick(scoreTick(tick) * ppq) / sourcePpq
}

function exact(tick, sourcePpq, name) {
  const at = scaled(tick, sourcePpq)
  if (!Number.isInteger(at))
    throw new Error(name + '의 ' + tick + '틱 위치를 4분음표당 ' + ppq + '틱으로 정확히 옮길 수 없습니다.')
  return at
}

function timeSignatures(rows, sourcePpq) {
  const meters = meterSegments(rows.map(m => ({ ...m, tick: exact(m.tick, sourcePpq, '박자표') })))
  for (const [index, meter] of meters.entries()) {
    meterBytes(meter)
    if (!Number.isInteger(ppq * 4 / meter.denominator))
      throw new Error('박자표의 분모를 GP에 정확히 쓸 수 없습니다.')
    if (!index) continue
    const prior = meters[index - 1]
    const size = ppq * 4 * prior.numerator / prior.denominator
    const span = meter.tick - prior.tick
    // Only the opening measure can be an incomplete pickup.
    if (span % size && !(index === 1 && span < size))
      throw new Error(meter.tick + '틱의 박자표를 마디선에 맞추세요.')
  }
  return meters
}

function temposOf(input, sourcePpq) {
  // Multiple tracks can specify the initial tempo. The last event at a
  // source tick wins, but two distinct changes must not collapse on import.
  const points = new Map([[0, defaultTempo]])
  for (const { tick, bpm } of input) {
    tempoBytes(bpm)
    points.set(scoreTick(tick), bpm)
  }
  const tempos = []
  let tempoChanges = 0
  for (const [tick, bpm] of [...points].sort(([a], [b]) => a - b)) {
    const value = scaled(tick, sourcePpq), position = Math.round(value)
    if (value !== position) tempoChanges++
    const prior = tempos.at(-1)
    if (prior?.tick !== position) tempos.push({ tick: position, bpm })
    else if (prior.bpm !== bpm) throw new Error('GP의 ' + position + '틱에 서로 다른 빠르기가 겹칩니다.')
  }
  return { tempos, tempoChanges }
}

// A missing release produces a diagnostic instead of a materialized note.
// Only the selected track/channel pairs are being turned into a score.
function checkReleases({ events, diagnostics }, source, plan) {
  const open = new Set(diagnostics.filter(d => d.kind === 'unclosed-note').map(d => d.event))
  if (!open.size) return
  const selected = new Set(plan.tracks.map(row => row.id))
  const tracks = new Map(source.tracks.filter(t => selected.has(t.id)).map(t => [t.index * channels + t.channel, t]))
  for (const event of events) {
    if (!open.has(event.id)) continue
    const track = tracks.get(event.track * channels + event.bytes[0] % channels)
    if (track) throw new Error(track.name + ' 트랙 ' + event.tick + '틱의 MIDI ' + event.bytes[1] +
      ' 음에 끝이 없습니다. 원본 MIDI를 확인하거나 이 트랙을 제외하세요.')
  }
}

export function transcriptionClock(source, plan) {
  const clock = source.sheet?.clock
  const meters = timeSignatures(plan.meter ? clock?.meters ?? source.meters : [], source.ppq)
  const timing = temposOf(plan.tempo ? clock?.tempos ?? source.tempos : [], source.ppq)
  const sections = checkedSections((source.sheet?.sections ?? []).map(section => ({
    ...section, startTick: exact(section.startTick, source.ppq, '구간 시작'),
    endTick: exact(section.endTick, source.ppq, '구간 끝'),
  })))
  for (const section of sections) {
    if (!isBarStart(section.startTick, meters, ppq))
      throw new Error(section.startTick + '틱의 구간 시작을 마디선에 맞추세요.')
  }
  // Apply the current draft's event moves before assigning fresh MIDI ids.
  // Never replay the original move list against the key-only document.
  const events = []
  if (source.midi) {
    const performance = scoredPerformance(source.midi, source.sheet)
    checkReleases(performance, source, plan)
    if (plan.key) for (const event of performance.events) {
      if (event.kind !== 'meta' || event.type !== keySignature) continue
      events.push({ tick: exact(event.tick, source.ppq, '조표'), kind: 'meta', type: keySignature, data: [...event.data] })
    }
  }
  const end = Math.max(source.ticks, source.sheet?.endTick ?? 0)
  const ticks = Math.max(Math.ceil(scaled(end, source.ppq)), sections.at(-1)?.endTick ?? 0,
    events.at(-1)?.tick ?? 0, timing.tempos.at(-1).tick, meters.at(-1).tick)
  return { ...timing, ticks, meters, sections, events }
}

export function scoreKeys(events, song) {
  // The score owns the silent tail. Only the signatures need MIDI deltas.
  const end = { tick: events.at(-1)?.tick ?? 0, kind: 'meta', type: 0x2f, data: [] }
  const midi = midiSourceFromEvents([...events, end], { ppq })
  // A Studio section can temporarily override the MIDI key. Check only
  // changes the GP writer would actually have to print.
  for (const change of writtenKeyChanges({ ...song, midi }, song.ticks)) {
    if (!isBarStart(change.tick, song.meters, ppq))
      throw new Error(change.tick + '틱에 적용할 조표를 마디선에 맞추세요.')
  }
  return midi
}

// Compare the original time against both grids before rounding. Restart
// each grid at the bar line, including pickup bars and uneven meters.
function nearest(time, steps, meters) {
  const { start, end } = barSpan(Math.floor(time), meters, ppq)
  let best = end
  for (const step of steps) {
    const point = start + Math.round((time - start) / step) * step
    if (point <= end && Math.abs(point - time) < Math.abs(best - time)) best = point
  }
  return best
}

function after(time, steps, meters) {
  const { start, end } = barSpan(time, meters, ppq)
  let next = end
  for (const step of steps) next = Math.min(next, start + (Math.floor((time - start) / step) + 1) * step)
  return next
}

export function noteTiming({ name, grid, triplets }, sourcePpq, meters) {
  if (grid === 0) return tick => exact(tick, sourcePpq, name + ' 트랙')
  const steps = [rhythmTicks(ppq, grid, 'straight')]
  if (triplets) steps.push(rhythmTicks(ppq, grid, 'triplet'))
  if (steps.includes(null)) throw new Error(name + ' 트랙에서 사용할 시간 격자를 선택하세요.')
  return (tick, attack) => {
    const value = nearest(scaled(tick, sourcePpq), steps, meters)
    // A short strike can otherwise disappear entirely on the grid.
    return scoreTick(attack !== undefined && value <= attack ? after(attack, steps, meters) : value)
  }
}

export function timingChanged(source, note, sourcePpq) {
  return scaled(source.tick, sourcePpq) !== note.tick || scaled(source.duration, sourcePpq) !== note.duration
}
