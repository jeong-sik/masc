// What a Studio project plays. The page makes its sound from these functions and
// the host exports the same MIDI from them, so nothing here needs Node or a package.
import { editMidiSourceNotes, encodeMidiFile, exportMidiSource, meterEvent, midiSourceInfo, midiSourceLanes, midiSourceProjection, tempoEvent } from './midi-source.mjs'
import { scoredPerformance } from './studio-clock.mjs'
import { joinedStaves } from './studio-sheet.mjs'
import { bendRangeEvents, bendRangeOf, laneEvents, setsBend, slideLanes, staffStrokes } from './studio-slide-sound.mjs'

const endTrack = tick => ({ tick, kind: 'meta', type: 0x2f, data: [] })

// Edits of different notes are one change to the document. An edit starts a new
// round when it needs the result of an earlier one: it names the same note. Ties
// are rounds of their own: they join notes as the edits before them left them, and
// notes that move together after them can land where the joined one was.
function editRounds(edits) {
  const rounds = []
  let round = null, named = new Set()
  for (const edit of edits) {
    const ids = [edit.id, edit.nextId].filter(id => id !== undefined)
    const turned = round && (edit.kind === 'tie') !== (round[0].kind === 'tie')
    if (!round || turned || ids.some(id => named.has(id))) {
      rounds.push(round = [])
      named = new Set()
    }
    round.push(edit)
    for (const id of ids) named.add(id)
    // The document names a note inserted without an ID, so a later edit of that
    // note can only be read once this round is applied.
    if (edit.kind === 'insert' && edit.id === undefined) round = null
  }
  return rounds
}

export function applySourceEdits(kind, source, edits) {
  if (!Array.isArray(edits)) throw new Error('Source edits must be a list')
  if (!edits.length) return source
  if (!['midi', 'dawproject'].includes(kind)) throw new Error('Source edits require an editable MIDI track')
  // Only the final validated document is published.
  return editRounds(edits).reduce((draft, round) =>
    editMidiSourceNotes(draft, round.map(({ tick, ...edit }) => ({ ...edit, start: tick }))), source)
}

function number(value, name, min, max = Number.MAX_SAFE_INTEGER) {
  if (!Number.isSafeInteger(value) || value < min || value > max) throw new Error('Invalid ' + name)
  return value
}
function label(value, name) {
  if (typeof value !== 'string' || !value.trim()) throw new Error('Missing ' + name)
  return value
}

// What a musician sets for a track: an instrument, a volume and a pan.
const soundFields = { program: 'MIDI program', level: 'channel volume', pan: 'channel pan' }
// At these a track plays as loud as its file says, and where it says.
export const neutralSound = { level: 100, pan: 64 }
const volumeController = 7, panController = 10, bankControllers = [0, 32]
const hasSound = value => Object.keys(soundFields).some(field => value[field] !== undefined)
const levelled = (value, level) => Math.min(127, Math.round(value * level / neutralSound.level))
const panned = (value, pan) => Math.max(0, Math.min(127, value + pan - neutralSound.pan))
const soundOf = value => Object.fromEntries(Object.entries(soundFields).filter(([field]) => value[field] !== undefined)
  .map(([field, name]) => [field, number(value[field], name, 0, 127)]))

// The sounds set for tracks of the source, by track ID. A part keeps its own.
export function normalizeSounds(sounds) {
  if (!sounds || typeof sounds !== 'object' || Array.isArray(sounds)) throw new Error('Expected sounds by track ID')
  return Object.fromEntries(Object.entries(sounds).map(([id, sound]) => {
    if (!sound || typeof sound !== 'object') throw new Error('Expected a sound for ' + id)
    return [id, soundOf(sound)]
  }).filter(([, sound]) => hasSound(sound)))
}
export const trackSounds = tracks => Object.fromEntries(tracks.filter(track => track.sound).map(({ id, sound }) => [id, sound]))

export function normalizeParts(parts) {
  if (!Array.isArray(parts)) throw new Error('Expected a list of MIDI parts')
  const ids = new Set()
  return parts.map(part => {
    const { id, name, channel, notes } = part
    label(id, 'part ID')
    if (ids.has(id) || id.startsWith('track-')) throw new Error('Choose a unique MIDI part ID')
    ids.add(id)
    label(name, 'part name')
    number(channel, 'MIDI channel', 0, 15)
    if (!Array.isArray(notes)) throw new Error('Expected MIDI part notes')
    for (const flag of ['muted', 'solo']) if (part[flag] !== undefined && typeof part[flag] !== 'boolean') throw new Error('Invalid MIDI track ' + flag)
    return { id, name, channel, ...(part.muted === undefined ? {} : { muted: part.muted }), ...(part.solo === undefined ? {} : { solo: part.solo }), ...soundOf(part), notes: notes.map(note => {
      const { tick, duration, pitch, velocity } = note
      number(tick, 'note tick', 0); number(duration, 'note duration', 1)
      number(tick + duration, 'note end', 1)
      number(pitch, 'note pitch', 0, 127); number(velocity, 'note velocity', 1, 127)
      return { ...(note.id === undefined ? {} : { id: label(note.id, 'note ID') }), tick, duration, pitch, velocity }
    }) }
  })
}

export function trackId(kind, index, channel) {
  return kind === 'gp' ? 'track-' + index : 'track-' + index + '-' + channel
}

export function describePerformance(doc, source, sounds = {}) {
  const { info, performance, lanes } = doc.sheet?.clock
    ? { info: midiSourceInfo(source), performance: scoredPerformance(source, doc.sheet), lanes: midiSourceLanes(source) }
    : midiSourceProjection(source)
  const releases = new Map(), channelSettings = {}
  const tracks = new Map(), tempos = [], meters = [], ports = new Map(), programs = new Map(), started = new Set()
  const addTrack = (index, channel) => {
    const id = trackId(doc.kind, index, channel)
    if (!tracks.has(id)) tracks.set(id, { id, index, name: doc.trackNames?.[index] || info.tracks[index].name,
      channel, channels: [], ...(sounds[id] ? { sound: sounds[id] } : {}), notes: [] })
    const track = tracks.get(id)
    if (!track.channels.includes(channel)) track.channels.push(channel)
    return track
  }
  // A track of the file stays, with its sound, when an edit takes its last note.
  for (const { track, channel } of lanes) addTrack(track, channel)
  for (const event of performance.events) {
    const tempo = tempoEvent(event), meter = meterEvent(event)
    if (tempo) tempos.push({ tick: event.tick, bpm: tempo.value })
    if (meter) meters.push({ tick: event.tick, numerator: meter.numerator, denominator: meter.denominator })
    if (event.kind === 'meta' && event.type === 0x21) {
      if (!ports.has(event.track)) ports.set(event.track, [])
      ports.get(event.track).push({ tick: event.tick, port: event.port })
    }
    if (event.kind === 'channel') {
      const [status, value, velocity] = event.bytes, type = status & 0xf0, track = addTrack(event.track, status & 15)
      rememberSetting(channelSettings, event)
      // An inserted fragment defaults to note-off at velocity zero. Keep
      // other releases with the note when a bar creates a second attack.
      if (type === 0x80 && velocity) releases.set(event.id, { kind: 'note-off', velocity })
      if (type === 0x90 && velocity === 0) releases.set(event.id, { kind: 'note-on-zero' })
      // Any track can set a channel's instrument. A track without notes has the first of its own.
      if (type === 0xc0) {
        programs.set(routeOf(event), value)
        if (event.tick === 0 || (!started.has(track) && track.program === undefined)) track.program = value
      } else if (type === 0x90 && velocity > 0 && !started.has(track)) {
        started.add(track)
        track.program = programs.get(routeOf(event))
      }
    }
  }
  for (const note of performance.notes) {
    const track = addTrack(note.track, note.channel)
    track.notes.push({ id: note.id, off: note.off, track: note.track, tick: note.start, duration: note.duration,
      port: note.port, channel: note.channel, pitch: note.pitch, velocity: note.velocity,
      ...(releases.has(note.off) && { release: releases.get(note.off) }) })
  }
  for (const track of tracks.values()) {
    if (ports.has(track.index)) track.ports = ports.get(track.index)
  }
  if (Object.keys(sounds).some(id => !tracks.has(id))) throw new Error('Choose a track of the project for a sound')
  if (!tempos.length || tempos[0].tick > 0) tempos.unshift({ tick: 0, bpm: 120 })
  if (!meters.length || meters[0].tick > 0) meters.unshift({ tick: 0, numerator: 4, denominator: 4 })
  const ticks = Math.max(performance.ticks, doc.sheet?.endTick ?? 0)
  return { ...(doc.warnings ? { warnings: doc.warnings } : {}), ppq: info.timing.ppq, ticks, tempos, meters,
    tracks: [...tracks.values()], bars: doc.bars ?? [], channelSettings }
}

// Notes of one pitch that share a lane sound on one key, where a release ends
// every one of them. MIDI tells keys apart by port and channel. A part plays on
// the first port, and with a sound of its own shares its channel with nothing.
export const sourceLane = ({ port, channel }) => port + ' ' + channel
export const partLane = part => hasSound(part) ? part.id : sourceLane({ port: 0, channel: part.channel })

// Preserve all imported overlaps; reject only those of a new part.
export function validatePartRoutes(parts, backingTracks) {
  if (!parts.some(part => part.notes.length)) return
  const lanes = new Map()
  const insert = (lane, source, note) => {
    if (!lanes.has(lane)) lanes.set(lane, new Map())
    const keys = lanes.get(lane)
    if (!keys.has(note.pitch)) keys.set(note.pitch, [])
    keys.get(note.pitch).push({ tick: note.tick, end: note.tick + note.duration, source })
  }
  for (const track of backingTracks) for (const note of track.notes) insert(sourceLane(note), true, note)
  for (const part of parts) for (const note of part.notes) insert(partLane(part), false, note)
  for (const keys of lanes.values()) for (const spans of keys.values()) {
    spans.sort((a, b) => a.tick - b.tick)
    let end = -1, addedEnd = -1
    for (const span of spans) {
      if (span.end > span.tick && span.tick < (span.source ? addedEnd : end)) {
        throw new Error('Overlapping notes on the same MIDI channel and key need separate channels')
      }
      end = Math.max(end, span.end)
      if (!span.source) addedEnd = Math.max(addedEnd, span.end)
    }
  }
}

const drumChannel = 9, portPrefix = 0x21, endOfExclusive = 0xf7
const routeOf = event => event.port * 16 + (event.bytes[0] & 15)
const portOf = route => Math.floor(route / 16)
const portChange = (tick, port) => ({ tick, kind: 'meta', type: portPrefix, data: [port] })
const channelEvent = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
const soundEvents = (tick, route, { program, level, pan }) => [
  ...program === undefined ? [] : [channelEvent(tick, 0xc0 | route % 16, program)],
  ...level === undefined ? [] : [channelEvent(tick, 0xb0 | route % 16, volumeController, level)],
  ...pan === undefined ? [] : [channelEvent(tick, 0xb0 | route % 16, panController, pan)],
]
// What a system exclusive message does is up to the maker of the instrument. Many
// files start with one that resets every channel, which also takes away the sounds
// chosen here. So they are set again after each message, at its last packet.
const endsExclusive = event => event.kind === 'sysex' && event.data.at(-1) === endOfExclusive

function partEvents(part, route = part.channel, resets = []) {
  const channel = route % 16, port = portOf(route)
  const events = [{ tick: 0, kind: 'meta', type: 3, data: [...new TextEncoder().encode(part.name)] }]
  if (port) events.push(portChange(0, port))
  const notes = []
  for (const { tick, duration, pitch, velocity } of part.notes) {
    notes.push(channelEvent(tick, 0x90 | channel, pitch, velocity), channelEvent(tick + duration, 0x80 | channel, pitch, 0))
  }
  notes.sort((a, b) => a.tick - b.tick || a.bytes[0] - b.bytes[0])
  const end = notes.at(-1)?.tick ?? 0
  const sounds = [0, ...resets.filter(tick => tick > 0 && tick < end)].flatMap(tick => soundEvents(tick, route, part))
  return [...events, ...[...sounds, ...notes].sort((a, b) => a.tick - b.tick), endTrack(end)]
}

// Where a new part plays, and on what. With an instrument of its own it can join
// a song that uses every channel: channelPlan then finds it one. Drums added to
// those of the file play the file's kit until they have their own.
export function newPartSound({ tracks, parts }, drums, program = 0) {
  const channelsOf = track => track.channels ?? [track.channel]
  if (drums) return { channel: drumChannel, ...tracks.some(track => channelsOf(track).includes(drumChannel)) ? {} : { program } }
  const used = new Set([...tracks, ...parts].flatMap(channelsOf))
  return { channel: Array.from({ length: 16 }, (_, channel) => channel).find(channel => channel !== drumChannel && !used.has(channel)) ?? 0, program }
}
// A phrase file keeps every part on a MIDI channel of its own, and drums have only one.
export const lacksChannel = ({ id, kind }, parts, { channel }) =>
  kind === 'phrase' && id.startsWith('native-') && parts.some(part => part.channel === channel)

const at = (track, route) => track + ' ' + route

// Which channel every track and part plays on, and the sounds set there.
//
// A channel has one instrument, one volume and one pan. So a track or part with
// a sound of its own plays alone on its channel: where others play there too, it
// moves to a free one, on a further MIDI port when the first is full.
function channelPlan(kind, performance, parts, sounds) {
  const used = new Set(performance.events.filter(event => event.kind === 'channel').map(routeOf)), taken = new Set([...used, ...parts.map(part => part.channel)])
  function free(drums) {
    let route = drums ? drumChannel : 0
    while (taken.has(route) || (route % 16 === drumChannel) !== drums) route += drums ? 16 : 1
    taken.add(route)
    return route
  }
  const add = (lists, route, to) => lists.set(route, [...lists.get(route) ?? [], to])
  const players = new Map(), partRoutes = new Map(), instruments = new Map()
  const plays = (route, id, track) => players.set(route, (players.get(route) ?? new Map()).set(id, track))
  for (const part of parts) {
    const shared = used.has(part.channel) || parts.some(other => other !== part && other.channel === part.channel)
    if (shared && hasSound(part)) {
      partRoutes.set(part.id, free(part.channel === drumChannel))
      // Drums added to those of the file play its kit until they have their own.
      if (part.program === undefined) add(instruments, part.channel, partRoutes.get(part.id))
    } else plays(part.channel, part.id)
  }
  if (Object.keys(sounds).length) for (const note of performance.notes) {
    plays(note.port * 16 + note.channel, trackId(kind, note.track, note.channel), note.track)
  }
  // A track that leaves a channel takes its notes, and a copy of what the file
  // sets for the channel, whichever tracks those events are on.
  const left = new Map(), copies = new Map(), settings = new Map()
  for (const [route, here] of players) for (const [id, track] of here) {
    if (!sounds[id]) continue
    const alone = here.size === 1 ? route : free(route % 16 === drumChannel)
    if (alone !== route) {
      left.set(at(id, route), alone)
      add(copies, route, alone)
    }
    settings.set(alone, { sound: sounds[id], track })
  }
  return { left, copies, instruments, settings, partRoutes, free, add }
}

// What is struck on each track or part with slides or hammers, by its ID.
function joinedStrokes({ kind, sheet }, performance, parts) {
  const staves = joinedStaves(sheet)
  if (!staves.length) return new Map()
  const notes = new Map(parts.map(part => [part.id, part.notes]))
  for (const note of performance.notes) {
    const id = trackId(kind, note.track, note.channel)
    if (!notes.has(id)) notes.set(id, [])
    notes.get(id).push({ ...note, tick: note.start })
  }
  return new Map(staves.filter(staff => notes.has(staff.id))
    .map(staff => [staff.id, staffStrokes(notes.get(staff.id), staff, performance.timing.ppq)]))
}
const slidesIn = strokes => strokes.filter(({ bends }) => bends.length)

// Gives the slides of these tracks and parts channels of their own, with the sound they
// would have had. The keys of the file that slide there, and those that are reached
// without a pick, are named by their events.
function planSlides({ kind, strokes, performance, parts, sounds, resets, sounding }, { copies, instruments, settings, free, add }) {
  const tracks = [], routes = new Set(), silent = new Set(), velocities = new Map()
  const lanesOf = (name, slides, routed) => {
    for (const groups of slideLanes(slides, performance.timing.ppq)) {
      const route = free(false), channel = route % 16, port = portOf(route), range = bendRangeOf(groups)
      routes.add(route)
      const own = routed(route), end = Math.max(...groups.flat().map(({ tick, duration }) => tick + duration))
      const setup = [0, ...resets.filter(tick => tick > 0 && tick < end)]
        .flatMap(tick => [...own ? soundEvents(tick, route, own) : [], ...bendRangeEvents(tick, channel, range)])
      tracks.push([{ tick: 0, kind: 'meta', type: 3, data: [...new TextEncoder().encode(name)] },
        ...port ? [portChange(0, port)] : [],
        ...[...setup, ...laneEvents(groups, channel, range)].sort((a, b) => a.tick - b.tick), endTrack(end)])
    }
  }
  for (const part of parts) {
    if (!strokes.has(part.id) || !sounding(part)) continue
    lanesOf(part.name, slidesIn(strokes.get(part.id)), route => {
      if (!hasSound(part)) return void add(copies, part.channel, route)
      if (part.program === undefined) add(instruments, part.channel, route)
      return part
    })
  }
  const own = new Map([...strokes.values()].flat().map(stroke => [stroke.id, stroke])), bySource = new Map()
  for (const note of performance.notes) {
    const id = trackId(kind, note.track, note.channel)
    if (!strokes.has(id)) continue
    const stroke = own.get(note.id)
    if (!stroke || stroke.bends.length) silent.add(note.id).add(note.off)
    else if (stroke.velocity !== note.velocity) velocities.set(note.id, stroke.velocity)
    if (!stroke?.bends.length || !sounding({ id })) continue
    const from = at(id, note.port * 16 + note.channel)
    if (!bySource.has(from)) bySource.set(from, { id, note, slides: [] })
    bySource.get(from).slides.push(stroke)
  }
  for (const { id, note, slides } of bySource.values()) lanesOf('Slides', slides, route => {
    add(copies, note.port * 16 + note.channel, route)
    if (sounds[id]) settings.set(route, { sound: sounds[id], track: note.track })
  })
  return { tracks, routes, silent, velocities }
}
const isInstrument = ([status, controller]) => (status & 0xf0) === 0xc0 || (status & 0xf0) === 0xb0 && bankControllers.includes(controller)

// A channel event of the file where a sound is set; nothing where the sound replaces it.
function withSound(bytes, { program, level, pan }) {
  if (program !== undefined && isInstrument(bytes)) return
  const [status, controller, value] = bytes
  if ((status & 0xf0) !== 0xb0) return bytes
  if (level !== undefined && controller === volumeController) return [status, controller, levelled(value, level)]
  if (pan !== undefined && controller === panController) return [status, controller, panned(value, pan)]
  return bytes
}

const settingOf = ([status, controller]) => (status & 0xf0) === 0xc0 ? 'program'
  : (status & 0xf0) !== 0xb0 ? undefined : controller === volumeController ? 'level' : controller === panController ? 'pan' : undefined

// Collect the three controls used for previews while the worker already
// has the ordered performance. Only the last value at a tick is audible.
function rememberSetting(settings, event) {
  const field = settingOf(event.bytes)
  if (!field) return
  const channel = settings[routeOf(event)] ??= {}
  const changes = channel[field] ??= []
  const last = changes.at(-1), value = event.bytes.at(-1)
  if (last?.[0] === event.tick) last[1] = value
  else if (last?.[1] !== value) changes.push([event.tick, value])
}

// Only a local timing edit can move these controls away from their saved
// ticks. In particular, undo can remove a clock that is in the saved song.
const retimedSounds = new WeakMap()
export function fileSounds(song, sheet) {
  const clock = sheet?.clock ?? null
  if (song.channelSettings && (song.sheet?.clock ?? null) === clock) return song.channelSettings
  if (!song.midi) return {}
  const cached = retimedSounds.get(song)
  if (cached?.clock === clock) return cached.settings
  const settings = {}
  for (const event of scoredPerformance(song.midi, sheet).events)
    if (event.kind === 'channel') rememberSetting(settings, event)
  retimedSounds.set(song, { clock, settings })
  return settings
}

function valueAt(changes, tick, initial) {
  if (!changes) return initial
  let low = 0, high = changes.length
  while (low < high) {
    const mid = Math.floor((low + high) / 2)
    if (changes[mid][0] <= tick) low = mid + 1
    else high = mid
  }
  return low ? changes[low - 1][1] : initial
}

// How a track of the file sounds at a tick, and how a part does.
function fileSoundAt(settings, { port = 0, channel }, tick) {
  const changes = settings[port * 16 + channel]
  return { program: valueAt(changes?.program, tick, 0),
    level: valueAt(changes?.level, tick, neutralSound.level), pan: valueAt(changes?.pan, tick, neutralSound.pan) }
}
export function trackSoundAt(settings, route, tick, { program, level = neutralSound.level, pan = neutralSound.pan } = {}) {
  const file = fileSoundAt(settings, route, tick)
  return { program: program ?? file.program, level: levelled(file.level, level), pan: panned(file.pan, pan) }
}
export function partSoundAt(settings, part, tick) {
  const file = fileSoundAt(settings, part, tick)
  // With a sound of its own a part leaves the channel, and what the file sets there.
  return hasSound(part) ? { program: file.program, ...neutralSound, ...soundOf(part) } : file
}

// The song lasts until its last note or marker, and until the tick `lasts` where
// the player needs it longer.
export async function performanceMidi(doc, source, parts, audibleTracks, sounds = {}, lasts = 0) {
  if (audibleTracks === undefined && parts.some(part => part.solo)) audibleTracks = parts.filter(part => part.solo && !part.muted).map(part => part.id)
  if (audibleTracks !== undefined && (!Array.isArray(audibleTracks) || audibleTracks.some(id => typeof id !== 'string'))) {
    throw new Error('Expected a list of audible track IDs')
  }
  // Existing GP projects store score track names separately from their generated backing.mid.
  const fallbackTrackNames = doc.kind === 'gp' ? doc.trackNames : undefined
  const performance = scoredPerformance(source, doc.sheet)
  lasts = Math.max(lasts, doc.sheet?.endTick ?? 0)
  const plan = channelPlan(doc.kind, performance, parts, sounds), { left, copies, instruments, settings, partRoutes } = plan
  const strokes = joinedStrokes(doc, performance, parts)
  const resets = [...new Set(performance.events.filter(endsExclusive).map(({ tick }) => tick))]
  const partTrack = part => partEvents(part, partRoutes.get(part.id), resets)
  if (audibleTracks === undefined && !settings.size && !partRoutes.size && !lasts && !doc.sheet?.clock && !strokes.size) {
    return exportMidiSource(source, { fallbackTrackNames, additionalTracks: parts.filter(part => !part.muted).map(partTrack) })
  }
  const audible = audibleTracks && new Set(audibleTracks)
  const sounding = ({ id, muted }) => audible ? audible.has(id) : !muted
  const slides = planSlides({ kind: doc.kind, strokes, performance, parts, sounds, resets, sounding }, plan)
  // SMF1 permits key releases on a different track from their attacks.
  const noteTracks = new Map()
  for (const note of performance.notes) {
    const track = trackId(doc.kind, note.track, note.channel)
    noteTracks.set(note.id, track).set(note.off, track)
  }
  // Every source track has at least its end marker.
  const tracks = [], ports = []
  const put = (track, port, event) => {
    // Ports are written here, where the events that use them change port.
    if (port !== (ports[track] ?? 0)) {
      tracks[track].push(portChange(event.tick, port))
      ports[track] = port
    }
    tracks[track].push(event)
  }
  const setAtStart = new Set(), current = new Map(Array.from(settings, ([route, { sound }]) => [route, { ...sound }]))
  for (const event of performance.events) {
    tracks[event.track] ??= []
    if (event.kind === 'meta') {
      if (event.type !== portPrefix) tracks[event.track].push(event)
      continue
    }
    if (event.kind !== 'channel') {
      put(event.track, event.port, event)
      if (endsExclusive(event)) for (const [route, sound] of current) {
        for (const again of soundEvents(event.tick, route, sound)) put(event.track, portOf(route), again)
      }
      continue
    }
    const [status, controller] = event.bytes, type = status & 0xf0, route = routeOf(event)
    const track = noteTracks.get(event.id) ?? trackId(doc.kind, event.track, status & 15)
    const isKey = type === 0x80 || type === 0x90
    if (isKey && (audible && !audible.has(track) || slides.silent.has(event.id))) continue
    const played = slides.velocities.has(event.id) ? [...event.bytes.slice(0, 2), slides.velocities.get(event.id)] : event.bytes
    const routes = isKey ? [left.get(at(track, route)) ?? route]
      : [route, ...copies.get(route) ?? [], ...isInstrument(event.bytes) ? instruments.get(route) ?? [] : []]
    for (const to of routes) {
      if (slides.routes.has(to) && setsBend(event.bytes)) continue
      const own = settings.get(to), bytes = own ? withSound(played, own.sound) : played
      if (!bytes) continue
      const field = own && settingOf(bytes)
      if (field && own.sound[field] !== undefined) current.get(to)[field] = bytes.at(-1)
      if (event.tick === 0 && type === 0xb0) setAtStart.add(at(controller, to))
      put(event.track, portOf(to), to === route && bytes === event.bytes ? event : { ...event, bytes: [type | to % 16, ...bytes.slice(1)] })
    }
  }
  // A sound holds from the start. The volume and pan a file sets there itself
  // are already changed by it.
  for (const [route, { sound: { program, level, pan }, track }] of settings) {
    const port = portOf(route), start = soundEvents(0, route, { program,
      level: setAtStart.has(at(volumeController, route)) ? undefined : level, pan: setAtStart.has(at(panController, route)) ? undefined : pan })
    const first = tracks[track].findIndex(event => event.kind !== 'meta' || event.tick > 0 || [0x2f, portPrefix].includes(event.type))
    tracks[track].splice(first, 0, ...port ? [portChange(0, port), ...start, portChange(0, 0)] : start)
  }
  // Muting changes what sounds, not where the arrangement or its loop ends.
  // Source tracks already carry their own EOT; retain added parts' silent tail
  // on one track when the longest part is omitted from an audition.
  let horizon = Math.max(performance.ticks, lasts)
  for (const part of parts) {
    for (const note of part.notes) horizon = Math.max(horizon, note.tick + note.duration)
    if (sounding(part)) tracks.push(partTrack(!strokes.has(part.id) ? part
      : { ...part, notes: strokes.get(part.id).filter(({ bends }) => !bends.length) }))
  }
  tracks.push(...slides.tracks)
  if (horizon > performance.ticks) tracks[0][tracks[0].length - 1] = endTrack(horizon)
  return encodeMidiFile({ division: performance.timing.ppq, tracks, fallbackTrackNames })
}
