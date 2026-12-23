// Existing phrase and imported SMF documents keep their native serialization and
// revision-protected writer. Only open a regular JSON entry under the music root.
// In particular, loading a library row never follows arrangement asset paths.
import { basename, join } from 'node:path'
import { createHash, randomUUID } from 'node:crypto'
import { readdir } from 'node:fs/promises'
import { saveProject, projectMidi } from './sequencer-files.mjs'
import { validateProject } from './sequencer-project.mjs'
import { validateSound } from './project-sound.mjs'
import { editMidiSourceMeters, editMidiSourceTempos, midiSourceFromEvents, midiSourceInfo } from './midi-source.mjs'
import { applySourceEdits, describePerformance, neutralSound, normalizeParts, normalizeSounds, performanceMidi, validatePartRoutes } from './studio-performance.mjs'

const nativeId = name => 'native-' + Buffer.from(name).toString('base64url')
function nativeName(id) {
  const name = Buffer.from(id.slice(7), 'base64url').toString('utf8')
  if (!name || nativeId(name) !== id || name.startsWith('.') || name !== basename(name) || !name.endsWith('.json')) throw new Error('Invalid native music project ID')
  return name
}
export async function nativeEntries(root) {
  return (await readdir(root, { withFileTypes: true }))
    .filter(file => file.isFile() && !file.name.startsWith('.') && file.name.endsWith('.json'))
    .map(file => ({ id: nativeId(file.name), title: file.name, kind: 'native' }))
}
// Escape only the reserved backing-track family. Removing one escape on save
// makes the conversion reversible even for literal IDs such as "part:keys".
const backingTrackId = /^(?:part:)*track-/u
const partId = id => backingTrackId.test(id) ? 'part:' + id : id
const trackId = id => id.startsWith('part:') && backingTrackId.test(id) ? id.slice('part:'.length) : id
function draftParts(project) {
  return project.tracks.map(({ id, name, channel, program, level, pan, muted, solo, notes }) => ({
    id: partId(id), name, channel, program, level, pan, muted, solo,
    notes: notes.map(({ id, pitch, start, duration, velocity }) => ({ id, pitch, tick: start, duration, velocity })),
  }))
}

function phraseWithParts(project, parts) {
  const tracks = parts.map(part => {
    const base = project.tracks.find(track => partId(track.id) === part.id)
    // A sound that is not set is none, not the stored one: undo takes a setting back.
    return { ...base, id: base?.id ?? trackId(part.id), name: part.name, channel: part.channel,
      program: part.program ?? 0, level: part.level ?? neutralSound.level, pan: part.pan ?? neutralSound.pan,
      solo: part.solo ?? base?.solo ?? false, muted: part.muted ?? base?.muted ?? false,
      notes: part.notes.map(({ id, pitch, tick, duration, velocity }) => ({ id: id ?? randomUUID(), pitch, start: tick, duration, velocity })) }
  })
  let length = project.length
  for (const track of tracks) for (const note of track.notes) length = Math.max(length, note.start + note.duration)
  return validateProject({ ...project, length, tracks })
}
// The clock a phrase plays on. Its parts hold the instruments and the notes.
function phraseClock({ ppq, tempo, meter: [numerator, denominator], length }) {
  const silence = midiSourceFromEvents([{ tick: length, kind: 'meta', type: 0x2f, data: [] }], { ppq })
  const timed = editMidiSourceTempos(silence, [{ kind: 'insert', tick: 0, value: tempo }])
  return editMidiSourceMeters(timed, [{ kind: 'insert', tick: 0, value: { numerator, denominator } }])
}
// A MIDI document can keep a whole SoundFont and a score that Studio does not play.
function playedMidi({ sound: _sound, notation: _notation, ...source }) { return source }
function boundedKind(doc) {
  if (doc.kind === undefined) { validateProject(doc); return 'phrase' }
  if (doc.kind === 'midi-source') {
    const info = midiSourceInfo(doc)
    if (info.timing.kind !== 'ppq' || info.patterns > 1) throw new Error('Open this timing format in the native MIDI editor')
    if (doc.sound !== undefined) validateSound(doc.sound)
    return 'midi'
  }
  throw new Error('Open this document in the native arrangement or MIDI2 editor')
}

export async function nativeCommand(root, request, { readOwned, fork, markSaveEffect }) {
  const name = nativeName(request.id), path = join(root, name)
  let bytes = await readOwned(path)
  const digest = value => createHash('sha256').update(value).digest('hex')
  let revision = digest(bytes)
  if (request.op === 'revision') return { revision }
  if (request.op === 'save-as' && request.revision !== undefined && request.revision !== revision) {
    // Native saveProject retains the precise previous inode. A save-as starts
    // from the revision the editor opened, including its sound binding.
    const entries = await readdir(root, { withFileTypes: true })
    for (const entry of entries.reverse()) {
      if (!entry.isDirectory() || !entry.name.startsWith('.' + name + '.save-')) continue
      let previous
      try { previous = await readOwned(join(root, entry.name, 'previous.json')) }
      catch (error) { if (error.code === 'ENOENT') continue; throw error }
      if (digest(previous) === request.revision) { bytes = previous; revision = request.revision; break }
    }
  }
  if ((request.op === 'save' || request.revision !== undefined) && request.revision !== revision) {
    throw Object.assign(new Error('Native project changed in another editor. Reopen it to apply edits.'), { studioCode: 'conflict' })
  }
  const doc = JSON.parse(bytes), kind = boundedKind(doc)
  if (kind === 'phrase' && request.edits?.length) throw new Error('Edit the phrase tracks directly')
  const parts = request.parts === undefined ? kind === 'phrase' ? draftParts(doc) : [] : normalizeParts(request.parts)
  // Opening a native phrase can include a large embedded SF2. boundedKind
  // already validated its document; rebuild tracks only for an actual edit.
  const edited = kind === 'midi'
    ? applySourceEdits(kind, doc, request.edits ?? [])
    : request.parts === undefined ? doc : phraseWithParts(doc, parts)
  const title = kind === 'phrase' ? edited.title : edited.name
  const source = kind === 'midi' ? { name: basename(doc.name), data: doc.original } : null
  const sounds = normalizeSounds(request.sounds ?? {})
  if (kind === 'phrase' && Object.keys(sounds).length) throw new Error('Set the sound of a phrase track on its part')
  const backing = kind === 'midi' ? describePerformance({ kind }, edited, sounds) : null
  if (backing) validatePartRoutes(parts, backing.tracks)
  if (request.op === 'export') {
    if (request.format === 'original' && source) return source
    if (request.format !== 'midi') throw new Error('Choose MIDI export')
    let data
    if (kind === 'midi') data = Buffer.from(await performanceMidi({ kind }, edited, parts, request.audibleTracks, sounds))
    else {
      const audible = request.audibleTracks && new Set(request.audibleTracks)
      const playback = audible ? { ...edited, tracks: edited.tracks.map(track => ({
        ...track, solo: false, muted: !audible.has(partId(track.id)),
      })) } : edited
      data = Buffer.from(projectMidi(playback))
    }
    const ext = data.subarray(0, 4).toString('latin1') === 'RIFF' ? '.rmi' : '.mid'
    return { name: title.replace(/[\\/]/gu, '-') + ext, data: data.toString('base64') }
  }
  if (request.op === 'save-as') {
    if (kind === 'midi') return fork(playedMidi(edited), parts, sounds)
    if (typeof request.title !== 'string' || !request.title.trim()) throw new Error('Name the new project')
    const filename = 'phrase-' + randomUUID() + '.json'
    await saveProject(join(root, filename), { ...edited, title: request.title.trim() }, null, markSaveEffect)
    return nativeCommand(root, { id: nativeId(filename), op: 'open' }, { readOwned, fork })
  }
  if (request.op === 'save' && kind === 'midi' && (parts.length || Object.keys(sounds).length)) {
    throw new Error('Save as a Studio project to retain added MIDI parts and track sounds')
  }
  let nextRevision = revision
  if (request.op === 'save') {
    try { nextRevision = await saveProject(path, edited, revision, markSaveEffect) }
    catch (error) {
      if (error.projectConflict) throw Object.assign(new Error('Native project changed in another editor'), { studioCode: 'conflict' })
      throw error
    }
  }
  const projection = backing ?? {
    ppq: edited.ppq, ticks: edited.length, tempos: [{ tick: 0, bpm: edited.tempo }],
    meters: [{ tick: 0, numerator: edited.meter[0], denominator: edited.meter[1] }], bars: [], tracks: [],
  }
  return { id: request.id, kind, title, revision: nextRevision, source,
    midi: kind === 'midi' ? playedMidi(edited) : phraseClock(edited),
    parts: kind === 'phrase' ? draftParts(edited) : parts, ...projection }
}
