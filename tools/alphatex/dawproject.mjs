import { basename, extname } from 'node:path'
import { crc32 } from 'node:zlib'
import { SaxesParser } from 'saxes'
import yauzl from 'yauzl'
import { encodeMidiFile } from './midi-source.mjs'

// DAWproject 1.0 Project.xsd and the annotated timeline model are maintained at
// https://github.com/bitwig/dawproject . Only the root arrangement is rendered.
const PPQ = 960
const maxXmlBytes = 16 * 1024 * 1024
const fail = message => { throw new Error('DAWproject: ' + message) }
const child = (node, name) => node?.children.find(item => item.name === name)
const end = tick => ({ tick, kind: 'meta', type: 0x2f, data: [] })

async function readManifest(bytes) {
  const zip = await yauzl.fromBufferPromise(bytes, { strictFileNames: true })
  let manifest
  for await (const entry of zip.eachEntry()) {
    if (entry.fileName !== 'project.xml') continue
    if (manifest) fail('multiple project.xml entries')
    if (entry.isEncrypted() || ((entry.externalFileAttributes >>> 16) & 0xf000) === 0xa000) fail('expected a regular project.xml')
    if (entry.uncompressedSize > maxXmlBytes) fail('project.xml exceeds 16 MiB')
    const chunks = []
    let size = 0
    for await (const chunk of await zip.openReadStreamPromise(entry)) {
      size += chunk.length
      if (size > maxXmlBytes) fail('project.xml exceeds 16 MiB')
      chunks.push(chunk)
    }
    manifest = Buffer.concat(chunks)
    if (size !== entry.uncompressedSize || crc32(manifest) !== entry.crc32) fail('damaged project.xml')
  }
  if (!manifest) fail('missing root project.xml')
  return new TextDecoder('utf-8', { fatal: true }).decode(manifest)
}

function parseXml(xml) {
  const parser = new SaxesParser(), stack = []
  let root, count = 0
  parser.on('doctype', () => fail('document types are unsupported'))
  parser.on('opentag', ({ name, attributes }) => {
    if (++count > 200000 || stack.length >= 128) fail('project.xml exceeds the supported element count or nesting depth')
    const node = { name, a: attributes, children: [] }
    if (stack.length) stack.at(-1).children.push(node)
    else root = node
    stack.push(node)
  })
  parser.on('closetag', () => stack.pop())
  parser.write(xml).close()
  if (root?.name !== 'Project' || root.a.version !== '1.0') fail('expected Project version 1.0')
  return root
}

function numeric(raw, field, fallback) {
  if (raw === undefined && fallback !== undefined) return fallback
  if (typeof raw !== 'string' || !raw.trim() || !Number.isFinite(Number(raw))) fail('invalid ' + field)
  return Number(raw)
}
function integer(raw, field, min, max, fallback) {
  const value = numeric(raw, field, fallback)
  if (!Number.isInteger(value) || value < min || value > max) fail('invalid ' + field)
  return value
}
const timeUnits = new Set(['beats', 'seconds'])
function timeUnit(unit) {
  if (!timeUnits.has(unit)) fail('unknown note/transport time unit ' + unit)
  return unit
}
// An automation lane's time unit. Cubase 14 writes `unit="seconds"`, where
// the format keeps the unit of the values, and leaves `timeUnit` out; its
// tempo values are still BPM. A lane naming no time unit on an arrangement
// in seconds is not guessed at.
const cubaseTimeInUnit = lane => lane.a.timeUnit === undefined && lane.a.unit === 'seconds'
function automationTime(lane, arrangementUnit) {
  if (lane.a.timeUnit !== undefined) return timeUnit(lane.a.timeUnit)
  if (cubaseTimeInUnit(lane)) return 'seconds'
  if (arrangementUnit === 'seconds') fail('tempo or meter automation names no time unit on an arrangement in seconds')
  return 'beats'
}

// Positions in seconds are placed in beats by the tempo map, whose steps
// hold each tempo until the next one.
function tempoMap(steps) {
  return seconds => {
    let low = 0, high = steps.length - 1
    while (low < high) {
      const middle = (low + high + 1) >> 1
      if (steps[middle].seconds <= seconds) low = middle
      else high = middle - 1
    }
    const step = steps[low]
    return step.beats + (seconds - step.seconds) * step.bpm / 60
  }
}
function toTick(time) {
  // Bound the number of overflow VLQs the SMF writer can emit for long rests.
  const tick = Math.round(time * PPQ)
  if (!Number.isSafeInteger(tick) || tick < 0 || tick > 0x0fffffff * 16384) fail('beat position outside the supported MIDI range')
  return tick
}

// The tempo and meter as MIDI events, and the map placing positions in
// seconds in beats.
function conductor(root, arrangement, warnings, arrangementUnit) {
  const transport = child(root, 'Transport')
  const baseTempo = child(transport, 'Tempo'), baseMeter = child(transport, 'TimeSignature')
  const tempos = new Map(), meters = new Map()
  const bpmOf = value => {
    const bpm = numeric(value, 'tempo'), micros = Math.round(60e6 / bpm)
    if (!Number.isInteger(micros) || micros < 1 || micros > 0xffffff) fail('tempo outside the MIDI tempo range')
    return bpm
  }
  const tempo = (beat, bpm) => {
    const tick = toTick(beat), micros = Math.round(60e6 / bpm)
    tempos.set(tick, { tick, kind: 'meta', type: 0x51, data: [micros >> 16, micros >> 8 & 255, micros & 255] })
  }
  const meter = (tick, a) => {
    const numerator = integer(a.numerator, 'meter numerator', 1, 255)
    const power = Math.log2(integer(a.denominator, 'meter denominator', 1, 128))
    if (!Number.isInteger(power)) fail('meter denominator must be a power of two')
    meters.set(tick, { tick, kind: 'meta', type: 0x58, data: [numerator, power, 24, 8] })
  }
  if (baseTempo?.a.unit && baseTempo.a.unit !== 'bpm') fail('expected tempo in BPM')
  let initial = 120, initialGiven = baseTempo?.a.value !== undefined
  if (initialGiven) initial = bpmOf(baseTempo.a.value)
  if (baseMeter) meter(0, baseMeter.a)
  const lanes = arrangement.children.filter(lane => ['TempoAutomation', 'TimeSignatureAutomation'].includes(lane.name))
  const pointsOf = lane => lane.children.filter(point => point.name !== 'Target')
    .map(point => ({ ...point, time: numeric(point.a.time, 'automation time') })).sort((a, b) => a.time - b.time)
  // Each tempo step at its place in both beats and seconds.
  const steps = [{ beats: 0, seconds: 0, bpm: initial }]
  for (const lane of lanes.filter(lane => lane.name === 'TempoAutomation')) {
    const unit = automationTime(lane, arrangementUnit)
    if (lane.a.unit && lane.a.unit !== 'bpm' && !cubaseTimeInUnit(lane)) fail('expected tempo automation in BPM')
    const points = pointsOf(lane)
    for (const [index, point] of points.entries()) {
      if (point.name !== 'RealPoint') fail('unsupported transport automation point ' + point.name)
      const mode = point.a.interpolation ?? 'hold', next = points[index + 1]
      if (!['hold', 'linear'].includes(mode)) fail('unknown tempo interpolation')
      // Some DAWs encode a tempo step as two linear points at the same
      // position. Flat segments and zero-length jumps are exact SMF steps.
      if (mode === 'linear' && next && next.time > point.time && Number(point.a.value) !== Number(next.a.value)) {
        fail('tempo ramps require a stepped-tempo or MIDI export')
      }
      const before = steps.at(-1), bpm = bpmOf(point.a.value)
      if (point.time < (unit === 'seconds' ? before.seconds : before.beats)) fail('tempo points out of order')
      const step = unit === 'seconds'
        ? { seconds: point.time, beats: before.beats + (point.time - before.seconds) * before.bpm / 60, bpm }
        : { beats: point.time, seconds: before.seconds + (point.time - before.beats) * 60 / before.bpm, bpm }
      if (step.beats === before.beats) steps[steps.length - 1] = step
      else steps.push(step)
      if (step.beats === 0) initialGiven = true
    }
  }
  if (!initialGiven) warnings.add('Initial tempo was unspecified. MIDI starts at 120 BPM.')
  for (const step of steps) tempo(step.beats, step.bpm)
  const beatsAt = tempoMap(steps)
  for (const lane of lanes.filter(lane => lane.name === 'TimeSignatureAutomation')) {
    const unit = automationTime(lane, arrangementUnit)
    for (const point of pointsOf(lane)) {
      if (point.name !== 'TimeSignaturePoint') fail('unsupported transport automation point ' + point.name)
      meter(toTick(unit === 'seconds' ? beatsAt(point.time) : point.time), point.a)
    }
  }
  if (!meters.has(0)) { meter(0, { numerator: '4', denominator: '4' }); warnings.add('Initial meter was unspecified. MIDI starts in 4/4.') }
  return { events: [...tempos.values(), ...meters.values()].sort((a, b) => a.tick - b.tick), beatsAt }
}

function inspectStructure(root, warnings) {
  const tracks = new Map()
  function register(node) {
    if (node.name !== 'Track') return
    const id = node.a.id
    if (id !== undefined) {
      if (tracks.has(id)) fail('duplicate track identifier')
      tracks.set(id, { name: node.a.name || id, notes: [], horizon: 0 })
    }
    const channel = child(node, 'Channel')
    if (channel) warnings.add('Mixer settings, sends, mute/solo and routing remain in the original project.')
    if (child(channel, 'Devices')?.children.length) warnings.add('Plug-ins and device state remain in the original project. MIDI playback uses the Studio instrument.')
    node.children.forEach(register)
  }
  child(root, 'Structure')?.children.forEach(register)
  return tracks
}

// `beatsAt` places a position in seconds in beats. A timeline keeps one time
// unit from the arrangement's top down; a clip whose content uses the other
// one would need its offset in both.
function arrangementNotes(lanes, tracks, warnings, beatsAt, transportIds) {
  // Precompute note-bearing subtrees. Audio/warped-audio clips have independent
  // units and loops and must not prevent a valid neighboring MIDI lane import.
  const relevant = new Set()
  function index(node) {
    let musical = node.name === 'Note' || node.name === 'Clip' && node.a.reference !== undefined
    for (const item of node.children) if (index(item)) musical = true
    if (musical) relevant.add(node)
    if (['Audio', 'Video'].includes(node.name)) warnings.add('Audio and video remain in the original project. Only arranged MIDI notes are audible.')
    // Tempo or meter changes inside the lanes would move every later note;
    // only the arrangement's own tempo and meter lanes are read.
    if (['TempoAutomation', 'TimeSignatureAutomation'].includes(node.name) ||
        node.name === 'Points' && transportIds.has(child(node, 'Target')?.a.parameter)) {
      fail('tempo or meter automation inside arrangement lanes requires a DAW export with them on the arrangement')
    }
    if (node.name === 'Points') warnings.add('Expression and non-transport automation remain in the original project.')
    if (node.name === 'ClipSlot') warnings.add('Launcher slots remain in the original project.')
    return musical
  }
  index(lanes)
  let horizon = 0, visits = 0
  function walk(node, trackId, origin, low, high, unit, wrapBoundary) {
    if (++visits > 400000) fail('expanded arrangement exceeds 400,000 timeline elements; consolidate loops before import')
    const { a } = node
    if (node.name === 'Clip' && ['false', '0'].includes(a.enable)) return
    if (!relevant.has(node)) return
    const target = a.track ?? trackId
    if (a.timeUnit !== undefined && timeUnit(a.timeUnit) !== unit) {
      if (origin !== 0 || low !== 0 || high !== Infinity) fail('a timeline that changes time unit inside a clip requires consolidation before import')
      unit = a.timeUnit
    }
    const beat = unit === 'seconds' ? beatsAt : time => time
    if (node.name === 'Clip') {
      if (a.reference !== undefined) fail('linked clips require consolidation before import')
      if (a.enable !== undefined && !['true', '1'].includes(a.enable)) fail('invalid clip enable flag')
      if (timeUnit(a.contentTimeUnit ?? unit) !== unit) fail('a clip whose content uses another time unit requires consolidation before import')
      const at = origin + numeric(a.time, 'clip time')
      const playStart = numeric(a.playStart, 'clip playback start', 0)
      const playStop = numeric(a.playStop, 'clip playback stop', Infinity)
      const duration = numeric(a.duration, 'clip duration', playStop - playStart)
      if (!Number.isFinite(duration) || duration < 0 || playStop < playStart) fail('invalid or unspecified clip duration and playback bounds')
      if (numeric(a.fadeInTime, 'clip fade-in', 0) || numeric(a.fadeOutTime, 'clip fade-out', 0)) fail('note clips with fades require consolidation before import')
      const left = Math.max(low, at), right = Math.min(high, at + duration)
      if (right <= left) return
      horizon = Math.max(horizon, toTick(beat(right)))
      const render = (from, until, offset, boundary) => {
        if (until <= from) return
        for (const item of node.children) walk(item, target, offset, from, until, unit, boundary)
      }
      if (a.loopStart === undefined && a.loopEnd === undefined) {
        render(left, Math.min(right, at + playStop - playStart), at - playStart, wrapBoundary)
      } else {
        const first = numeric(a.loopStart, 'clip loop start', 0), last = numeric(a.loopEnd, 'clip loop end')
        if (last <= first || playStart >= last) fail('invalid clip loop bounds or playback start')
        const firstWrap = at + last - playStart, period = last - first
        if (right > firstWrap && playStop !== Infinity && playStop !== last) fail('ambiguous loop playback stop; consolidate the clip before import')
        render(left, Math.min(right, firstWrap, at + playStop - playStart), at - playStart, wrapBoundary)
        if (right > firstWrap) {
          if (Math.round((beat(firstWrap + period) - beat(firstWrap)) * PPQ) < 1) fail('loop is shorter than the 960 PPQ grid')
          const firstPass = Math.max(0, Math.floor((left - firstWrap) / period))
          const count = Math.ceil((right - firstWrap) / period)
          if (count - firstPass > 400000 - visits) fail('expanded arrangement exceeds 400,000 timeline elements; consolidate loops before import')
          for (let pass = firstPass; pass < count; pass++) {
            const start = firstWrap + pass * period
            render(Math.max(left, start), Math.min(right, firstWrap + (pass + 1) * period), start - first, start)
          }
        }
      }
      return
    }
    if (node.name === 'Note') {
      const track = tracks.get(target)
      if (!track) fail('note lane does not resolve to a structure track')
      const start = origin + numeric(a.time, 'note time'), duration = numeric(a.duration, 'note duration')
      if (duration <= 0) fail('note duration must be positive')
      if (wrapBoundary !== undefined && start < wrapBoundary && start + duration > wrapBoundary) fail('a sustained note crosses the loop restart; consolidate the clip before import')
      const clippedStart = Math.max(start, low), clippedEnd = Math.min(start + duration, high)
      if (clippedEnd <= clippedStart) return
      const tick = toTick(beat(clippedStart)), off = toTick(beat(clippedEnd))
      if (off <= tick) fail('note is shorter than the 960 PPQ grid')
      const vel = numeric(a.vel, 'note velocity', 100 / 127), rel = numeric(a.rel, 'release velocity', 0)
      if (vel < 0 || vel > 1 || rel < 0 || rel > 1) fail('velocity must be between 0 and 1')
      if (a.vel === undefined) warnings.add('Notes without velocity use MIDI velocity 100.')
      if (node.children.length) warnings.add('Per-note expression remains in the original project.')
      if (vel === 0) { warnings.add('Silent zero-velocity notes remain in the original project.'); return }
      track.notes.push({ tick, off, pitch: integer(a.key, 'note key', 0, 127), channel: integer(a.channel, 'note channel', 0, 15, 0),
        velocity: Math.max(1, Math.round(vel * 127)), release: Math.round(rel * 127) })
      track.horizon = Math.max(track.horizon, off)
      return
    }
    if (!['Lanes', 'Notes', 'Clips'].includes(node.name)) fail('unsupported note timeline ' + node.name)
    for (const item of node.children) walk(item, target, origin, low, high, unit, wrapBoundary)
  }
  walk(lanes, undefined, 0, 0, Infinity, 'beats')
  return horizon
}

// Each track's notes as SMF tracks, as a Cubase project put in the library
// plays them. One MIDI channel holds one note of a pitch at a time, so:
// General MIDI percussion (channel ten) keeps its channel across tracks, and
// a drum note ends where the next one of its pitch starts; other notes of
// one pitch that overlap go to a further layer of their track, a track of
// its own on a free channel.
function midiTracks(tracks, warnings) {
  const used = new Set(), requested = new Set(), drums = []
  for (const track of tracks.values()) for (const n of track.notes) requested.add(n.channel)
  const freeChannel = (refusal = 'track routing exceeds a single MIDI port') => {
    const ch = Array.from({ length: 16 }, (_, n) => n).find(n => n !== 9 && !requested.has(n) && !used.has(n))
    if (ch === undefined) fail(refusal)
    used.add(ch)
    return ch
  }
  // A layer's name says which track it belongs to and is no track's own.
  const names = new Set([...tracks.values()].map(t => t.name))
  const layerName = (name, layer) => {
    let n = layer + 1
    while (names.has(`${name} (${n})`)) n++
    names.add(`${name} (${n})`)
    return `${name} (${n})`
  }
  const layered = []
  for (const [order, { name, notes, horizon }] of [...tracks.values()].entries()) {
    if (!notes.length) continue
    const mapping = new Map(), layers = [[]], until = new Map()
    for (const source of notes.toSorted((a, b) => a.tick - b.tick || a.pitch - b.pitch)) {
      if (!mapping.has(source.channel)) {
        let ch = source.channel
        if (used.has(ch) && ch !== 9) {
          ch = freeChannel()
          warnings.add('Independent tracks sharing a MIDI channel were assigned separate playback channels.')
        }
        used.add(ch); mapping.set(source.channel, ch)
      }
      const note = { ...source, channel: mapping.get(source.channel) }
      if (note.channel === 9) { drums.push({ note, order }); layers[0].push(note); continue }
      // The first layer free for this channel and pitch.
      const key = note.channel * 128 + note.pitch, ends = until.get(key) ?? []
      let layer = ends.findIndex(off => off <= note.tick)
      if (layer === -1) layer = ends.length
      ends[layer] = note.off
      until.set(key, ends)
      ;(layers[layer] ??= []).push(note)
    }
    if (layers.length > 1) warnings.add('Overlapping notes of one pitch are kept on further layers of their track.')
    layers.forEach((list, layer) => layered.push({ name: layer ? layerName(name, layer) : name, base: name, notes: list, horizon, layer }))
  }
  // Each further layer plays its base channels on free ones.
  for (const track of layered.filter(t => t.layer > 0)) {
    const moved = new Map()
    track.notes = track.notes.map(note => {
      if (!moved.has(note.channel)) moved.set(note.channel, freeChannel(`overlapping notes of one pitch on "${track.base}" need more MIDI channels than one port holds`))
      return { ...note, channel: moved.get(note.channel) }
    })
  }
  // At one tick the Studio transport merges SMF tracks in track order, so a
  // drum note on a later track ends a tick before the next one on an earlier
  // track starts. Where that leaves no tick for the earlier hit, the two are
  // one hit: on the earlier track, as long as the longer and as loud as the
  // louder.
  drums.sort((a, b) => a.note.tick - b.note.tick || a.order - b.order)
  const lastDrum = new Map()
  for (const entry of drums) {
    const before = lastDrum.get(entry.note.pitch)
    const cut = before && entry.note.tick - (before.order > entry.order ? 1 : 0)
    if (before && before.note.off > cut) {
      if (cut <= before.note.tick) {
        before.note.velocity = Math.max(entry.note.velocity, before.note.velocity)
        before.note.off = Math.max(entry.note.off, before.note.off)
        entry.note.dropped = true
        warnings.add('Drum notes of one pitch at the same moment play once.')
        continue
      }
      warnings.add('Overlapping drum notes of one pitch end where the next one starts.')
      before.note.off = cut
    }
    lastDrum.set(entry.note.pitch, entry)
  }
  for (const track of layered) {
    if (track.notes.length && track.notes.every(n => n.dropped)) warnings.add(`"${track.name}" only doubles drum hits of another track and is left out.`)
  }
  const output = layered.filter(t => t.notes.some(n => !n.dropped)).map(({ name, notes, horizon }) => {
    const events = notes.filter(n => !n.dropped).flatMap(note => [
      { tick: note.tick, kind: 'channel', bytes: [0x90 | note.channel, note.pitch, note.velocity] },
      { tick: note.off, kind: 'channel', bytes: [0x80 | note.channel, note.pitch, note.release] }])
    events.sort((a, b) => a.tick - b.tick || a.bytes[0] - b.bytes[0])
    // A merged drum hit may outlast its own track's notes.
    return [{ tick: 0, kind: 'meta', type: 3, data: [...Buffer.from(name)] }, ...events, end(Math.max(horizon, events.at(-1).tick))]
  })
  if (!output.length) fail('the arrangement has no audible MIDI notes to import')
  return output
}

export async function importDawproject(name, original) {
  let root
  try { root = parseXml(await readManifest(original)) }
  catch (error) {
    if (!error.code) throw error
    throw new Error('DAWproject: unreadable project.xml (' + error.message + ')')
  }
  const warnings = new Set()
  const arrangement = child(root, 'Arrangement'), lanes = child(arrangement, 'Lanes')
  if (!lanes) fail('no arrangement lanes to import')
  if (child(root, 'Scenes')?.children.length) warnings.add('Launcher scenes remain in the original project.')
  if (child(arrangement, 'Markers')?.children.length) warnings.add('Arrangement markers remain in the original project.')
  const tracks = inspectStructure(root, warnings)
  const { events: transport, beatsAt } = conductor(root, arrangement, warnings, lanes.a.timeUnit === undefined ? 'beats' : timeUnit(lanes.a.timeUnit))
  const transportPart = child(root, 'Transport')
  const transportIds = new Set(['Tempo', 'TimeSignature'].map(name => child(transportPart, name)?.a.id).filter(Boolean))
  const horizon = arrangementNotes(lanes, tracks, warnings, beatsAt, transportIds)
  const music = midiTracks(tracks, warnings)
  transport.push(end(Math.max(horizon, transport.at(-1).tick)))
  return { kind: 'dawproject', title: basename(name, extname(name)), warnings: [...warnings],
    bytes: await encodeMidiFile({ division: PPQ, tracks: [transport, ...music] }) }
}
