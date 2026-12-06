// The Lane worker shares the installed editor's storage and CAS writer.
// Its compact projection is also the boundary for musical source bytes.
import { randomUUID } from 'node:crypto'
import { createInterface } from 'node:readline'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const [companion, root] = process.argv.slice(2)
const { studioCommand, savedArrangementRevision } = await import(pathToFileURL(join(companion, 'studio-command.mjs')))
const run = request => studioCommand(root, request)
const pageSize = 20
function display(value) {
  const characters = Array.from(value.toWellFormed())
  return characters.length > 192 ? characters.slice(0, 192).join('') + '…' : characters.join('')
}
function page(items, offset, describe) {
  // An action receipt includes the page in both its result and observation.
  // Fit a page below a quarter of the manifest's 256 KiB frame so non-ASCII
  // JSON, metadata and the outer MCP envelope also have room.
  const result = []
  let bytes = 0
  for (const item of items.slice(offset, offset + pageSize)) {
    const value = describe(item)
    const size = Buffer.byteLength(JSON.stringify(value))
    if (size > 60 * 1024) throw new Error('An identifier is too large for a Lane receipt. Open this project in Studio.')
    if (bytes + size > 60 * 1024) break
    result.push(value)
    bytes += size
  }
  const next = offset + result.length
  return { total: items.length, offset, next_offset: next < items.length ? next : null, items: result }
}
function timingAt(doc, tick) {
  const { bpm } = doc.tempos.findLast(event => event.tick <= tick)
  const { numerator, denominator } = doc.meters.findLast(event => event.tick <= tick)
  return { tempo_bpm: bpm, meter: { numerator, denominator } }
}
function project(doc, offset = 0) {
  if (doc.kind === 'audio') {
    const { sampleRate, channels, frames, edit } = doc.audio
    return { id: doc.id, title: display(doc.title), kind: doc.kind, revision: doc.revision,
      audio: { sampleRate, channels, frames, edit } }
  }
  const tracks = [...doc.parts.map(part => ({ ...part, editable: true })),
    ...doc.tracks.map(track => ({ ...track, editable: doc.kind === 'midi' || doc.kind === 'dawproject' }))]
  const targets = page(tracks, offset, track => ({ id: track.id, name: display(track.name), editable: track.editable,
    channel: track.channel, note_count: track.notes.length }))
  return { id: doc.id, title: display(doc.title), kind: doc.kind, revision: doc.revision,
    ppq: doc.ppq, ...timingAt(doc, 0), note_count: tracks.reduce((count, track) => count + track.notes.length, 0), tracks: targets }
}
function rangeTiming(doc, action) {
  const { start_tick: start, end_tick: end } = action
  const changes = new Set([start])
  for (const events of [doc.tempos, doc.meters]) {
    for (const { tick } of events) if (start < tick && tick < end) changes.add(tick)
  }
  const timing = page([...changes].sort((a, b) => a - b), action.timing_offset ?? 0, tick => ({
    tick, ...timingAt(doc, tick), meter_start_tick: doc.meters.findLast(meter => meter.tick <= tick).tick,
  }))
  // Repeated score bars have separate absolute spans and the same score number.
  const bars = page(doc.bars.filter(bar => bar.tick < end && bar.end > start), action.bars_offset ?? 0, bar => ({
    number: bar.index + 1, start_tick: bar.tick, end_tick: bar.end,
  }))
  return { ...timingAt(doc, start), timing, bars }
}
function readNotes(doc, action) {
  const track = doc.parts.find(part => part.id === action.part_id) ?? doc.tracks.find(track => track.id === action.part_id)
  if (!track) throw new Error('Choose a track ID from inspect')
  const selected = action.kind === 'arrangement_source'
    ? track.notes.filter(note => note.tick < action.end_tick && note.tick + note.duration > action.start_tick) : track.notes
  const ordered = selected.toSorted((a, b) => a.tick - b.tick || a.pitch - b.pitch)
  const notes = page(ordered, action.offset ?? 0, ({ tick, duration, pitch, velocity, channel }) => ({
    tick, duration, pitch, velocity, channel: channel ?? track.channel, ...timingAt(doc, tick),
  }))
  return { id: doc.id, revision: doc.revision, part_id: track.id, ppq: doc.ppq,
    ...(action.kind === 'arrangement_source' ? rangeTiming(doc, action) : {}), notes }
}
function noteFields({ tick, duration, pitch, velocity }) {
  return { tick, duration, pitch, velocity }
}
// A Cubase project's tracks, each with the index music_read_events takes.
function cubaseTracks(arrangement, offset) {
  return { complete: arrangement.complete, markers: arrangement.markers.map(m => ({ ...m, name: display(m.name) })),
    tracks: page(arrangement.tracks, offset, track => ({ index: track.index, name: display(track.name), kind: track.kind,
      depth: track.depth, color: track.color, event_count: track.events.length })) }
}
// One track's events in time order, those overlapping [start_tick, end_tick)
// when given. An audio part's own events follow it, each naming the part.
function readEvents(arrangement, action) {
  const track = arrangement.tracks[action.track_index]
  if (!track) throw new Error('Choose a track index from inspect')
  const from = action.start_tick ?? -Infinity, to = action.end_tick ?? Infinity
  const events = track.events.flatMap(event => {
    const { events: inner, ...own } = event
    return [own, ...(inner ?? []).map(e => ({ ...e, part_index: event.index }))]
  }).filter(e => e.start_tick < to && e.end_tick > from)
  const named = e => ({ ...e, ...(e.name === undefined ? {} : { name: display(e.name ?? '') }),
    ...(e.clip === undefined ? {} : { clip: display(e.clip) }), ...(e.file === undefined ? {} : { file: display(e.file) }) })
  return { track: { index: track.index, name: display(track.name), kind: track.kind }, ppq: arrangement.ppq,
    events: page(events, action.offset ?? 0, named) }
}
// What one Cubase track plays over a range, as levels per column. Reading may
// make the summaries its files lack, from the files the project names.
async function readWaveform(id, revision, action) {
  const levels = await run({ op: 'levels', id, revision, track: action.track_index,
    start_tick: action.start_tick, end_tick: action.end_tick, columns: action.columns })
  return { ...levels, track: { ...levels.track, name: display(levels.track.name ?? '') },
    // An unread entry names a file, or a part whose layer could not be read.
    unread: page(levels.unread, action.unread_offset ?? 0,
      ({ file, part, status }) => part === undefined ? { file: display(file), status } : { part: display(part), status }) }
}
// An audio track of a Cubase project as an arrangement source: its events
// over the range, with the timing there. The Keeper reads its sound with
// music_read_waveform.
async function audioSource(doc, action) {
  if (doc.kind !== 'cubase') throw new Error('Audio tracks are sources only in Cubase projects')
  const arrangement = await run({ op: 'arrangement', id: doc.id, revision: doc.revision })
  const track = arrangement.tracks[action.track_index]
  if (track?.kind !== 'Audio') throw new Error('Choose an audio track from inspect')
  const { events } = readEvents(arrangement, { track_index: action.track_index, start_tick: action.start_tick, end_tick: action.end_tick, offset: action.offset })
  return { id: doc.id, revision: doc.revision, track: { index: track.index, name: display(track.name), kind: track.kind },
    ppq: doc.ppq, ...rangeTiming(doc, action), events }
}
function phraseDraft(doc, action) {
  const notes = action.kind === 'add_note' ? [noteFields(action)] : action.notes.map(noteFields)
  const save = { op: 'save', id: doc.id, revision: action.revision }
  if (action.new_part) {
    if (doc.kind === 'midi' && doc.id.startsWith('native-')) {
      throw new Error('Save as a Studio project to add a MIDI part to this native MIDI file')
    }
    const { name, program, percussion = false } = action.new_part
    if (percussion === (program !== undefined)) throw new Error('Choose a MIDI program for a melodic part or percussion:true for drums')
    const used = new Set([...doc.parts, ...doc.tracks].flatMap(track => track.channels ?? [track.channel]))
    const channel = percussion ? 9 : Array.from({ length: 16 }, (_, i) => i).find(i => i !== 9 && !used.has(i))
    if (channel === undefined) throw new Error('All melodic MIDI channels are in use')
    const part = { id: action.draft_part_id ?? randomUUID(), name, program, channel, notes }
    save.parts = [...doc.parts, part]
    return { save, partId: part.id, count: notes.length }
  }
  const part = doc.parts.find(part => part.id === action.part_id)
  if (part) {
    save.parts = doc.parts.map(p => p === part ? { ...p, notes: [...p.notes, ...notes] } : p)
  } else {
    const track = doc.tracks.find(track => track.id === action.part_id)
    if (!track || !['midi', 'dawproject'].includes(doc.kind)) throw new Error('Choose an editable track ID from inspect')
    save.edits = notes.map(note => ({ kind: 'insert', track: track.index, channel: track.channel, ...note }))
  }
  return { save, partId: action.part_id, count: notes.length }
}
async function dispatch(action) {
  let writing = false
  try {
    if (action.kind === 'count' || action.kind === 'list') {
      const { projects } = await run({ op: 'list' })
      if (action.kind === 'count') return { status: 'confirmed', result: { total: projects.length } }
      const result = page(projects, action.offset ?? 0, ({ id, title, kind }) => ({ id, title: display(title), kind }))
      return { status: 'confirmed', result }
    }
    if (action.kind === 'create') {
      writing = true
      const doc = await run({ op: 'new', title: action.title })
      return { status: 'confirmed', result: project(doc) }
    }
    const id = action.project_id
    if (action.kind === 'apply_phrase') {
      const receipt = await savedArrangementRevision(root, id, action.revision, action.draft_part_id)
      if (receipt) return { status: 'confirmed', result: { revision: receipt } }
    }
    const doc = await run({ op: 'open', id, revision: action.revision })
    if (action.kind === 'inspect') {
      const result = project(doc, action.offset ?? 0)
      if (doc.kind === 'cubase') result.cubase = cubaseTracks(await run({ op: 'arrangement', id, revision: doc.revision }), action.track_offset ?? 0)
      return { status: 'confirmed', result }
    }
    if (action.kind === 'read_events') {
      if (doc.kind !== 'cubase') throw new Error('Arrangement events are kept for Cubase projects')
      return { status: 'confirmed', result: readEvents(await run({ op: 'arrangement', id, revision: doc.revision }), action) }
    }
    if (action.kind === 'read_waveform') {
      if (doc.kind !== 'cubase') throw new Error('Waveforms are read from Cubase projects')
      return { status: 'confirmed', result: await readWaveform(id, doc.revision, action) }
    }
    if (action.kind === 'edit_audio') {
      if (doc.kind !== 'audio') throw new Error('Choose an audio project')
      const audioEdit = { startFrame: action.start_frame, endFrame: action.end_frame,
        gainDb: action.gain_db, fadeInFrames: action.fade_in_frames, fadeOutFrames: action.fade_out_frames }
      await run({ op: 'open', id, revision: action.revision, audioEdit })
      writing = true
      return { status: 'confirmed', result: project(await run({ op: 'save', id, revision: action.revision, audioEdit })) }
    }
    if (doc.kind === 'audio') throw new Error('MIDI notes require a MIDI track')
    if (action.kind === 'arrangement_source' && doc.id.startsWith('native-')) throw new Error('Save as a Studio project to arrange a native MIDI source')
    if (action.kind === 'arrangement_source' && action.track_index !== undefined) return { status: 'confirmed', result: await audioSource(doc, action) }
    if (action.kind === 'read_notes' || action.kind === 'arrangement_source') return { status: 'confirmed', result: readNotes(doc, action) }
    if (!['add_note', 'add_phrase', 'validate_phrase', 'apply_phrase'].includes(action.kind)) throw new Error('Unknown Studio action')
    const { save, partId, count } = phraseDraft(doc, action)
    // Draft validation exercises the same overlap/routing and native document
    // rules before entering the writer. A competing publish still loses CAS.
    const validated = await run({ ...save, op: 'open' })
    if (action.kind === 'validate_phrase') {
      const { channel } = validated.parts.find(part => part.id === partId)
      return { status: 'confirmed', result: { channel } }
    }
    writing = true
    const saved = await run(save)
    const result = action.kind === 'add_note' ? project(saved)
      : { id, revision: saved.revision, part_id: partId, added_notes: count }
    return { status: 'confirmed', result }
  } catch (error) {
    // A surviving companion can finish a previous attempt between our receipt
    // read and CAS. Resolve that conflict against the permanent successor.
    if (action.kind === 'apply_phrase' && error.studioCode === 'conflict') {
      try {
        const revision = await savedArrangementRevision(root, action.project_id, action.revision, action.draft_part_id)
        if (revision) return { status: 'confirmed', result: { revision } }
      } catch (receiptError) {
        if (receiptError.studioCode !== 'conflict') {
          return { status: 'outcome_unknown', result: { code: 'unavailable', message: 'Arrangement save receipt unavailable' } }
        }
      }
    }
    const code = error.studioCode ?? (error.code === 'ENOENT' ? 'missing' : error.code ? 'unavailable' : 'invalid')
    // A filesystem or process failure can occur after publication. Do not
    // replay that write or report it as a pre-effect refusal.
    const status = writing && !['conflict', 'invalid'].includes(error.studioCode) ? 'outcome_unknown' : 'failed_before_effect'
    return { status, result: { code, message: error.code ? 'Could not access the Music Studio project' : display(error.message) } }
  }
}
for await (const line of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  process.stdout.write(JSON.stringify(await dispatch(JSON.parse(line))) + '\n')
}
