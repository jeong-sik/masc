import { isDeepStrictEqual } from 'node:util'
import { gcd, fraction } from './exact-time.mjs'
import { phraseBacking } from './phrase-backing.mjs'
import { practicePasses } from './practice-passes.mjs'
import { nominalMidiFrame } from './render-midi-clock.mjs'
import { validateProject } from './sequencer-project.mjs'
import { unpackMidi } from './session-data.mjs'
import { umpAttackFields } from './ump-source.mjs'

const MAX_FULL_EVALUATION_PASSES = 10000n

const reduce = (n, d) => {
  if (d < 0n) { n = -n; d = -d }
  const g = gcd(n, d)
  return [n / g, d / g]
}
const sub = ([a, b], [c, d]) => reduce(a * d - c * b, b * d)
const cmp = ([a, b], [c, d]) => a * d < c * b ? -1 : a * d > c * b ? 1 : 0
const absR = ([n, d]) => [n < 0n ? -n : n, d]
const floorDiv = (n, d) => {
  const q = n / d, r = n % d
  return q - (r < 0n ? 1n : 0n)
}
const toNumber = ([n, d]) => Number(n / d) + Number(n % d) / Number(d)
const toRational = ([n, d]) => ({ numerator: String(n), denominator: String(d) })

export function parseEvaluationWindowBeats(text = '1/2') {
  if (typeof text !== 'string' || !text.trim()) throw new Error('Use a positive evaluation window in beats (decimal or fraction)')
  const value = text.trim()
  const ratio = /^(\d+)\/(\d+)$/.exec(value)
  let n, d
  if (ratio) {
    n = BigInt(ratio[1]); d = BigInt(ratio[2])
    if (d === 0n) throw new Error('Evaluation window fraction needs a positive denominator')
  } else {
    const decimal = /^(?:(\d+)(?:\.(\d+))?|\.(\d+))$/.exec(value)
    if (!decimal) throw new Error('Use a positive evaluation window in beats (decimal or fraction)')
    const digits = decimal[2] ?? decimal[3] ?? ''
    d = 10n ** BigInt(digits.length)
    n = BigInt(decimal[1] ?? '0') * d + BigInt(digits || '0')
  }
  if (n <= 0n) throw new Error('Evaluation window must be positive')
  return fraction(n, d)
}

function summarizeTiming(paired, msPerTick) {
  if (!paired.length) {
    return { sampleCount: 0, meanSignedOnsetMs: null, meanAbsOnsetMs: null, maxAbsOnsetMs: null }
  }
  let signed = 0, absSum = 0, maxAbs = 0
  for (const row of paired) {
    signed += row.onsetDeltaMs
    const magnitude = Math.abs(row.onsetDeltaMs)
    absSum += magnitude
    if (magnitude > maxAbs) maxAbs = magnitude
  }
  return {
    sampleCount: paired.length,
    meanSignedOnsetMs: signed / paired.length,
    meanAbsOnsetMs: absSum / paired.length,
    maxAbsOnsetMs: maxAbs,
  }
}

function decodePlayedNotes(asset, packets, tickOfHost, endTick) {
  const ordered = packets.map((packet, index) => ({ packet, index })).sort((a, b) => {
    const ta = BigInt(a.packet.hostTime), tb = BigInt(b.packet.hostTime)
    return ta < tb ? -1 : ta > tb ? 1 : a.index - b.index
  })
  const held = new Map(), played = []
  for (const { packet } of ordered) {
    const messages = unpackMidi(packet)
    const at = tickOfHost(packet.hostTime)
    let word = 0
    for (const message of messages) {
      const words = packet.words.slice(word, word + message.length / 4)
      word += words.length
      const type = message[0] >>> 4, group = message[0] & 15
      const status = message[1] >>> 4, channel = message[1] & 15
      if (type !== 2 && type !== 4) continue
      const index = message[2]
      const key = JSON.stringify([packet.source, group, channel, index])
      if (type === 4) {
        if (status === 9) {
          const fields = umpAttackFields(words)
          if (fields.basis === 'opaque-attribute') {
            throw new Error('Practice evaluation cannot interpret opaque MIDI2 note attributes')
          }
          if (held.has(key)) throw new Error('Ambiguous overlapping practice notes on one key/index')
          held.set(key, { source: packet.source, group, channel, index, pitch7_9: fields.pitch,
            velocity: fields.velocity, onset: at, onsetHostTime: packet.hostTime })
        } else if (status === 8) {
          const active = held.get(key)
          if (active) {
            held.delete(key)
            played.push({ ...active, offset: cmp(at, active.onset) < 0 ? active.onset : at, unclosed: false })
          }
        }
      } else if (status === 9 && message[3] > 0) {
        if (held.has(key)) throw new Error('Ambiguous overlapping practice notes on one key/index')
        held.set(key, { source: packet.source, group, channel, index, pitch7_9: index * 512,
          velocity: message[3], onset: at, onsetHostTime: packet.hostTime })
      } else if (status === 8 || status === 9 && message[3] === 0) {
        const active = held.get(key)
        if (active) {
          held.delete(key)
          played.push({ ...active, offset: cmp(at, active.onset) < 0 ? active.onset : at, unclosed: false })
        }
      }
    }
  }
  for (const active of held.values()) {
    played.push({ ...active, offset: cmp(endTick, active.onset) < 0 ? active.onset : endTick, unclosed: true })
  }
  return played.sort((a, b) => cmp(a.onset, b.onset) || a.pitch7_9 - b.pitch7_9)
}

export function evaluatePracticeTake(asset, context, packets, { pass, windowBeats = '1/2' } = {}) {
  const window = parseEvaluationWindowBeats(windowBeats)
  if (context?.schemaVersion !== 1 || context.kind !== 'practice-take-context') {
    throw new Error('Choose a valid practice take context')
  }
  validateProject(context.project)
  const backingNoLoop = phraseBacking(context.project, context.track, false)
  const backingLoop = phraseBacking(context.project, context.track, true)
  let loop
  if (isDeepStrictEqual(context.backing, backingLoop)) loop = true
  else if (isDeepStrictEqual(context.backing, backingNoLoop)) loop = false
  else throw new Error('Practice backing context changed')

  const track = context.project.tracks.find(item => item.id === context.track)
  const windowStart = loop ? context.project.loop.start : 0
  const windowEnd = loop ? context.project.loop.end : context.project.length
  const reference = []
  for (const note of track.notes) {
    const on = Math.max(windowStart, note.start), off = Math.min(windowEnd, note.start + note.duration)
    if (off <= on) continue
    reference.push({ id: note.id, pitch: note.pitch, startTick: on - windowStart, durationTicks: off - on, velocity: note.velocity })
  }
  reference.sort((a, b) => a.startTick - b.startTick || a.pitch - b.pitch || a.id.localeCompare(b.id))
  if (!reference.length) throw new Error('Practiced phrase track has no reference notes to evaluate')

  const summary = practicePasses(asset, context.backing)
  if (summary.count === '0') throw new Error('Practice take has no rendered passes to evaluate')
  if (pass !== undefined) practicePasses(asset, context.backing, String(pass))

  const firstCycle = BigInt(summary.firstPass) - 1n
  const lastCycle = BigInt(summary.lastPass) - 1n
  const ticksPerPass = BigInt(context.backing.ticks)
  const ppq = BigInt(context.backing.ppq)
  const tempo = BigInt(context.backing.tempo)
  const meta = asset.metadata, render = meta.renderClock
  const rate = BigInt(render.sampleRate)
  const msPerTick = 60_000 / (context.backing.tempo * context.backing.ppq)
  const tickOfFrame = ({ numerator, denominator }) => reduce(BigInt(numerator) * ppq * tempo, BigInt(denominator) * 60n * rate)
  const tickOfHost = hostTime => tickOfFrame(nominalMidiFrame(hostTime, meta.input.clock, render))
  const endTick = tickOfFrame({ numerator: String(meta.renderedFrames), denominator: '1' })
  const windowTicks = reduce(BigInt(window.numerator) * ppq, BigInt(window.denominator))

  const played = decodePlayedNotes(asset, packets, tickOfHost, endTick)

  const clampCycle = cycle => cycle < firstCycle ? firstCycle : cycle > lastCycle ? lastCycle : cycle
  const targetCycle = pass === undefined ? null : BigInt(pass) - 1n
  const cycles = new Set()
  if (targetCycle === null) {
    if (lastCycle - firstCycle >= MAX_FULL_EVALUATION_PASSES) {
      throw new Error('Practice take spans too many passes for full evaluation; select a specific pass number')
    }
    for (let cycle = firstCycle; cycle <= lastCycle; cycle++) cycles.add(cycle)
  } else {
    cycles.add(targetCycle)
    for (const note of played) {
      const base = floorDiv(note.onset[0], note.onset[1] * ticksPerPass)
      for (const delta of [-1n, 0n, 1n]) {
        const candidate = base + delta
        if (candidate >= firstCycle && candidate <= lastCycle) cycles.add(candidate)
      }
    }
  }
  const orderedCycles = [...cycles].sort((a, b) => a < b ? -1 : a > b ? 1 : 0)

  const expected = []
  for (const cycle of orderedCycles) {
    for (const note of reference) {
      expected.push({
        cycle,
        ref: note,
        absOnset: [cycle * ticksPerPass + BigInt(note.startTick), 1n],
        durationTicks: [BigInt(note.durationTicks), 1n],
      })
    }
  }

  const samePitch = [], wrongPitch = []
  for (const [eIndex, entry] of expected.entries()) {
    for (const [pIndex, note] of played.entries()) {
      const delta = sub(note.onset, entry.absOnset)
      const distance = absR(delta)
      if (cmp(distance, windowTicks) > 0) continue
      const candidate = { eIndex, pIndex, delta, distance, refOnset: entry.absOnset, playedOnset: note.onset }
      if (Math.floor((note.pitch7_9 + 256) / 512) === entry.ref.pitch) samePitch.push(candidate)
      else wrongPitch.push(candidate)
    }
  }
  const compareCandidates = (a, b) => cmp(a.distance, b.distance)
    || cmp(a.refOnset, b.refOnset)
    || cmp(a.playedOnset, b.playedOnset)
    || a.eIndex - b.eIndex
    || a.pIndex - b.pIndex
  samePitch.sort(compareCandidates)
  wrongPitch.sort(compareCandidates)

  const matchedExpected = new Map(), matchedPlayed = new Set()
  const recordMatch = (candidate, isSamePitch) => {
    if (matchedExpected.has(candidate.eIndex) || matchedPlayed.has(candidate.pIndex)) return
    matchedExpected.set(candidate.eIndex, { ...candidate, isSamePitch })
    matchedPlayed.add(candidate.pIndex)
  }
  for (const candidate of samePitch) recordMatch(candidate, true)
  for (const candidate of wrongPitch) recordMatch(candidate, false)

  const byCycle = new Map()
  const bucket = cycle => {
    const key = String(cycle)
    if (!byCycle.has(key)) byCycle.set(key, { cycle, notes: [], paired: [] })
    return byCycle.get(key)
  }
  const outputCycles = targetCycle === null ? orderedCycles : [targetCycle]
  for (const cycle of outputCycles) bucket(cycle)

  for (const [eIndex, entry] of expected.entries()) {
    if (targetCycle !== null && entry.cycle !== targetCycle) continue
    const group = bucket(entry.cycle), match = matchedExpected.get(eIndex)
    if (!match) {
      group.notes.push({
        status: 'missed',
        pitchMatch: null,
        referenceId: entry.ref.id,
        expectedPitch: entry.ref.pitch,
        expectedTick: entry.ref.startTick,
        expectedDurationTicks: entry.ref.durationTicks,
      })
      continue
    }
    const note = played[match.pIndex]
    const expectedPitch7_9 = entry.ref.pitch * 512
    const pitchDiff = note.pitch7_9 - expectedPitch7_9
    const playedPitch = note.pitch7_9 / 512
    const centsOffset = pitchDiff * 100 / 512
    const durationDelta = sub(sub(note.offset, note.onset), entry.durationTicks)
    const onsetDeltaMs = toNumber(match.delta) * msPerTick
    const pitchMatch = !match.isSamePitch ? 'wrong-pitch' : pitchDiff === 0 ? 'exact' : 'intonation-offset'
    const row = {
      status: match.isSamePitch ? 'matched' : 'wrong-pitch',
      pitchMatch,
      referenceId: entry.ref.id,
      expectedPitch: entry.ref.pitch,
      playedPitch,
      playedPitch7_9: note.pitch7_9,
      semitoneDelta: pitchDiff / 512,
      centsOffset,
      velocity: note.velocity,
      onsetHostTime: note.onsetHostTime,
      expectedTick: entry.ref.startTick,
      onsetDeltaTicks: toRational(match.delta),
      onsetDeltaMs,
      durationDeltaTicks: toRational(durationDelta),
      ...(note.unclosed ? { unclosed: true } : {}),
    }
    group.notes.push(row)
    group.paired.push(row)
  }

  for (const [pIndex, note] of played.entries()) {
    if (matchedPlayed.has(pIndex)) continue
    const cycle = clampCycle(floorDiv(note.onset[0], note.onset[1] * ticksPerPass))
    if (targetCycle !== null && cycle !== targetCycle) continue
    const localTick = sub(note.onset, [cycle * ticksPerPass, 1n])
    bucket(cycle).notes.push({
      status: 'extra',
      pitchMatch: null,
      playedPitch: note.pitch7_9 / 512,
      playedPitch7_9: note.pitch7_9,
      velocity: note.velocity,
      onsetHostTime: note.onsetHostTime,
      tickInPass: toRational(localTick),
      durationTicks: toRational(sub(note.offset, note.onset)),
      ...(note.unclosed ? { unclosed: true } : {}),
    })
  }

  const countRows = notes => ({
    expected: notes.filter(note => note.status !== 'extra').length,
    matched: notes.filter(note => note.status === 'matched').length,
    exactPitch: notes.filter(note => note.pitchMatch === 'exact').length,
    intonationOffset: notes.filter(note => note.pitchMatch === 'intonation-offset').length,
    wrongPitch: notes.filter(note => note.status === 'wrong-pitch').length,
    missed: notes.filter(note => note.status === 'missed').length,
    extra: notes.filter(note => note.status === 'extra').length,
  })

  const passes = outputCycles.map(cycle => {
    const group = byCycle.get(String(cycle))
    return {
      pass: String(cycle + 1n),
      counts: countRows(group.notes),
      timing: summarizeTiming(group.paired, msPerTick),
      notes: group.notes,
    }
  })

  const allNotes = passes.flatMap(entry => entry.notes)
  const allPaired = outputCycles.flatMap(cycle => byCycle.get(String(cycle)).paired)
  return {
    asset: asset.id,
    track: track.id,
    tempo: context.backing.tempo,
    ppq: context.backing.ppq,
    ticksPerPass: context.backing.ticks,
    windowBeats: String(windowBeats),
    counts: countRows(allNotes),
    timing: summarizeTiming(allPaired, msPerTick),
    passes,
  }
}
