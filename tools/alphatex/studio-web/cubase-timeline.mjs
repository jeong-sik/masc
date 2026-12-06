// What a Cubase arrangement places in time. Arrangement positions are ticks,
// 480 to a quarter note. An object's start is in its parent's time; its length
// and offset are in its own: an audio event counts samples of its clip, a part
// counts ticks.
import { UnreadableLayout, archiveReader, byteClaims } from './cubase-archive.mjs'
import { audioEventDetails, eventColors, mutedFlag, partEventLayer, trackColorIndex } from './cubase-event-details.mjs'
import { midiPartEvents } from './cubase-midi.mjs'

export const ticksPerQuarter = 480

const kinds = new Map([
  ['MFolderTrack', 'Folder'], ['MMidiTrackEvent', 'MIDI'], ['MAudioTrackEvent', 'Audio'],
  ['MInstrumentTrackEvent', 'Instrument'], ['MDrumTrackEvent', 'Drums'], ['MSamplerTrackEvent', 'Sampler'],
  ['MDeviceTrackEvent', 'Channel'], ['MGroupTrackEvent', 'Group'], ['MFxTrackEvent', 'FX'],
  ['MMarkerTrackEvent', 'Marker'], ['MChordTrackEvent', 'Chord'],
])
const conductorKinds = new Map([['MTempoTrackEvent', 'Tempo'], ['MSignatureTrackEvent', 'Time signature']])
// Track nodes that begin with the track name.
const namedNodes = new Set(['MTrackList', 'MListNode', 'MChordTrackNode'])
const denominators = new Set([1, 2, 4, 8, 16, 32, 64])
// One millisecond: Cubase writes each tempo point's time to far better than this.
const tempoTolerance = 1e-3

const f32 = input => input.view.getFloat32(input.take(4))
const f64 = input => input.view.getFloat64(input.take(8))
function unreadable(message) { throw new UnreadableLayout(message) }

export const barTicks = ({ numerator, denominator }) => numerator * ticksPerQuarter * 4 / denominator

// Seconds from point a to `ticks` past it. A point marked as a ramp is reached
// from the point before it by a tempo that moves linearly in beats. Before the
// first point the first tempo holds.
function secondsAcross(a, b, ticks) {
  const beats = ticks / ticksPerQuarter
  if (!b?.ramp || b.bpm === a.bpm || ticks < 0) return beats * 60 / a.bpm
  const slope = (b.bpm - a.bpm) / ((b.tick - a.tick) / ticksPerQuarter)
  return 60 / slope * Math.log1p(slope * beats / a.bpm)
}

function ticksAcross(a, b, seconds) {
  if (!b?.ramp || b.bpm === a.bpm || seconds < 0) return seconds * a.bpm / 60 * ticksPerQuarter
  const slope = (b.bpm - a.bpm) / ((b.tick - a.tick) / ticksPerQuarter)
  return a.bpm * Math.expm1(seconds * slope / 60) / slope * ticksPerQuarter
}

// The last point at or before `value`, found by halving, as a view asks this
// for every pixel column.
function segment(points, key, value) {
  let low = 0, high = points.length - 1
  while (low < high) {
    const middle = (low + high + 1) >> 1
    if (points[middle][key] <= value) low = middle
    else high = middle - 1
  }
  return low
}

export function secondsAtTick(tempo, tick) {
  const i = segment(tempo.points, 'tick', tick), a = tempo.points[i]
  return a.seconds + secondsAcross(a, tempo.points[i + 1], tick - a.tick)
}

export function tickAtSeconds(tempo, seconds) {
  const i = segment(tempo.points, 'seconds', seconds), a = tempo.points[i]
  return a.tick + ticksAcross(a, tempo.points[i + 1], seconds - a.seconds)
}

// A tempo point holds f32 seconds per quarter note, the f64 time in seconds and
// the f64 tick it sits on, and a two-byte ramp flag for the way in from the
// point before. Each point's stored time
// must follow from the points before it, or the map is not used.
function tempoTrack(body) {
  const count = body.u32(), points = []
  if (!count) unreadable('Empty Cubase tempo track')
  for (let i = 0; i < count; i++) {
    const secondsPerQuarter = f32(body), seconds = f64(body), tick = f64(body), ramp = Number(body.number(2))
    if (!(secondsPerQuarter > 0) || ![secondsPerQuarter, seconds, tick].every(Number.isFinite) || ramp > 1) {
      unreadable('Unknown Cubase tempo point')
    }
    points.push({ tick, seconds, bpm: 60 / secondsPerQuarter, ramp: ramp === 1 })
  }
  const rehearsalBpm = f32(body)
  if (!(rehearsalBpm > 0) || !Number.isFinite(rehearsalBpm)) unreadable('Invalid Cubase rehearsal tempo')
  points.forEach((point, i) => {
    const before = points[i - 1]
    // A ramp needs room to move in; a jump may share the tick of the point before.
    const order = before ? point.tick > before.tick || (point.tick === before.tick && !point.ramp) : point.tick === 0
    const expected = before ? before.seconds + secondsAcross(before, point, point.tick - before.tick) : 0
    if (!order || !(Math.abs(point.seconds - expected) <= tempoTolerance)) unreadable('Inconsistent Cubase tempo map')
  })
  return { points, rehearsalBpm }
}

// A time signature change holds a u32 tick, u16 numerator and denominator, and
// eight bytes this reader does not use. Each change falls on a bar line of the
// signature before it.
function signatureTrack(body) {
  const count = body.u32(), changes = []
  if (!count) unreadable('Empty Cubase signature track')
  for (let i = 0; i < count; i++) {
    const tick = body.u32(), numerator = Number(body.number(2)), denominator = Number(body.number(2))
    body.take(8)
    const before = changes.at(-1)
    if (numerator < 1 || !denominators.has(denominator)
        || (before ? tick <= before.tick || (tick - before.tick) % barTicks(before) : tick !== 0)) {
      unreadable('Inconsistent Cubase time signature')
    }
    changes.push({ tick, numerator, denominator })
  }
  return changes
}

// Timed objects begin with a two-byte flag word, then their start, length and
// offset. Of the flags only the muted bit is read.
function placement(body) {
  const flags = Number(body.number(2))
  const start = f64(body), length = f64(body), offset = f64(body)
  if (![start, length, offset].every(Number.isFinite) || length < 0) unreadable('Invalid Cubase event placement')
  return { start, length, offset, muted: (flags & mutedFlag) !== 0 }
}

export function readArrangement(archive, width) {
  const next = archiveReader(archive, width), origin = archive.pos, size = archive.end - origin
  const result = { tracks: [], tempo: null, signatures: null, eventColors: null, trackListComplete: true, timelineComplete: true }
  // Every track, event and hit point belongs to one list. A list that names
  // one another list already holds is broken and stops there: lists whose
  // bytes overlap would otherwise walk the same members once per list.
  const members = new Set(), nodes = new Set(), conductors = new Set()
  function member(object) {
    if (members.has(object.at)) return false
    members.add(object.at)
    return true
  }
  const clips = new Map(), parts = new Map()
  // The highest color index any track or event names, checked against the
  // project's colors once they are read.
  let highestColor = -1
  function partial(error) {
    if (!(error instanceof UnreadableLayout)) throw error
    result.timelineComplete = false
  }
  // Clips and parts are shared. Each is read once, and one that cannot be read
  // fails every event that names it without being read again.
  function remembered(cache, object, read) {
    if (!cache.has(object.at)) {
      cache.set(object.at, null)
      cache.set(object.at, read(object))
    }
    const value = cache.get(object.at)
    if (value === null) unreadable('Unreadable shared Cubase object')
    return value
  }

  function conductor(object) {
    if (conductors.has(object.at)) return
    conductors.add(object.at)
    const field = object.name === 'MTempoTrackEvent' ? 'tempo' : object.name === 'MSignatureTrackEvent' ? 'signatures' : null
    if (!field || result[field]) unreadable('Unknown Cubase conductor track')
    result[field] = field === 'tempo' ? tempoTrack(object.body) : signatureTrack(object.body)
  }

  // A list node names its time domain before its events. Domain 0 counts ticks
  // under the project's tempo and signature tracks. Returns the event count.
  function listHead(body) {
    if (body.u32() !== 0) unreadable('Unknown Cubase time domain')
    for (const object of [next(body), next(body)]) {
      try { conductor(object) } catch (error) { partial(error) }
    }
    return body.u32()
  }

  // The events a list holds, and whether all of them were read. An audio
  // event joined to an earlier one by a crossfade names it by its place in
  // the list; one whose partner is not an earlier event of the list leaves
  // the list read in part.
  function timedEvents(body, accept) {
    const count = listHead(body), events = []
    let whole = true
    for (let i = 0; i < count; i++) {
      const object = next(body)
      if (!member(object)) { whole = false; break }
      try {
        const event = accept(object)
        if (event) events.push(event)
        else whole = false
      } catch (error) { partial(error); whole = false }
    }
    if (body.pos !== body.end) whole = false
    const placeOf = new Map(events.map((event, i) => [positions.get(event), i]))
    events.forEach((event, i) => {
      if (!crossfades.has(event)) return
      const from = placeOf.get(crossfades.get(event))
      if (from < i) event.crossfadeFrom = from
      else whole = false
    })
    if (!whole) result.timelineComplete = false
    return { events, whole }
  }

  // An audio clip: its name, time domain 10 with the f64 seconds per sample,
  // hit points, then its file path: the file name, a file type (a
  // four-character code and three strings), u32 path kind, u16, and folder.
  function clip(object) {
    return remembered(clips, object, readClip)
  }
  function readClip(object) {
    if (object.name !== 'PAudioClip') unreadable('Unknown Cubase audio clip')
    const body = object.body, name = body.string()
    if (body.u32() !== 10) unreadable('Unknown Cubase clip time domain')
    const secondsPerSample = f64(body)
    if (!(secondsPerSample > 0) || !Number.isFinite(secondsPerSample)) unreadable('Invalid Cubase sample period')
    for (let hits = body.u32(); hits; hits--) if (!member(next(body))) unreadable('Repeated Cubase hit point')
    const path = next(body)
    if (path.name !== 'FNPath') unreadable('Unknown Cubase file path')
    const file = path.body.string()
    path.body.take(4)
    for (let i = 0; i < 3; i++) path.body.string()
    path.body.take(4 + 2)
    const folder = path.body.string()
    return { name, file, folder, secondsPerSample }
  }

  // An event whose details after the clip cannot be read is still placed,
  // with its layer unknown.
  // Where each audio event was read, as a reference names it, and the
  // reference a crossfade's later event holds to the earlier one.
  const positions = new Map(), crossfades = new Map()
  function audioEvent(object) {
    if (object.name !== 'MAudioEvent') return null
    const event = { type: 'audio', ...placement(object.body), clip: clip(next(object.body)), layer: null }
    positions.set(event, object.at - origin)
    try {
      const { details, crossfadeFrom } = audioEventDetails(object, next, width, claimDetails)
      Object.assign(event, details)
      if (crossfadeFrom !== undefined) crossfades.set(event, crossfadeFrom)
      if (event.colorIndex !== undefined) highestColor = Math.max(highestColor, event.colorIndex)
    } catch (error) { partial(error) }
    return event
  }

  // A part node never holds another part, so in a file Cubase wrote no two
  // part bodies share a byte. A body that overlaps one already read would read
  // those bytes again, once for every node that claims them, so it is refused.
  // A refused body's bytes up to the overlap are claimed as well: each byte is
  // looked at once, however many nodes overlap.
  const claim = byteClaims(origin, size, 'Overlapping Cubase parts')
  // What follows an event's clip and a track's node is claimed the same way,
  // in its own map: part bodies hold events, so the two kinds of claim nest.
  const claimDetails = byteClaims(origin, size, 'Overlapping Cubase event details')

  // A MIDI part whose events cannot be read is still placed, without notes.
  function midiPart(body) {
    try {
      return midiPartEvents(body, listHead(body), next)
    } catch (error) {
      partial(error)
      return { notes: null, otherEvents: 0 }
    }
  }

  // An audio part's events, and whether all were read: where one was not,
  // what the part plays is not known.
  function audioPartEvents(body) {
    const { events, whole } = timedEvents(body, audioEvent)
    return { events, eventsComplete: whole }
  }

  // Shared copies of a part name one part node; it is read once. The node's
  // class, kept with what was read, decides which kind of part event it fits.
  function part(type, object) {
    const body = object.body, place = placement(body)
    const found = remembered(parts, next(body), node => {
      claim(node.body.pos, node.body.end)
      return {
        name: node.name, value: {
          name: node.body.string(),
          ...(node.name === 'MAudioPart' ? audioPartEvents(node.body) : {}),
          ...(node.name === 'MMidiPart' ? midiPart(node.body) : {}),
        },
      }
    })
    if (found.name !== (type === 'midi' ? 'MMidiPart' : 'MAudioPart')) unreadable('Unknown Cubase part')
    // Each copy keeps its own layer after the part; one that cannot be read
    // is unknown.
    let layer = null
    try {
      layer = partEventLayer(body, type === 'midi', next, width, claimDetails)
    } catch (error) { partial(error) }
    return { type: type + '-part', ...place, ...found.value, layer }
  }

  function marker(object) {
    const body = object.body, name = body.string(), id = body.u32()
    const { start, length, offset } = placement(body)
    return { type: object.name === 'MRangeMarkerEvent' ? 'range' : 'marker', id, name, start, length, offset }
  }

  function trackEvent(object) {
    switch (object.name) {
      case 'MAudioEvent': return audioEvent(object)
      case 'MMidiPartEvent': return part('midi', object)
      case 'MAudioPartEvent': return part('audio', object)
      case 'MMarkerEvent': case 'MRangeMarkerEvent': return marker(object)
      default: return null
    }
  }

  function children(body) {
    body.take(4 + 8 + 2) // list flags, scale, list mode
    return { body, remaining: body.u32() }
  }

  try {
    const arrangement = next(archive)
    if (arrangement.name !== 'PArrangement') return { ...result, trackListComplete: false, timelineComplete: false }
    const root = next(arrangement.body)
    if (root.name !== 'MRoot') return { ...result, trackListComplete: false, timelineComplete: false }
    root.body.take(2 + 3 * 8)
    const list = next(root.body)
    if (list.name !== 'MTrackList') return { ...result, trackListComplete: false, timelineComplete: false }
    list.body.string()
    const stack = [children(list.body)]
    while (stack.length) {
      const parent = stack.at(-1)
      if (parent.remaining === 0) {
        if (parent.body.pos !== parent.body.end) result.trackListComplete = false
        stack.pop()
        continue
      }
      parent.remaining--
      const track = next(parent.body)
      const depth = stack.length - 1
      if (!member(track)) {
        result.trackListComplete = false
        parent.remaining = 0
        continue
      }
      // The tempo and signature tracks hold their own events in place of the
      // name-bearing node of the other tracks.
      const conductorKind = conductorKinds.get(track.name)
      if (conductorKind) {
        result.tracks.push({ name: '', kind: conductorKind, depth, events: [] })
        try { conductor(track) } catch (error) { partial(error) }
        continue
      }
      try {
        track.body.take(2 + 3 * 8)
        const node = next(track.body)
        if (nodes.has(node.at) || !namedNodes.has(node.name)) { result.trackListComplete = false; continue }
        nodes.add(node.at)
        const entry = { name: node.body.string(), kind: kinds.get(track.name) ?? track.name, depth, events: [] }
        result.tracks.push(entry)
        // A track whose attributes cannot be read has a color, unknown (null).
        try {
          const color = trackColorIndex(track.body, next, width, claimDetails)
          if (color !== undefined) {
            entry.colorIndex = color
            highestColor = Math.max(highestColor, color)
          }
        } catch (error) {
          entry.colorIndex = null
          partial(error)
        }
        if (node.name === 'MTrackList') stack.push(children(node.body))
        else if (node.name === 'MListNode') {
          // Whether every event of the list was read: where one was not,
          // what the track plays there is not known.
          entry.eventsComplete = false
          try {
            const { events, whole } = timedEvents(node.body, trackEvent)
            entry.events = events
            entry.eventsComplete = whole
          } catch (error) { partial(error) }
        } else {
          // A chord track lists its events like the others. Chord events are
          // not read, so a chord track with any makes the timeline partial.
          try { timedEvents(node.body, () => null) } catch (error) { partial(error) }
        }
      } catch (error) {
        if (!(error instanceof UnreadableLayout)) throw error
        result.trackListComplete = false
      }
    }
    try {
      result.eventColors = eventColors(root.body, next, width, claimDetails)
      if (highestColor >= result.eventColors.length) unreadable('Unknown Cubase color')
    } catch (error) { partial(error) }
  } catch (error) {
    if (!(error instanceof UnreadableLayout)) throw error
    result.trackListComplete = false
  }
  if (!result.tempo || !result.signatures) result.timelineComplete = false
  if (!result.trackListComplete) result.timelineComplete = false
  return result
}
