// The Lane worker shares the installed editor's storage and CAS writer.
// Its compact projection is also the boundary for musical source bytes.
import { randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { createInterface } from 'node:readline'
import { savedArrangementRevision, studioCommand } from './studio-command.mjs'
import { neutralSound, newPartSound, trackSounds } from './studio-performance.mjs'
import { staffFor, stringsFor } from './studio-sheet.mjs'
import { musicTime } from './studio-tui-layout.mjs'
import { clearing } from './studio-web/bar-clip.mjs'
import { instrumentName } from './studio-web/instruments.mjs'
import { editOverlaps } from './studio-web/note-edits.mjs'

const [root, projection] = process.argv.slice(2)
const run = request => studioCommand(root, request)
const { rows_per_page: pageSize, notes_per_page: notePageSize, name_characters: nameLength,
  max_reply_bytes: limit } = JSON.parse(projection)
const drumChannel = 9
function display(value) {
  const characters = Array.from(value.toWellFormed())
  return characters.length > nameLength ? characters.slice(0, nameLength).join('') + '…' : characters.join('')
}
// A projection can be sent directly, split into bounded lines when it
// does not fit, or scanned once for every selectable row before a write.
const rows = Symbol('projected rows')
const fitsLine = line => Buffer.byteLength(line) + 1 <= limit
function page(items, offset, describe, size = pageSize) {
  const values = items.slice(offset, offset + size).map(describe)
  const next = offset + values.length
  return { total: items.length, offset, next_offset: next < items.length ? next : null, items: values,
    *[rows]() {
      yield* values
      for (let i = next; i < items.length; i++) yield describe(items[i])
    } }
}
// The last of the events, which are in tick order, at or before a tick. A scan
// before a write asks this for every change while other writers wait.
function inForce(events, tick, field = 'tick') {
  let left = 0, right = events.length
  while (left < right) {
    const mid = Math.floor((left + right) / 2)
    if (events[mid][field] <= tick) left = mid + 1
    else right = mid
  }
  return events[left - 1]
}
function timingAt(doc, tick) {
  const { bpm } = inForce(doc.tempos, tick)
  const { numerator, denominator } = inForce(doc.meters, tick)
  return { tempo_bpm: bpm, meter: { numerator, denominator } }
}
const fileSound = track => ({ ...neutralSound, program: track.program ?? 0 })
// What a track plays with: the musician's settings over those of the file. Drums
// added to a song with drums name no instrument until they have their own kit.
function soundOf(doc, track) {
  const part = doc.parts.includes(track), percussion = track.channel === drumChannel, file = fileSound(track)
  const { program, level, pan } = part ? { ...neutralSound, ...track } : { ...file, ...track.sound }
  return { percussion, ...(program === undefined ? {} : { program, instrument: instrumentName(program, percussion) }),
    ...(part || program === file.program ? {} : { file_program: file.program }), level, pan }
}
function project(doc, offset = 0) {
  if (doc.kind === 'audio') {
    const { sampleRate, channels, frames, edit } = doc.audio
    return { id: doc.id, title: display(doc.title), kind: doc.kind, revision: doc.revision,
      audio: { sampleRate, channels, frames, edit } }
  }
  const tracks = [...doc.parts, ...doc.tracks]
  const targets = page(tracks, offset, track => ({ id: track.id, name: display(track.name), editable: editable(doc, track),
    channel: track.channel, ...soundOf(doc, track), note_count: track.notes.length }))
  return { id: doc.id, title: display(doc.title), kind: doc.kind, revision: doc.revision,
    ppq: doc.ppq, ...timingAt(doc, 0), note_count: tracks.reduce((count, track) => count + track.notes.length, 0), tracks: targets }
}
function trackOf(doc, id) {
  const track = doc.parts.find(part => part.id === id) ?? doc.tracks.find(track => track.id === id)
  if (!track) throw new Error('Choose a track ID from inspect')
  return track
}
const editable = (doc, track) => doc.parts.includes(track) || ['midi', 'dawproject'].includes(doc.kind)
function editableTrackOf(doc, id) {
  const track = trackOf(doc, id)
  if (!editable(doc, track)) throw new Error('Choose an editable track ID from inspect')
  return track
}
function timingIn(doc, start, end, offset = 0) {
  const changes = new Set([start])
  for (const events of [doc.tempos, doc.meters]) {
    for (const { tick } of events) if (start < tick && tick < end) changes.add(tick)
  }
  const sections = doc.sheet?.sections.filter(row => row.startTick < end && row.endTick > start) ?? []
  for (const { startTick, endTick } of sections) {
    if (startTick > start) changes.add(startTick)
    if (endTick < end) changes.add(endTick)
  }
  // Only saved choices belong to the project. An empty span after a
  // named section must stop the preceding harmony from carrying on.
  function sectionAt(tick) {
    const row = inForce(sections, tick, 'startTick')
    if (!row || row.endTick <= tick) return null
    const { tonic, scale, chord, label } = row
    return { tonic, scale, chord, ...(label && { label: display(label) }) }
  }
  return page([...changes].sort((a, b) => a - b), offset, tick => ({
    tick, ...timingAt(doc, tick), meter_start_tick: inForce(doc.meters, tick).tick,
    ...(sections.length && { section: sectionAt(tick) }),
  }))
}
function rangeTiming(doc, action) {
  const { start_tick: start, end_tick: end } = action
  // Repeated score bars have separate absolute spans and the same score number.
  const bars = page(doc.bars.filter(bar => bar.tick < end && bar.end > start), action.bars_offset ?? 0, bar => ({
    number: bar.index + 1, start_tick: bar.tick, end_tick: bar.end,
  }))
  return { ...timingAt(doc, start), timing: timingIn(doc, start, end, action.timing_offset), bars }
}
function readNotes(doc, action) {
  const track = trackOf(doc, action.part_id), { at } = musicTime(doc)
  const { start_tick: start = 0, end_tick: end = Infinity } = action
  const selected = track.notes.filter(note => note.tick < end && (note.tick >= start || note.tick + note.duration > start))
  const ordered = selected.toSorted((a, b) => a.tick - b.tick || a.pitch - b.pitch)
  // The bar and beat are for the musician's words, "the last beat of bar 5".
  const strings = stringsFor(doc.sheet, track), instrument = staffFor(doc.sheet, track)?.instrument
  const notes = page(ordered, action.offset ?? 0, ({ id, tick, duration, pitch, velocity, channel }) => {
    const { bar, beat } = at(tick)
    const string = strings.get(id)
    return { bar, beat: Number(beat.toFixed(3)), tick, duration, pitch, velocity, channel: channel ?? track.channel,
      ...(string && { fingering: { string, capo: instrument.capo, fret: pitch - instrument.tuning[string - 1] - instrument.capo } }) }
  }, notePageSize)
  return { id: doc.id, revision: doc.revision, part_id: track.id, ppq: doc.ppq,
    ...(action.kind === 'arrangement_source' ? rangeTiming(doc, action) : { timing: timingIn(doc, start, end, action.timing_offset) }), notes }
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
function instrumentOf({ name, program, percussion = false }) {
  if (percussion === (program !== undefined)) throw new Error('Choose a MIDI program for a melodic part or percussion:true for drums')
  return { name, program, percussion }
}
function phraseDraft(doc, action) {
  const notes = action.kind === 'add_note' ? [noteFields(action)] : action.notes.map(noteFields)
  const save = { op: 'save', id: doc.id, revision: action.revision }
  if (action.new_part) {
    if (doc.kind === 'midi' && doc.id.startsWith('native-')) {
      throw new Error('Save as a Studio project to add a MIDI part to this native MIDI file')
    }
    const { name, program, percussion } = instrumentOf(action.new_part)
    const part = { id: action.draft_part_id ?? randomUUID(), name, ...newPartSound(doc, percussion, program), notes }
    save.parts = [...doc.parts, part]
    return { save, partId: part.id, count: notes.length }
  }
  return { save: { ...save, ...notesIn(doc, action.part_id, { added: notes }) }, partId: action.part_id, count: notes.length }
}
// A phrase for the bars of a track, in the place of what they hold: the save
// that the editor makes when the musician puts it there.
function replacementDraft(doc, { revision, replaces, new_part, notes }) {
  const track = editableTrackOf(doc, replaces.part_id), { channel } = track, { percussion } = instrumentOf(new_part)
  if (percussion !== (channel === drumChannel)) {
    throw new Error(percussion ? 'The bars to replace are not drums. Submit a MIDI program' : 'The bars to replace are drums. Submit percussion:true')
  }
  const cleared = clearing(track, replaces.start_tick, replaces.end_tick)
  const removed = cleared.filter(([, left]) => !left).map(([note]) => note)
  const changed = new Map(cleared.filter(([note, left]) => note && left).map(([note, left]) => [note, noteFields(left)]))
  const after = cleared.filter(([note]) => !note).map(([, left]) => left)
  return { save: { op: 'save', id: doc.id, revision, ...notesIn(doc, track.id, { added: [...after, ...notes].map(noteFields), changed, removed }) }, channel }
}
// The fields of a save that add, change and remove notes of one track. `changed`
// holds each note with the one it becomes.
function notesIn(doc, id, { added, changed = new Map(), removed = [] }) {
  const track = editableTrackOf(doc, id), gone = new Set(removed)
  const portAt = tick => track.ports?.findLast(port => port.tick <= tick)?.port ?? 0
  const clash = editOverlaps(doc, track, [...removed.map(note => [note, undefined]),
    ...Array.from(changed, ([before, note]) => [before, { ...before, ...note }]),
    ...added.map(note => [undefined, { ...note, channel: track.channel, port: portAt(note.tick) }])])
  if (clash) {
    const { note, other } = clash, { name } = [...doc.parts, ...doc.tracks].find(({ notes }) => notes.includes(other)) ?? track
    throw new Error(`Pitch ${note.pitch} at tick ${note.tick} would sound at once with the one at tick ${other.tick} of ${display(name)}, `
      + 'on one MIDI channel. Shorten or move one')
  }
  if (doc.parts.includes(track)) {
    const notes = [...track.notes.filter(note => !gone.has(note)).map(note => ({ ...note, ...changed.get(note) })), ...added]
    return { parts: doc.parts.map(part => part === track ? { ...part, notes } : part) }
  }
  return { edits: [...removed.map(({ id }) => ({ kind: 'remove', id })),
    ...Array.from(changed, ([{ id }, note]) => ({ kind: 'change', id, ...note })),
    ...added.map(note => ({ kind: 'insert', id: 'new:' + randomUUID(), track: track.index, channel: track.channel, ...note }))] }
}
// Makes a range of a track hold exactly the given notes. A note given back at
// its start and key stays the same note, also with another length or velocity.
function rangeDraft(doc, { part_id: id, start_tick: start, end_tick: end, notes, remove_count: expected }) {
  if (end <= start) throw new Error('Choose a nonempty tick range')
  if (notes.some(note => note.tick < start || note.tick >= end)) throw new Error('Give only notes that start in the range')
  const present = Map.groupBy(editableTrackOf(doc, id).notes.filter(note => note.tick >= start && note.tick < end), note => note.tick + ' ' + note.pitch)
  const added = [], changed = new Map()
  for (const note of notes.map(noteFields)) {
    const before = present.get(note.tick + ' ' + note.pitch)?.shift()
    if (!before) added.push(note)
    else if (before.duration !== note.duration || before.velocity !== note.velocity) changed.set(before, note)
  }
  const removed = [...present.values()].flat()
  // Notes that were not read, on another page of the range, are not given back.
  if (removed.length !== expected) {
    throw new Error(`remove_count is ${expected}, but ${removed.length} of the notes that start in the range are not given back at their tick and pitch. `
      + (removed.length > expected ? `Give back the ones that stay, or set remove_count to ${removed.length} to take them away`
        : `Leave out the ones to take away, or set remove_count to ${removed.length}`))
  }
  return { save: notesIn(doc, id, { added, changed, removed }), changes: added.length + changed.size + removed.length > 0,
    receipt: { part_id: id, added: added.length, changed: changed.size, removed: removed.length } }
}
function trackDraft(doc, { part_id: id, name, program, level, pan }) {
  const track = trackOf(doc, id)
  const given = Object.fromEntries(Object.entries({ name, program, level, pan }).filter(([, value]) => value !== undefined))
  if (doc.parts.includes(track)) {
    const present = { ...neutralSound, ...track }
    return { save: { parts: doc.parts.map(part => part === track ? { ...track, ...given } : part) },
      changes: Object.keys(given).some(field => given[field] !== present[field]), receipt: { part_id: id } }
  }
  if (name !== undefined) throw new Error('A track of the imported file keeps its name')
  const file = fileSound(track), present = { ...file, ...track.sound }, own = { ...track.sound }
  const changed = Object.entries(given).filter(([field, value]) => value !== present[field])
  // Set back to what the file says, a setting is gone, and the file plays all it has.
  for (const [field, value] of changed) {
    if (value === file[field]) delete own[field]
    else own[field] = value
  }
  return { save: { sounds: { ...trackSounds(doc.tracks), [id]: own } }, changes: changed.length > 0, receipt: { part_id: id } }
}
function removalDraft(doc, { part_id: id }) {
  const part = trackOf(doc, id)
  if (!doc.parts.includes(part)) throw new Error('Only an added part can be removed. Empty a track of the imported file with music_edit_notes')
  return { save: { parts: doc.parts.filter(other => other !== part) }, changes: true, receipt: { part_id: id, removed: part.notes.length } }
}
const drafts = { edit_notes: rangeDraft, edit_track: trackDraft, remove_part: removalDraft }
// Only the writer can prove that a save was rejected before publication.
// Once it returns, even local rendering of the receipt can fail.
function uncertainSave() {
  return { status: 'outcome_unknown',
    result: { code: 'unavailable', message: 'Read the project before retrying this save.' } }
}

async function publish(request, describe) {
  let saved
  try {
    saved = await run(request)
  } catch (error) {
    // A companion can throw any JS value. Read only the writer's own
    // data property, never an inherited or throwing accessor.
    try {
      if (Object.getOwnPropertyDescriptor(error, 'studioSaveDisposition')?.value !== 'rejected') {
        return uncertainSave()
      }
    } catch {
      return uncertainSave()
    }
    throw error
  }
  try {
    return { status: 'confirmed', result: describe(saved) }
  } catch {
    return uncertainSave()
  }
}

async function dispatch(action) {
  try {
    if (action.kind === 'count' || action.kind === 'list') {
      const { projects } = await run({ op: 'list' })
      if (action.kind === 'count') return { status: 'confirmed', result: { total: projects.length } }
      const result = page(projects, action.offset ?? 0, ({ id, title, kind }) => ({ id, title: display(title), kind }))
      return { status: 'confirmed', result }
    }
    if (action.kind === 'create') return await publish({ op: 'new', title: action.title }, project)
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
      return await publish({ op: 'save', id, revision: action.revision, audioEdit }, project)
    }
    if (doc.kind === 'audio') throw new Error('MIDI notes require a MIDI track')
    if (action.kind === 'arrangement_source' && doc.id.startsWith('native-')) throw new Error('Save as a Studio project to arrange a native MIDI source')
    if (action.kind === 'arrangement_source' && action.track_index !== undefined) return { status: 'confirmed', result: await audioSource(doc, action) }
    if (action.kind === 'read_notes' || action.kind === 'arrangement_source') return { status: 'confirmed', result: readNotes(doc, action) }
    if (Object.hasOwn(drafts, action.kind)) {
      const { save, changes, receipt } = drafts[action.kind](doc, action)
      if (!changes) return { status: 'confirmed', result: { id, revision: doc.revision, ...receipt } }
      return await publish({ ...save, op: 'save', id, revision: action.revision },
        ({ revision }) => ({ id, revision, ...receipt }))
    }
    if (!['add_note', 'add_phrase', 'validate_phrase', 'apply_phrase'].includes(action.kind)) throw new Error('Unknown Studio action')
    if (action.kind === 'validate_phrase' && action.replaces) {
      const { save, channel } = replacementDraft(doc, action)
      await run({ ...save, op: 'open' })
      return { status: 'confirmed', result: { channel } }
    }
    const { save, partId, count } = phraseDraft(doc, action)
    if (action.kind === 'validate_phrase') {
      const { channel } = (await run({ ...save, op: 'open' })).parts.find(part => part.id === partId)
      return { status: 'confirmed', result: { channel } }
    }
    return await publish(save, action.kind === 'add_note' ? project
      : ({ revision }) => ({ id, revision, part_id: partId, added_notes: count }))
  } catch (error) {
    // A surviving companion can finish a previous attempt between our receipt
    // read and CAS. Resolve that conflict against the permanent successor.
    if (action.kind === 'apply_phrase' && error.studioCode === 'conflict') {
      try {
        const revision = await savedArrangementRevision(root, action.project_id, action.revision, action.draft_part_id)
        // A moved head alone cannot identify which editor committed.
        return revision ? { status: 'confirmed', result: { revision } } : uncertainSave()
      } catch (receiptError) {
        if (receiptError?.studioCode !== 'conflict') return uncertainSave()
      }
    }
    const code = error.studioCode ?? (error.code === 'ENOENT' ? 'missing' : error.code ? 'unavailable' : 'invalid')
    return { status: 'failed_before_effect',
      result: { code, message: error.code ? 'Could not access the Music Studio project' : display(error.message) } }
  }
}
async function send(line) {
  // A single oversized item cannot fit the public reply either. The
  // worker treats a lost write answer as uncertain and closes this stream.
  if (!fitsLine(line)) throw new Error('Studio row exceeds the Lane frame')
  if (!process.stdout.write(line + '\n')) await once(process.stdout, 'drain')
}

async function respond(answer, scan) {
  if (!scan) {
    const direct = JSON.stringify(answer)
    if (fitsLine(direct)) return send(direct)
  }
  // Internal stream only. Replace each item array with its length, then
  // write that many JSON lines in field order. Never reopen a revision
  // to fetch later pages of a selection.
  const streams = []
  const header = JSON.stringify(answer, (_key, value) => {
    if (typeof value?.[rows] !== 'function') return value
    if (scan) {
      // A preflight has to prove that every selectable item can travel.
      streams.push(value[rows]())
      return { ...value, items: Math.max(0, value.total - value.offset) }
    }
    // A read can deliver its prefix. Stop before the first unsendable
    // row and leave the cursor on that row, never beyond it.
    const at = value.items.findIndex(item => !fitsLine(JSON.stringify(item)))
    if (at === 0) throw new Error('The requested Studio item cannot fit this frame')
    const prefix = at < 0 ? value.items : value.items.slice(0, at)
    streams.push(prefix)
    return { ...value, items: prefix.length, next_offset: at < 0 ? value.next_offset : value.offset + at }
  })
  await send(header)
  for (const stream of streams) {
    for (const item of stream) await send(JSON.stringify(item))
  }
}

for await (const line of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  const action = JSON.parse(line)
  const answer = await dispatch(action)
  try {
    await respond(answer, action.kind === 'arrangement_source' && action.check_windows === true)
  } catch {
    // An interrupted stream cannot be reused for the next request.
    // Do not wait for another request on the open stdin pipe. The
    // worker is waiting for this response before it can close the pipe.
    process.exit(1)
  }
}
