import { constants } from 'node:fs'
import { link, lstat, mkdir, mkdtemp, open, readdir, realpath, rename, rm, writeFile } from 'node:fs/promises'
import { createHash, randomUUID } from 'node:crypto'
import { basename, join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { parseArgs } from 'node:util'
import { importMidiSource } from './midi-source.mjs'
import { nativeCommand, nativeEntries } from './studio-native.mjs'
import { applySourceEdits, blankBacking, describePerformance, importBacking, normalizeParts, performanceMidi, validatePartRoutes } from './studio-performance.mjs'

const uuid = /^[\da-f]{8}-[\da-f]{4}-4[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/
const directoryName = id => 'studio-' + id
const fault = (code, message) => Object.assign(new Error(message), { studioCode: code })
const hash = data => createHash('sha256').update(data).digest('hex')

async function directory(path) {
  const info = await lstat(path)
  if (!info.isDirectory()) throw fault('invalid', 'Music Studio requires an owned project directory')
  return realpath(path)
}

async function readOwned(path) {
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    if (!(await file.stat()).isFile()) throw fault('invalid', 'Expected a regular Studio project file')
    return await file.readFile()
  } finally { await file.close() }
}

function nameOf(name) {
  if (typeof name !== 'string' || !name.trim() || basename(name) !== name || /[\x00-\x1f\\/]/u.test(name)) {
    throw fault('invalid', 'Choose a file name without a path')
  }
  return name
}
function originalBytes(value) {
  if (typeof value !== 'string' || !value.length) throw fault('invalid', 'Choose a nonempty file')
  const bytes = Buffer.from(value, 'base64')
  if (bytes.toString('base64') !== value) throw fault('invalid', 'Invalid file encoding')
  return bytes
}
async function loadMetadata(root, id) {
  if (typeof id !== 'string' || !uuid.test(id)) throw fault('invalid', 'Invalid Studio project ID')
  const folder = await directory(join(root, directoryName(id)))
  const info = JSON.parse(await readOwned(join(folder, 'info.json')))
  if (info.id !== id || !['gp', 'midi', 'phrase', 'dawproject'].includes(info.kind) || typeof info.title !== 'string') {
    throw fault('invalid', 'Invalid Studio project metadata')
  }
  return { folder, info }
}

export async function studioList(projectRoot) {
  let root
  try { root = await directory(projectRoot) }
  catch (error) { if (error.code === 'ENOENT') return []; throw error }
  const projects = await nativeEntries(root)
  for (const item of await readdir(root, { withFileTypes: true })) {
    if (!item.isDirectory() || !item.name.startsWith('studio-')) continue
    const id = item.name.slice(7)
    if (!uuid.test(id)) continue
    const { info } = await loadMetadata(root, id)
    projects.push({ id, kind: info.kind, title: info.title })
  }
  return projects.sort((a, b) => a.title.localeCompare(b.title) || a.id.localeCompare(b.id))
}

async function createProject(root, request, fork = null) {
  const id = randomUUID()
  let sourceName = null, original = null, backing
  if (fork) {
    if (typeof request.title !== 'string' || !request.title.trim()) throw fault('invalid', 'Name the new project')
    sourceName = fork.info.sourceName; original = fork.original
    backing = { ...fork.info, title: request.title.trim(), bytes: Buffer.from(fork.midi.original, 'base64') }
  } else if (request.op === 'new') {
    const title = request.title
    if (typeof title !== 'string' || !title.trim()) throw fault('invalid', 'Name the new project')
    backing = { kind: 'phrase', title: title.trim(), bytes: blankBacking() }
  } else {
    sourceName = nameOf(request.name)
    original = originalBytes(request.data)
    backing = await importBacking(sourceName, original)
  }
  // Parse the generated performance before anything becomes visible in the library.
  const source = fork?.midi ?? importMidiSource(backing.bytes)
  const info = { id, kind: backing.kind, title: backing.title, sourceName,
    ...(backing.warnings ? { warnings: backing.warnings } : {}),
    ...(backing.trackNames ? { trackNames: backing.trackNames, bars: backing.bars } : {}) }
  const projection = describePerformance(info, source)
  const parts = fork?.parts ?? (request.op === 'new' ? [{ id: randomUUID(), name: 'Part 1', channel: 0, notes: [] }] : [])
  validatePartRoutes(parts, projection.tracks)
  const document = Buffer.from(JSON.stringify({ parts, changes: source.changes, insertions: source.insertions,
    ...(source.orders ? { orders: source.orders } : {}) }))
  const staging = await mkdtemp(join(root, '.studio-import-'))
  try {
    await writeFile(join(staging, 'info.json'), JSON.stringify(info), { mode: 0o600 })
    await writeFile(join(staging, 'document.json'), document, { mode: 0o600 })
    await link(join(staging, 'document.json'), join(staging, 'revision-' + hash(document)))
    if (original) await writeFile(join(staging, 'original'), original, { mode: 0o600 })
    if (info.kind !== 'midi') await writeFile(join(staging, 'backing.mid'), backing.bytes, { mode: 0o600 })
    await rename(staging, join(root, directoryName(id)))
  } finally { await rm(staging, { recursive: true, force: true }) }
  return { id, title: info.title, kind: info.kind, revision: hash(document), parts,
    source: original === null ? null : { name: sourceName, data: original.toString('base64') }, ...projection }
}

async function readProject(root, id, historicalRevision) {
  const { folder, info } = await loadMetadata(root, id)
  let bytes = await readOwned(join(folder, 'document.json'))
  if (historicalRevision !== undefined && hash(bytes) !== historicalRevision) {
    if (typeof historicalRevision !== 'string' || !/^[0-9a-f]{64}$/.test(historicalRevision)) throw fault('invalid', 'Invalid base revision')
    bytes = await readOwned(join(folder, 'revision-' + historicalRevision))
    if (hash(bytes) !== historicalRevision) throw fault('invalid', 'Invalid saved revision')
  }
  if (historicalRevision === undefined) {
    // A writer may have published its successor just before exiting, or a late
    // writer may have replaced the fast-path head with an earlier revision.
    for (;;) {
      const parent = hash(bytes)
      let next
      try { next = await readOwned(join(folder, 'next-' + parent)) }
      catch (error) { if (error.code === 'ENOENT') break; throw error }
      if (JSON.parse(next).parent !== parent) throw fault('invalid', 'Damaged Studio revision history')
      bytes = next
    }
  }
  const doc = JSON.parse(bytes)
  const original = info.kind === 'phrase' ? null : await readOwned(join(folder, 'original'))
  const backing = info.kind === 'midi' ? original : await readOwned(join(folder, 'backing.mid'))
  const midi = { ...importMidiSource(backing), changes: doc.changes, insertions: doc.insertions, ...(doc.orders ? { orders: doc.orders } : {}) }
  return { folder, info, revision: hash(bytes), original, midi, parts: normalizeParts(doc.parts) }
}

async function saveDraft(folder, expectedRevision, value) {
  // Exactly one successor can claim this revision. The successful link is
  // the commit point even if the process exits before updating document.json.
  const temporary = join(folder, '.draft-' + randomUUID())
  const bytes = Buffer.from(JSON.stringify({ ...value, parent: expectedRevision }))
  const revision = hash(bytes)
  try {
    const file = await open(temporary, 'wx', 0o600)
    try { await file.writeFile(bytes); await file.sync() } finally { await file.close() }
    try { await link(temporary, join(folder, 'revision-' + revision)) }
    catch (error) { if (error.code !== 'EEXIST') throw error }
    try { await link(temporary, join(folder, 'next-' + expectedRevision)) }
    catch (error) {
      if (error.code === 'EEXIST') throw fault('conflict', 'Another editor already saved this revision')
      throw error
    }
    await rename(temporary, join(folder, 'document.json'))
    return revision
  } finally { await rm(temporary, { force: true }) }
}

export async function studioCommand(projectRoot, request) {
  if (!request || typeof request !== 'object' || Array.isArray(request)) throw fault('invalid', 'Expected a Studio command')
  if (request.op === 'list') return { projects: await studioList(projectRoot) }
  if (['new', 'import'].includes(request.op)) {
    await mkdir(projectRoot, { recursive: true, mode: 0o700 })
    return createProject(await directory(projectRoot), request)
  }
  if (!['open', 'save', 'save-as', 'export'].includes(request.op)) throw fault('invalid', 'Unknown Studio command')
  const root = await directory(projectRoot)
  if (typeof request.id === 'string' && request.id.startsWith('native-')) {
    return nativeCommand(root, request, { readOwned, fork: (midi, parts) => createProject(root, request, {
      midi, parts, info: { kind: 'midi', sourceName: basename(midi.name) }, original: Buffer.from(midi.original, 'base64'),
    }) })
  }
  const state = await readProject(root, request.id, request.op === 'save-as' ? request.revision : undefined)
  const { info, original } = state
  if ((request.op === 'save' || request.revision !== undefined) && request.revision !== state.revision) {
    throw fault('conflict', 'Project changed in another editor; reopen to use its latest revision')
  }
  const parts = request.parts === undefined ? state.parts : normalizeParts(request.parts)
  const midi = applySourceEdits(info.kind, state.midi, request.edits ?? [])
  const projection = describePerformance(info, midi)
  validatePartRoutes(parts, projection.tracks)
  if (request.op === 'save-as') return createProject(root, request, { ...state, midi, parts })
  if (request.op === 'export') {
    if (request.format === 'original' && original !== null) return { name: info.sourceName, data: original.toString('base64') }
    if (request.format !== 'midi') throw fault('invalid', 'Choose an available export format')
    const bytes = await performanceMidi(info, midi, parts, request.audibleTracks)
    const suffix = bytes.subarray(0, 4).toString('latin1') === 'RIFF' ? '.rmi' : '.mid'
    return { name: info.title.replace(/[\\/]/gu, '-') + suffix, data: bytes.toString('base64') }
  }
  const revision = request.op === 'save' ? await saveDraft(state.folder, state.revision,
    { parts, changes: midi.changes, insertions: midi.insertions, ...(midi.orders ? { orders: midi.orders } : {}) }) : state.revision
  return { id: info.id, title: info.title, kind: info.kind, revision, parts,
    source: original === null ? null : { name: info.sourceName, data: original.toString('base64') }, ...projection }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try {
    const { values } = parseArgs({ options: { 'project-root': { type: 'string' } } })
    if (!values['project-root']) throw fault('invalid', 'Music project root is required')
    const chunks = []
    for await (const chunk of process.stdin) chunks.push(chunk)
    const value = await studioCommand(values['project-root'], JSON.parse(Buffer.concat(chunks).toString('utf8')))
    process.stdout.write(JSON.stringify({ ok: true, value }) + '\n')
  } catch (error) {
    const code = error.studioCode ?? (error.code === 'ENOENT' ? 'missing' : error.code ? 'unavailable' : 'invalid')
    const message = error.studioCode || !error.code ? error.message : code === 'missing' ? 'Music project not found' : 'Could not access the music project'
    process.stdout.write(JSON.stringify({ ok: false, code, error: message }) + '\n')
  }
}
