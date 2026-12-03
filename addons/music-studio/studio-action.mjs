// This private stdio bridge shares the installed editor's storage and CAS
// writer. Its compact projection is also the boundary for musical source bytes.
import { createInterface } from 'node:readline'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const [companion, root] = process.argv.slice(2)
const { studioCommand } = await import(pathToFileURL(join(companion, 'studio-command.mjs')))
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
    ppq: doc.ppq, note_count: tracks.reduce((count, track) => count + track.notes.length, 0), tracks: targets }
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
    const doc = await run({ op: 'open', id, revision: action.revision })
    if (action.kind === 'inspect') return { status: 'confirmed', result: project(doc, action.offset ?? 0) }
    if (action.kind === 'edit_audio') {
      if (doc.kind !== 'audio') throw new Error('Choose an audio project')
      const audioEdit = { startFrame: action.start_frame, endFrame: action.end_frame,
        gainDb: action.gain_db, fadeInFrames: action.fade_in_frames, fadeOutFrames: action.fade_out_frames }
      await run({ op: 'open', id, revision: action.revision, audioEdit })
      writing = true
      return { status: 'confirmed', result: project(await run({ op: 'save', id, revision: action.revision, audioEdit })) }
    }
    if (doc.kind === 'audio') throw new Error('MIDI notes require a MIDI track')
    if (action.kind !== 'add_note') throw new Error('Unknown Studio action')
    const part = doc.parts.find(p => p.id === action.part_id)
    const note = { tick: action.tick, duration: action.duration, pitch: action.pitch, velocity: action.velocity }
    const save = { op: 'save', id, revision: action.revision }
    if (part) {
      save.parts = doc.parts.map(p => p === part ? { ...p, notes: [...p.notes, note] } : p)
    } else {
      const track = doc.tracks.find(t => t.id === action.part_id)
      if (!track || !['midi', 'dawproject'].includes(doc.kind)) throw new Error('Choose an editable track ID from inspect')
      save.edits = [{ kind: 'insert', track: track.index, channel: track.channel, ...note }]
    }
    // Draft validation exercises the same overlap/routing and native document
    // rules before entering the writer. A competing publish still loses CAS.
    await run({ ...save, op: 'open' })
    writing = true
    const saved = await run(save)
    return { status: 'confirmed', result: project(saved) }
  } catch (error) {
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
